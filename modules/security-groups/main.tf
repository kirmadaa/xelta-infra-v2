# -----------------------------------------------------------------------------
# modules/security-groups/main.tf
# Regional security groups for the ECS and k3s tiers (PRD s15 "Segmentation").
#
# Out of scope: data-postgres / data-valkey groups. The database repository owns
# them and attaches rules to the group IDs published here (see outputs).
#
# Rules are standalone aws_vpc_security_group_*_rule resources so groups can
# reference each other without dependency cycles. Cross-region rules use CIDRs
# because security groups cannot be referenced over inter-region peering.
# -----------------------------------------------------------------------------

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  ssm_prefix  = "/platform/tf/${var.env}/${var.region}/security-groups"

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "security-groups"
      ManagedBy   = "terraform"
    },
    var.tags,
  )

  create_alb = var.shared_alb_security_group_id == null
  alb_sg_id  = local.create_alb ? aws_security_group.alb[0].id : var.shared_alb_security_group_id

  # Groups that need an unrestricted-egress rule. Egress is open because tasks
  # and nodes reach ECR/S3/SSM through NAT and the data tier across peering; the
  # attack surface is controlled on ingress. Frontend is limited to HTTPS below.
  open_egress_groups = {
    kong       = aws_security_group.kong.id
    backend    = aws_security_group.backend.id
    k3s_server = aws_security_group.k3s_server.id
    k3s_agent  = aws_security_group.k3s_agent.id
  }
}

# ---------------------------------------------------------------------------
# Cloudflare managed prefix list (origin lock-down, PRD s16)
# ---------------------------------------------------------------------------

resource "aws_ec2_managed_prefix_list" "cloudflare" {
  count = local.create_alb ? 1 : 0

  name           = "${local.name_prefix}-cloudflare-ips"
  address_family = "IPv4"
  max_entries    = var.cloudflare_prefix_list_max_entries

  dynamic "entry" {
    for_each = toset(var.cloudflare_ipv4_cidrs)
    content {
      cidr        = entry.value
      description = "Cloudflare edge"
    }
  }

  # Entries are rotated by the scheduled update-cloudflare-ips job.
  lifecycle {
    ignore_changes = [entry]
  }

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-cloudflare-ips" })
}

# ---------------------------------------------------------------------------
# Security groups
# ---------------------------------------------------------------------------

