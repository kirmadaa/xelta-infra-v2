# -----------------------------------------------------------------------------
# modules/data-node/main.tf
# PostgreSQL and Valkey on one Spot instance, for throwaway environments.
#
# Each region is a self-contained cell: its own PostgreSQL and its own Valkey, with
# no replication and no access from the other regions.
#
# Names follow docs/data-repository-contract.md so applications are configured as
# in production. The node generates the passwords on first boot and keeps them in
# Parameter Store; Terraform never sees them.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  zone        = "${var.region}.platform.internal"

  # Encrypted with the AWS-managed SSM key: it must stay readable after this
  # environment's own keys are destroyed.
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

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.this.id
  description       = "Packages and AWS APIs via NAT"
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
    resources = ["arn:${data.aws_partition.current.partition}:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${local.secret_prefix}/${var.region}/*"]
  }
}

module "node" {
  source = "../ec2-single-node"

  org          = var.org
  env          = var.env
  region       = var.region
  region_short = var.region_short
  component    = "data"

  ami_id                   = var.ami_id
  instance_type            = var.instance_types[0]
  spot_instance_types      = var.instance_types
  spot_allocation_strategy = "lowest-price"
  replace_on_change        = true
  subnet_id                = var.subnet_id
  fixed_private_ip         = var.fixed_private_ip
  security_group_ids       = [aws_security_group.this.id]

  root_volume_size = 10
  data_volume_size = var.data_volume_size
  data_mount_path  = "/var/lib/xelta-data"

  kms_key_arn              = var.kms_key_arn
  permissions_boundary_arn = var.permissions_boundary_arn
  attach_additional_policy = true
  additional_policy_json   = data.aws_iam_policy_document.secrets.json

  user_data = templatefile("${path.module}/templates/data.sh.tpl", {
    region         = var.region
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
  for_each = toset(["pg-regional", "redis-rw", "redis-ro"])

  zone_id = var.zone_id
  name    = "${each.value}.${local.zone}"
  type    = "A"
  ttl     = 60
  records = [var.fixed_private_ip]
}
