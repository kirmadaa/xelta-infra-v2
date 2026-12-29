# -----------------------------------------------------------------------------
# modules/ec2-single-node/main.tf
#
# Why the fixed address is claimed at boot as a secondary IP of the primary
# interface: an ASG launch template cannot carry a private IP ("Auto Scaling does
# not support Private IP addresses") or a pre-existing ENI, and a second interface
# needs policy routing for replies. The boot script calls AssignPrivateIpAddresses
# with reassignment on the instance's own ENI, so a replacement instance takes the
# address over from its predecessor and replies leave through the same interface.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_subnet" "this" {
  id = var.subnet_id
}

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  name        = "${local.name_prefix}-${var.component}"
  partition   = data.aws_partition.current.partition
  account_id  = data.aws_caller_identity.current.account_id
  az          = data.aws_subnet.this.availability_zone

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = var.component
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

# ---------------------------------------------------------------------------
# Persistent data volume
# ---------------------------------------------------------------------------

resource "aws_ebs_volume" "data" {
  availability_zone = local.az
  size              = var.data_volume_size
  type              = "gp3"
  iops              = var.data_volume_iops
  throughput        = var.data_volume_throughput
  encrypted         = true
  kms_key_id        = var.kms_key_arn

  tags = merge(local.base_tags, {
    Name      = "${local.name}-data"
    Lifecycle = "persistent"
  })
}

# ---------------------------------------------------------------------------
# Instance role: SSM Session Manager (no SSH) plus volume re-attachment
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