resource "aws_security_group" "alb" {
  count = local.create_alb ? 1 : 0

  name_prefix = "${local.name_prefix}-sg-alb-"
  description = "Public ALB: HTTPS from Cloudflare only"
  vpc_id      = var.vpc_id

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-sg-alb" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group" "frontend" {
  name_prefix = "${local.name_prefix}-sg-ecs-frontend-"
  description = "ECS frontend tasks"
  vpc_id      = var.vpc_id

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-sg-ecs-frontend" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group" "kong" {
  name_prefix = "${local.name_prefix}-sg-ecs-kong-"
  description = "ECS Kong gateway tasks"
  vpc_id      = var.vpc_id

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-sg-ecs-kong" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group" "backend" {
  name_prefix = "${local.name_prefix}-sg-ecs-backend-"
  description = "ECS backend tasks: reachable from Kong only"
  vpc_id      = var.vpc_id

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-sg-ecs-backend" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group" "k3s_server" {
  name_prefix = "${local.name_prefix}-sg-k3s-server-"
  description = "k3s server: Traefik from Kong, API and cluster traffic from nodes"
  vpc_id      = var.vpc_id

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-sg-k3s-server" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group" "k3s_agent" {
  name_prefix = "${local.name_prefix}-sg-k3s-agent-"
  description = "k3s Spot agents"
  vpc_id      = var.vpc_id

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-sg-k3s-agent" })

  lifecycle {
    create_before_destroy = true
  }
}

# ---------------------------------------------------------------------------
# alb-public: 443 from Cloudflare; egress only to the two target tiers
# ---------------------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "alb_https_cloudflare" {
  count = local.create_alb ? 1 : 0

  security_group_id = aws_security_group.alb[0].id
  description       = "HTTPS from Cloudflare ranges"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = aws_ec2_managed_prefix_list.cloudflare[0].id
}

resource "aws_vpc_security_group_egress_rule" "alb_to_frontend" {
  security_group_id            = local.alb_sg_id
  description                  = "Forward to frontend tasks"
  ip_protocol                  = "tcp"
  from_port                    = var.frontend_port
  to_port                      = var.frontend_port
  referenced_security_group_id = aws_security_group.frontend.id
}

resource "aws_vpc_security_group_egress_rule" "alb_to_kong_proxy" {
  security_group_id            = local.alb_sg_id
  description                  = "Forward to Kong proxy"
  ip_protocol                  = "tcp"
  from_port                    = var.kong_proxy_port
  to_port                      = var.kong_proxy_port
  referenced_security_group_id = aws_security_group.kong.id
}

resource "aws_vpc_security_group_egress_rule" "alb_to_kong_status" {
  security_group_id            = local.alb_sg_id
  description                  = "Kong status port health checks"
  ip_protocol                  = "tcp"
  from_port                    = var.kong_status_port
  to_port                      = var.kong_status_port
  referenced_security_group_id = aws_security_group.kong.id
}

# ---------------------------------------------------------------------------
# ecs-frontend: app port from the ALB; HTTPS egress only (static assets, SaaS)
# ---------------------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "frontend_from_alb" {
  security_group_id            = aws_security_group.frontend.id
  description                  = "App port from ALB"
  ip_protocol                  = "tcp"
  from_port                    = var.frontend_port
  to_port                      = var.frontend_port
  referenced_security_group_id = local.alb_sg_id
}

resource "aws_vpc_security_group_egress_rule" "frontend_https" {
  security_group_id = aws_security_group.frontend.id
  description       = "HTTPS egress via NAT and the S3 gateway endpoint"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

# ---------------------------------------------------------------------------
# ecs-kong: proxy from the ALB; status from the ALB; egress open
# ---------------------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "kong_proxy_from_alb" {
  security_group_id            = aws_security_group.kong.id
  description                  = "Proxy port from ALB"
  ip_protocol                  = "tcp"
  from_port                    = var.kong_proxy_port
  to_port                      = var.kong_proxy_port
  referenced_security_group_id = local.alb_sg_id
}

resource "aws_vpc_security_group_ingress_rule" "kong_status_from_alb" {
  security_group_id            = aws_security_group.kong.id
  description                  = "Status port from ALB (health checks)"
  ip_protocol                  = "tcp"
  from_port                    = var.kong_status_port
  to_port                      = var.kong_status_port
  referenced_security_group_id = local.alb_sg_id
}

resource "aws_vpc_security_group_ingress_rule" "kong_proxy_from_vpc" {
  security_group_id = aws_security_group.kong.id
  description       = "Proxy port from VPC private ranges (internal callers)"
  ip_protocol       = "tcp"
  from_port         = var.kong_proxy_port
  to_port           = var.kong_proxy_port
  cidr_ipv4         = var.vpc_cidr
}

# Cell network: Kong forwards a request to the Kong of the user's home region.
resource "aws_vpc_security_group_ingress_rule" "kong_proxy_from_peers" {
  for_each = toset(var.kong_peer_cidrs)

  security_group_id = aws_security_group.kong.id
  description       = "Proxy port from the other regions (${each.value})"
  ip_protocol       = "tcp"
  from_port         = var.kong_proxy_port
  to_port           = var.kong_proxy_port
  cidr_ipv4         = each.value
}

# ---------------------------------------------------------------------------
# ecs-backend: app port from Kong only
# ---------------------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "backend_from_kong" {
  security_group_id            = aws_security_group.backend.id
  description                  = "App port from Kong only"
  ip_protocol                  = "tcp"
  from_port                    = var.backend_port
  to_port                      = var.backend_port
  referenced_security_group_id = aws_security_group.kong.id
}

# ---------------------------------------------------------------------------
# k3s-server
# ---------------------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "k3s_traefik_from_kong" {
  security_group_id            = aws_security_group.k3s_server.id
  description                  = "Traefik (443) from Kong only"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.kong.id
}

resource "aws_vpc_security_group_ingress_rule" "k3s_api_from_agents" {
  security_group_id            = aws_security_group.k3s_server.id
  description                  = "Kubernetes API from agents"
  ip_protocol                  = "tcp"
  from_port                    = 6443
  to_port                      = 6443
  referenced_security_group_id = aws_security_group.k3s_agent.id
}

resource "aws_vpc_security_group_ingress_rule" "k3s_api_from_hub" {
  for_each = toset(var.remote_vpc_cidrs)

  security_group_id = aws_security_group.k3s_server.id
  description       = "Kubernetes API from the GitOps hub range (${each.value})"
  ip_protocol       = "tcp"
  from_port         = 6443
  to_port           = 6443
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_ingress_rule" "k3s_kubelet_from_agents" {
  security_group_id            = aws_security_group.k3s_server.id
  description                  = "Kubelet from agents"
  ip_protocol                  = "tcp"
  from_port                    = 10250
  to_port                      = 10250
  referenced_security_group_id = aws_security_group.k3s_agent.id
}

resource "aws_vpc_security_group_ingress_rule" "k3s_vxlan_from_agents" {
  security_group_id            = aws_security_group.k3s_server.id
  description                  = "Flannel VXLAN from agents"
  ip_protocol                  = "udp"
  from_port                    = 8472
  to_port                      = 8472
  referenced_security_group_id = aws_security_group.k3s_agent.id
}

# Pods behind the server reach Kubernetes/CoreDNS addresses directly; allow the
# pod range so overlay-sourced traffic is accepted on the node ENI.
resource "aws_vpc_security_group_ingress_rule" "k3s_from_pods" {
  security_group_id = aws_security_group.k3s_server.id
  description       = "Overlay traffic from the pod CIDR"
  ip_protocol       = "-1"
  cidr_ipv4         = var.k3s_pod_cidr
}

# ---------------------------------------------------------------------------
# k3s-agent
# ---------------------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "k3s_agent_kubelet_from_server" {
  security_group_id            = aws_security_group.k3s_agent.id
  description                  = "Kubelet from server"
  ip_protocol                  = "tcp"
  from_port                    = 10250
  to_port                      = 10250
  referenced_security_group_id = aws_security_group.k3s_server.id
}

