# -----------------------------------------------------------------------------
# modules/data-node/main.tf
# PostgreSQL and Valkey on one Spot instance, for throwaway environments.
#
#   PostgreSQL  one independent database per region (no replication)
#   Valkey      one dataset: primary in valkey_primary_region, a replica elsewhere
#
# Names follow docs/data-repository-contract.md so applications are configured as
# in production. The node generates the passwords on first boot and keeps them in
# Parameter Store; Terraform never sees them.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  is_primary  = var.region == var.valkey_primary_region
  zone        = "${var.region}.platform.internal"

  # Encrypted with the AWS-managed SSM key: replicas read it from another region,
  # and it must stay readable after this environment's own keys are destroyed.
  secret_prefix = "/platform/secret/${var.env}"

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "data"
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

# ---------------------------------------------------------------------------
# Security group
# ---------------------------------------------------------------------------

resource "aws_security_group" "this" {
  name_prefix = "${local.name_prefix}-sg-data-"
  description = "PostgreSQL and Valkey node"
  vpc_id      = var.vpc_id

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-sg-data" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "postgres_from_backend" {
  security_group_id            = aws_security_group.this.id
  description                  = "PostgreSQL from backend tasks"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = var.backend_security_group_id
}

resource "aws_vpc_security_group_ingress_rule" "valkey_from_services" {
  for_each = {
    backend = var.backend_security_group_id
    kong    = var.kong_security_group_id
  }

  security_group_id            = aws_security_group.this.id
  description                  = "Valkey from ${each.key} tasks"
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  referenced_security_group_id = each.value
}

# Security groups cannot be referenced over inter-region peering, hence CIDRs.
resource "aws_vpc_security_group_ingress_rule" "valkey_from_peers" {
  for_each = local.is_primary ? toset(var.remote_vpc_cidrs) : toset([])

  security_group_id = aws_security_group.this.id
  description       = "Valkey writes and replication from ${each.value}"
  ip_protocol       = "tcp"
  from_port         = 6379
  to_port           = 6379
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.this.id
  description       = "Packages and AWS APIs via NAT, Valkey primary via peering"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# ---------------------------------------------------------------------------
# Node
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "secrets" {
  statement {
    sid       = "GenerateAndReadPasswords"
    effect    = "Allow"
    actions   = ["ssm:GetParameter", "ssm:PutParameter"]
    resources = ["arn:${data.aws_partition.current.partition}:ssm:*:${data.aws_caller_identity.current.account_id}:parameter${local.secret_prefix}/*"]
  }
}

module "node" {
  source = "../ec2-single-node"

  org          = var.org
  env          = var.env
  region       = var.region
  region_short = var.region_short
  component    = "data"

  ami_id             = var.ami_id
  instance_type      = var.instance_type
  use_spot           = true
  subnet_id          = var.subnet_id
  fixed_private_ip   = var.fixed_private_ip
  security_group_ids = [aws_security_group.this.id]

  root_volume_size = 10
  data_volume_size = var.data_volume_size
  data_mount_path  = "/var/lib/xelta-data"

  kms_key_arn              = var.kms_key_arn
  permissions_boundary_arn = var.permissions_boundary_arn
  attach_additional_policy = true
  additional_policy_json   = data.aws_iam_policy_document.secrets.json

  user_data = templatefile("${path.module}/templates/data.sh.tpl", {
    region         = var.region
    primary_region = var.valkey_primary_region
    secret_prefix  = local.secret_prefix
    postgres_major = var.postgres_major
    vpc_cidr       = var.vpc_cidr
    database       = var.org
    mount_path     = "/var/lib/xelta-data"
  })

  tags = var.tags
}

# ---------------------------------------------------------------------------
# Names
# ---------------------------------------------------------------------------

resource "aws_route53_record" "local" {
  for_each = toset(concat(["pg-regional", "redis-ro"], local.is_primary ? ["redis-rw"] : []))

  zone_id = var.zone_id
  name    = "${each.value}.${local.zone}"
  type    = "A"
  ttl     = 60
  records = [var.fixed_private_ip]
}

# Every zone is associated with all three VPCs, so the alias resolves anywhere.
resource "aws_route53_record" "redis_rw_remote" {
  count = local.is_primary ? 0 : 1

  zone_id = var.zone_id
  name    = "redis-rw.${local.zone}"
  type    = "CNAME"
  ttl     = 60
  records = ["redis-rw.${var.valkey_primary_region}.platform.internal"]
}
