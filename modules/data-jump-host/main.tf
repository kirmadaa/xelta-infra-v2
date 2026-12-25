# One Spot jump host with a public address that reaches the databases of several peered
# regions, for loading and dumping test data. For throwaway environments only: the
# private, Session Manager-only host for long-lived environments is modules/jump-host.

data "aws_caller_identity" "current" {}

locals {
  name = "${var.org}-${var.env}-${var.region_short}-jump"

  # A small subnet of its own at the top of the VPC range, clear of the network layer's
  # tiers, so that the peering routes are not added to the load balancers' route table.
  subnet_cidr = cidrsubnet(var.vpc_cidr, 12, 4095)
  private_ip  = cidrhost(local.subnet_cidr, 10)

  ssh_cidrs = toset([
    for c in compact([for c in split(",", var.ssh_allowed_cidrs) : trimspace(c)]) :
    strcontains(c, "/") ? c : "${c}/32"
  ])

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Component   = "jump"
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

data "aws_internet_gateway" "this" {
  filter {
    name   = "attachment.vpc-id"
    values = [var.vpc_id]
  }
}

data "aws_vpc_peering_connection" "peer" {
  for_each = var.peer_vpcs

  vpc_id      = var.vpc_id
  peer_vpc_id = each.value.vpc_id
  status      = "active"
}

data "aws_availability_zones" "this" {
  state = "available"
}

data "aws_ssm_parameter" "ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

# ---------------------------------------------------------------------------
# Network: own subnet, internet gateway, peering routes, fixed addresses
# ---------------------------------------------------------------------------

resource "aws_subnet" "jump" {
  vpc_id            = var.vpc_id
  cidr_block        = local.subnet_cidr
  availability_zone = data.aws_availability_zones.this.names[var.az_index]

  tags = merge(local.base_tags, { Name = "${local.name}-subnet" })
}

resource "aws_route_table" "jump" {
  vpc_id = var.vpc_id

  tags = merge(local.base_tags, { Name = "${local.name}-rtb" })
}

resource "aws_route" "internet" {
  route_table_id         = aws_route_table.jump.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = data.aws_internet_gateway.this.id
}

resource "aws_route" "peer" {
  for_each = var.peer_vpcs

  route_table_id            = aws_route_table.jump.id
  destination_cidr_block    = each.value.cidr
  vpc_peering_connection_id = data.aws_vpc_peering_connection.peer[each.key].id
}

resource "aws_route_table_association" "jump" {
  subnet_id      = aws_subnet.jump.id
  route_table_id = aws_route_table.jump.id
}

resource "aws_security_group" "jump" {
  name        = "${local.name}-sg"
  description = "Jump host: SSH from the listed addresses only"
  vpc_id      = var.vpc_id

  tags = merge(local.base_tags, { Name = "${local.name}-sg" })
}

resource "aws_vpc_security_group_ingress_rule" "ssh" {
  for_each = local.ssh_cidrs

  security_group_id = aws_security_group.jump.id
  description       = "SSH from an operator"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.jump.id
  description       = "Packages, AWS APIs and the databases"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# Both addresses belong to the interface, so they survive a replaced instance.
resource "aws_network_interface" "jump" {
  subnet_id       = aws_subnet.jump.id
  private_ips     = [local.private_ip]
  security_groups = [aws_security_group.jump.id]

  tags = merge(local.base_tags, { Name = "${local.name}-eni" })
}

resource "aws_eip" "jump" {
  domain            = "vpc"
  network_interface = aws_network_interface.jump.id

  tags = merge(local.base_tags, { Name = "${local.name}-eip" })
}

# ---------------------------------------------------------------------------
# Instance
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "passwords" {
  statement {
    sid     = "ReadDatabasePasswords"
    effect  = "Allow"
    actions = ["ssm:GetParameter"]
    resources = [
      for r in var.database_regions :
      "arn:aws:ssm:${r}:${data.aws_caller_identity.current.account_id}:parameter${var.secret_prefix}/${r}/*"
    ]
  }
}

resource "aws_iam_role" "jump" {
  name                 = "${local.name}-instance"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  permissions_boundary = var.permissions_boundary_arn

  tags = local.base_tags
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.jump.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "passwords" {
  name   = "read-database-passwords"
  role   = aws_iam_role.jump.id
  policy = data.aws_iam_policy_document.passwords.json
}

resource "aws_iam_instance_profile" "jump" {
  name = "${local.name}-instance"
  role = aws_iam_role.jump.name

  tags = local.base_tags
}

resource "aws_instance" "jump" {
  ami                  = nonsensitive(data.aws_ssm_parameter.ami.value)
  instance_type        = var.instance_type
  iam_instance_profile = aws_iam_instance_profile.jump.name
  monitoring           = true
  ebs_optimized        = true

  # An interruption stops the host and AWS starts it again later, files included.
  instance_market_options {
    market_type = "spot"
    spot_options {
      spot_instance_type             = "persistent"
      instance_interruption_behavior = "stop"
    }
  }

  network_interface {
    network_interface_id = aws_network_interface.jump.id
    device_index         = 0
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = var.disk_gb
    encrypted   = true
  }

  user_data = templatefile("${path.module}/templates/jump.sh.tpl", {
    ssh_public_key = var.ssh_public_key
    secrets        = var.secret_prefix
  })
  user_data_replace_on_change = true

  tags        = merge(local.base_tags, { Name = local.name })
  volume_tags = merge(local.base_tags, { Name = local.name })

  depends_on = [
    aws_eip.jump,
    aws_route_table_association.jump,
    aws_route.internet,
    aws_vpc_security_group_egress_rule.all,
    aws_iam_role_policy_attachment.ssm,
  ]

  lifecycle {
    # A newer AMI must not replace the host and its files.
    ignore_changes = [ami]

    precondition {
      condition     = (var.ssh_public_key == "") == (length(local.ssh_cidrs) == 0)
      error_message = "Set both JUMP_SSH_PUBLIC_KEY and JUMP_ALLOWED_CIDRS, or neither (Session Manager only)."
    }
  }
}