resource "aws_vpc_security_group_ingress_rule" "k3s_agent_vxlan_from_server" {
  security_group_id            = aws_security_group.k3s_agent.id
  description                  = "Flannel VXLAN from server"
  ip_protocol                  = "udp"
  from_port                    = 8472
  to_port                      = 8472
  referenced_security_group_id = aws_security_group.k3s_server.id
}

resource "aws_vpc_security_group_ingress_rule" "k3s_agent_from_pods" {
  security_group_id = aws_security_group.k3s_agent.id
  description       = "Overlay traffic from the pod CIDR"
  ip_protocol       = "-1"
  cidr_ipv4         = var.k3s_pod_cidr
}

# ---------------------------------------------------------------------------
# Open egress for the groups listed in local.open_egress_groups
# ---------------------------------------------------------------------------

resource "aws_vpc_security_group_egress_rule" "open" {
  for_each = local.open_egress_groups

  security_group_id = each.value
  description       = "Egress via NAT, S3 endpoint and VPC peering"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# ---------------------------------------------------------------------------
# Publish IDs for downstream layers and for the database repository
# ---------------------------------------------------------------------------

resource "aws_ssm_parameter" "cloudflare_prefix_list" {
  count = local.create_alb ? 1 : 0

  name        = "${local.ssm_prefix}/cloudflare_prefix_list_id"
  type        = "String"
  value       = aws_ec2_managed_prefix_list.cloudflare[0].id
  description = "Cloudflare managed prefix list for ${local.name_prefix}"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "ids" {
  for_each = {
    alb          = local.alb_sg_id
    ecs_frontend = aws_security_group.frontend.id
    ecs_kong     = aws_security_group.kong.id
    ecs_backend  = aws_security_group.backend.id
    k3s_server   = aws_security_group.k3s_server.id
    k3s_agent    = aws_security_group.k3s_agent.id
  }

  name        = "${local.ssm_prefix}/${each.key}"
  type        = "String"
  value       = each.value
  description = "Security group / prefix list ID ${each.key} for ${local.name_prefix}"
  tags        = local.base_tags
}