resource "aws_iam_role" "this" {
  name                 = "${local.name}-instance"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  permissions_boundary = var.permissions_boundary_arn

  tags = merge(local.base_tags, { Name = "${local.name}-instance" })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.this.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "additional" {
  for_each = toset(var.additional_policy_arns)

  role       = aws_iam_role.this.name
  policy_arn = each.value
}

data "aws_iam_policy_document" "attach" {
  statement {
    sid       = "DescribeVolumes"
    effect    = "Allow"
    actions   = ["ec2:DescribeVolumes"]
    resources = ["*"]
  }

  statement {
    sid       = "AttachOwnVolume"
    effect    = "Allow"
    actions   = ["ec2:AttachVolume"]
    resources = [aws_ebs_volume.data.arn]
  }

  statement {
    sid       = "AttachToTaggedInstances"
    effect    = "Allow"
    actions   = ["ec2:AttachVolume"]
    resources = ["arn:${local.partition}:ec2:${var.region}:${local.account_id}:instance/*"]

    # A tag of its own: the shared Component tag can be overridden by callers.
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/NodeGroup"
      values   = [local.name]
    }
  }

  statement {
    sid       = "ClaimFixedPrivateIp"
    effect    = "Allow"
    actions   = ["ec2:AssignPrivateIpAddresses"]
    resources = ["arn:${local.partition}:ec2:${var.region}:${local.account_id}:network-interface/*"]

    # A tag of its own: the shared Component tag can be overridden by callers.
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/FixedIpOwner"
      values   = [local.name]
    }
  }

  statement {
    sid       = "UseVolumeKey"
    effect    = "Allow"
    actions   = ["kms:CreateGrant", "kms:Decrypt", "kms:DescribeKey", "kms:GenerateDataKeyWithoutPlaintext"]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "attach" {
  name   = "reattach-data-volume"
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.attach.json
}

resource "aws_iam_role_policy" "additional" {
  count = var.attach_additional_policy ? 1 : 0

  name   = "component"
  role   = aws_iam_role.this.id
  policy = var.additional_policy_json
}

resource "aws_iam_instance_profile" "this" {
  name = "${local.name}-instance"
  role = aws_iam_role.this.name

  tags = local.base_tags
}

# ---------------------------------------------------------------------------
# Launch template and group
# ---------------------------------------------------------------------------

resource "aws_launch_template" "this" {
  # checkov:skip=CKV_AWS_88:Off by default; only the throwaway data-jump-host turns it on.
  name_prefix   = "${local.name}-"
  image_id      = var.ami_id
  instance_type = var.instance_type
  ebs_optimized = true

  iam_instance_profile {
    arn = aws_iam_instance_profile.this.arn
  }

  network_interfaces {
    device_index                = 0
    associate_public_ip_address = var.associate_public_ip_address
    delete_on_termination       = true
    security_groups             = var.security_group_ids
    subnet_id                   = var.subnet_id
  }

  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      volume_size           = var.root_volume_size
      volume_type           = "gp3"
      encrypted             = true
      kms_key_id            = var.kms_key_arn
      delete_on_termination = true
    }
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  monitoring {
    enabled = false
  }

  user_data = base64encode(templatefile("${path.module}/templates/prelude.sh.tpl", {
    region           = var.region
    volume_id        = aws_ebs_volume.data.id
    mount_path       = var.data_mount_path
    component_script = var.user_data
    fixed_ip         = var.fixed_private_ip
  }))

  tag_specifications {
    resource_type = "instance"
    tags          = merge(local.base_tags, { Name = local.name, NodeGroup = local.name })
  }

  tag_specifications {
    resource_type = "volume"
    tags          = merge(local.base_tags, { Name = "${local.name}-root" })
  }

  # The boot script may re-assign the fixed IP only on interfaces carrying this tag.
  tag_specifications {
    resource_type = "network-interface"
    tags          = merge(local.base_tags, { Name = "${local.name}-eni", FixedIpOwner = local.name })
  }

  update_default_version = true

  tags = local.base_tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_autoscaling_group" "this" {
  name                = local.name
  min_size            = 1
  max_size            = 1
  desired_capacity    = 1
  vpc_zone_identifier = [var.subnet_id]

  health_check_type         = "EC2"
  health_check_grace_period = var.health_check_grace_period

  # Terminate before launch: the fixed IP and the data volume can be held by only
  # one instance at a time.
  instance_maintenance_policy {
    min_healthy_percentage = 0
    max_healthy_percentage = 100
  }

  dynamic "launch_template" {
    for_each = length(var.spot_instance_types) == 0 ? [1] : []
    content {
      id      = aws_launch_template.this.id
      version = aws_launch_template.this.latest_version
    }
  }

  # The data volume pins the node to one AZ, where a single Spot type is often out
  # of capacity; the group takes whichever listed type is available.
  dynamic "mixed_instances_policy" {
    for_each = length(var.spot_instance_types) > 0 ? [1] : []
    content {
      instances_distribution {
        on_demand_base_capacity                  = 0
        on_demand_percentage_above_base_capacity = var.on_demand ? 100 : 0
        on_demand_allocation_strategy            = "prioritized"
        # Unused when on-demand, but moving a live group off lowest-price is rejected: the
        # provider resends its stored spot_instance_pools, which only lowest-price accepts.
        spot_allocation_strategy = var.on_demand ? "lowest-price" : "price-capacity-optimized"
      }

      launch_template {
        launch_template_specification {
          launch_template_id = aws_launch_template.this.id
          version            = aws_launch_template.this.latest_version
        }

        dynamic "override" {
          for_each = var.spot_instance_types
          content {
            instance_type = override.value
          }
        }
      }
    }
  }

  # The boot script uses the instance role immediately: the role's policies must
  # exist before the first instance launches (IAM is eventually consistent, so an
  # update racing the launch makes the first boot fail with UnauthorizedOperation).
  depends_on = [
    aws_iam_role_policy.attach,
    aws_iam_role_policy.additional,
    aws_iam_instance_profile.this,
  ]

  dynamic "tag" {
    for_each = merge(local.base_tags, { Name = local.name, NodeGroup = local.name })
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }

  # Off by default: version bumps then replace the instance only when an operator
  # terminates it during a drained, per-region upgrade.
  dynamic "instance_refresh" {
    for_each = var.replace_on_change ? [1] : []
    content {
      strategy = "Rolling"

      preferences {
        min_healthy_percentage = 0
        max_healthy_percentage = 100
      }
    }
  }

  # Desired/min/max never change.
  lifecycle {
    ignore_changes = [desired_capacity]
  }
}
