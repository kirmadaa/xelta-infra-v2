# -----------------------------------------------------------------------------
# modules/jump-host/main.tf
#
# A small instance in a private subnet that operators use to reach the k3s API
# and nodes. It has no public address, no key pair and no inbound rule: access is
# an AWS Systems Manager session (shell or port forward), authorised by IAM and
# logged by Systems Manager. That keeps the "no SSH" rule while still giving a
# fixed, auditable place to come in from.
# -----------------------------------------------------------------------------

data "aws_partition" "current" {}
data "aws_subnet" "this" {
  id = var.subnet_id
}

data "aws_vpc" "this" {
  id = data.aws_subnet.this.vpc_id
}

locals {
  name      = "${var.org}-${var.env}-${var.region_short}-jump"
  partition = data.aws_partition.current.partition

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "jump-host"
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

data "aws_iam_policy_document" "ec2_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "this" {
  name                 = "${local.name}-instance"
  assume_role_policy   = data.aws_iam_policy_document.ec2_trust.json
  permissions_boundary = var.permissions_boundary_arn

  tags = merge(local.base_tags, { Name = "${local.name}-instance" })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.this.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "this" {
  name = "${local.name}-instance"
  role = aws_iam_role.this.name

  tags = merge(local.base_tags, { Name = "${local.name}-instance" })
}

# No inbound rules at all. Outbound: HTTPS (Systems Manager and package
# mirrors through NAT) and the Kubernetes API inside the VPC.
resource "aws_security_group" "this" {
  name_prefix = "${local.name}-sg-"
  description = "Jump host: no inbound, HTTPS out and the k3s API inside the VPC"
  vpc_id      = data.aws_subnet.this.vpc_id

  tags = merge(local.base_tags, { Name = "${local.name}-sg" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.this.id
  description       = "HTTPS to Systems Manager and the package mirrors"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "k3s_api" {
  security_group_id = aws_security_group.this.id
  description       = "Kubernetes API of the k3s server"
  ip_protocol       = "tcp"
  from_port         = 6443
  to_port           = 6443
  cidr_ipv4         = data.aws_vpc.this.cidr_block
}

resource "aws_instance" "this" {
  ami                    = var.ami_id
  instance_type          = var.instance_type
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.this.id]
  iam_instance_profile   = aws_iam_instance_profile.this.name

  associate_public_ip_address = false
  monitoring                  = true
  ebs_optimized               = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 20
    encrypted   = true
    kms_key_id  = var.kms_key_arn
  }

  tags        = merge(local.base_tags, { Name = local.name })
  volume_tags = merge(local.base_tags, { Name = local.name })

  lifecycle {
    # A newer AMI must not replace the host; replace it deliberately.
    ignore_changes = [ami]
  }

  depends_on = [aws_iam_role_policy_attachment.ssm]
}
