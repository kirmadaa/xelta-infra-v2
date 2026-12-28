# One Spot jump host with a public address that reaches the databases of several peered
# regions, for loading and dumping test data. For throwaway environments only: the
# private, Session Manager-only host for long-lived environments is modules/jump-host.

data "aws_caller_identity" "current" {}

locals {
  name = "${var.org}-${var.env}-${var.region_short}-jump"

  # A small subnet of its own at the top of the VPC range, clear of the network layer's
  # tiers, so that the peering routes are not added to the load balancers' route table.
  # Only this host lives in it, so the databases admit the whole subnet.
  subnet_cidr = cidrsubnet(var.vpc_cidr, 12, 4095)
  fixed_ip    = cidrhost(local.subnet_cidr, 10)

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

# Keeps AWS from handing the fixed address to the instance as its automatic one.
resource "aws_ec2_subnet_cidr_reservation" "fixed_ip" {
  subnet_id        = aws_subnet.jump.id
  cidr_block       = "${local.fixed_ip}/32"
  reservation_type = "explicit"
}

# The boot script moves this address to the running instance.
resource "aws_eip" "jump" {
  # checkov:skip=CKV2_AWS_19:The boot script attaches it to the running Spot instance.
  domain = "vpc"

  tags = merge(local.base_tags, { Name = "${local.name}-eip" })
}

# ---------------------------------------------------------------------------
# Instance: a Spot group of one, on whichever listed type has capacity. The dump
# files are on a volume that moves to the replacement after an interruption.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "jump" {
  statement {
    sid     = "ReadDatabasePasswords"
    effect  = "Allow"
    actions = ["ssm:GetParameter"]
    resources = [
      for r in var.database_regions :
      "arn:aws:ssm:${r}:${data.aws_caller_identity.current.account_id}:parameter${var.secret_prefix}/${r}/*"
    ]
  }

  statement {
    sid     = "ClaimPublicIp"
    effect  = "Allow"
    actions = ["ec2:AssociateAddress"]
    resources = [
      aws_eip.jump.arn,
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/*",
      "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:network-interface/*",
    ]
  }
}

module "node" {
  source = "../ec2-single-node"

  org          = var.org
  env          = var.env
  region       = var.region
  region_short = var.region_short
  component    = "jump"

  ami_id                      = var.ami_id
  instance_type               = var.instance_types[0]
  spot_instance_types         = var.instance_types
  spot_allocation_strategy    = "lowest-price"
  replace_on_change           = true
  subnet_id                   = aws_ec2_subnet_cidr_reservation.fixed_ip.subnet_id
  fixed_private_ip            = local.fixed_ip
  associate_public_ip_address = true
  security_group_ids          = [aws_security_group.jump.id]

  root_volume_size = 8
  data_volume_size = var.disk_gb
  data_mount_path  = "/data"

  kms_key_arn              = var.kms_key_arn
  permissions_boundary_arn = var.permissions_boundary_arn
  attach_additional_policy = true
  additional_policy_json   = data.aws_iam_policy_document.jump.json

  user_data = templatefile("${path.module}/templates/jump.sh.tpl", {
    ssh_public_key = var.ssh_public_key
    secrets        = var.secret_prefix
    allocation_id  = aws_eip.jump.allocation_id
    # The host needs the internet at boot.
    route = aws_route.internet.id
  })

  tags = var.tags
}
