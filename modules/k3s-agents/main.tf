# -----------------------------------------------------------------------------
# modules/k3s-agents/main.tf  (PRD s9 "Agents", s10 "Node scaling")
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  name        = "${local.name_prefix}-k3s-agents-spot"
  partition   = data.aws_partition.current.partition
  account_id  = data.aws_caller_identity.current.account_id

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "k3s-agents"
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

# ---------------------------------------------------------------------------
# Instance role
# ---------------------------------------------------------------------------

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

resource "aws_iam_role" "agent" {
  name                 = "${local.name}-instance"
  assume_role_policy   = data.aws_iam_policy_document.ec2_trust.json
  permissions_boundary = var.permissions_boundary_arn

  tags = merge(local.base_tags, { Name = "${local.name}-instance" })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.agent.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "agent" {
  statement {
    sid       = "ReadJoinToken"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [var.join_token_secret_arn]
  }

  statement {
    sid       = "DecryptJoinToken"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [var.kms_key_arn, var.secrets_kms_key_arn]
  }

  statement {
    sid       = "EcrLogin"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid    = "PullFromRegionalRegistry"
    effect = "Allow"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchImportUpstreamImage",
      "ecr:CreateRepository",
    ]
    resources = ["arn:${local.partition}:ecr:${var.region}:${local.account_id}:repository/*"]
  }
}

resource "aws_iam_role_policy" "agent" {
  name   = "agent"
  role   = aws_iam_role.agent.id
  policy = data.aws_iam_policy_document.agent.json
}

resource "aws_iam_instance_profile" "agent" {
  name = "${local.name}-instance"
  role = aws_iam_role.agent.name

  tags = local.base_tags
}

# ---------------------------------------------------------------------------
# Launch template and Spot-only ASG
# ---------------------------------------------------------------------------

resource "aws_launch_template" "agent" {
  name_prefix   = "${local.name}-"
  image_id      = var.ami_id
  instance_type = var.instance_types[0]
  ebs_optimized = true

  iam_instance_profile {
    arn = aws_iam_instance_profile.agent.arn
  }

  network_interfaces {
    device_index                = 0
    associate_public_ip_address = false
    delete_on_termination       = true
    security_groups             = var.security_group_ids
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

  user_data = base64encode(templatefile("${path.module}/templates/agent.sh.tpl", {
    region                      = var.region
    server_ip                   = var.server_private_ip
    join_token_secret_arn       = var.join_token_secret_arn
    k3s_version                 = var.k3s_version
    ecr_credential_provider_url = var.ecr_credential_provider_url == null ? "" : var.ecr_credential_provider_url
  }))

  tag_specifications {
    resource_type = "instance"
    tags          = merge(local.base_tags, { Name = local.name, Lifecycle = "spot" })
  }

  tag_specifications {
    resource_type = "volume"
    tags          = merge(local.base_tags, { Name = "${local.name}-root" })
  }

  update_default_version = true

  tags = local.base_tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_autoscaling_group" "agent" {
  name                = local.name
  min_size            = var.min_size
  max_size            = var.max_size
  desired_capacity    = var.min_size
  vpc_zone_identifier = var.subnet_ids

  capacity_rebalance        = true
  health_check_type         = "EC2"
  health_check_grace_period = 300
  default_instance_warmup   = 120

  mixed_instances_policy {
    instances_distribution {
      on_demand_base_capacity                  = 0
      on_demand_percentage_above_base_capacity = 0
      spot_allocation_strategy                 = "price-capacity-optimized"
    }

    launch_template {
      launch_template_specification {
        launch_template_id = aws_launch_template.agent.id
        version            = aws_launch_template.agent.latest_version
      }

      dynamic "override" {
        for_each = var.instance_types
        content {
          instance_type = override.value
        }
      }
    }
  }

  # Lets the termination handler cordon and drain before the instance goes away.
  initial_lifecycle_hook {
    name                 = "drain-on-terminate"
    lifecycle_transition = "autoscaling:EC2_INSTANCE_TERMINATING"
    heartbeat_timeout    = 300
    default_result       = "CONTINUE"
  }

  dynamic "tag" {
    for_each = merge(local.base_tags, {
      Name                                                      = local.name
      Lifecycle                                                 = "spot"
      "aws-node-termination-handler/managed"                    = "true"
      "k8s.io/cluster-autoscaler/enabled"                       = "true"
      "k8s.io/cluster-autoscaler/${var.cluster_name}"           = "owned"
      "k8s.io/cluster-autoscaler/node-template/label/lifecycle" = "spot"
    })
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }

  # Cluster Autoscaler and the scale-out hook own the desired count.
  lifecycle {
    ignore_changes = [desired_capacity]
  }
}

# ---------------------------------------------------------------------------
# Node Termination Handler queue (queue mode)
# ---------------------------------------------------------------------------

resource "aws_sqs_queue" "nth" {
  name                      = "${local.name}-nth"
  message_retention_seconds = 300
  sqs_managed_sse_enabled   = true

  tags = merge(local.base_tags, { Name = "${local.name}-nth" })
}

data "aws_iam_policy_document" "nth_queue" {
  statement {
    sid       = "AllowEventBridgeAndAutoScaling"
    effect    = "Allow"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.nth.arn]

    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com", "sqs.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_sqs_queue_policy" "nth" {
  queue_url = aws_sqs_queue.nth.id
  policy    = data.aws_iam_policy_document.nth_queue.json
}

resource "aws_cloudwatch_event_rule" "nth" {
  for_each = {
    spot-interruption = jsonencode({
      source        = ["aws.ec2"]
      "detail-type" = ["EC2 Spot Instance Interruption Warning"]
    })
    rebalance = jsonencode({
      source        = ["aws.ec2"]
      "detail-type" = ["EC2 Instance Rebalance Recommendation"]
    })
    asg-terminate = jsonencode({
      source        = ["aws.autoscaling"]
      "detail-type" = ["EC2 Instance-terminate Lifecycle Action"]
      detail        = { AutoScalingGroupName = [local.name] }
    })
    state-change = jsonencode({
      source        = ["aws.ec2"]
      "detail-type" = ["EC2 Instance State-change Notification"]
    })
  }

  name          = "${local.name}-${each.key}"
  description   = "k3s agent ${each.key} events for the termination handler"
  event_pattern = each.value

  tags = local.base_tags
}

resource "aws_cloudwatch_event_target" "nth" {
  for_each = aws_cloudwatch_event_rule.nth

  rule = each.value.name
  arn  = aws_sqs_queue.nth.arn
}

# ---------------------------------------------------------------------------
# Scale-out hook: utilisation alert -> SNS -> Lambda -> ASG +1
# ---------------------------------------------------------------------------

data "archive_file" "scale_out" {
  type        = "zip"
  source_file = "${path.module}/src/scale_out.py"
  output_path = "${path.module}/.build/scale_out.zip"
}

data "aws_iam_policy_document" "lambda_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "scale_out" {
  name                 = "${local.name}-scale-out"
  assume_role_policy   = data.aws_iam_policy_document.lambda_trust.json
  permissions_boundary = var.permissions_boundary_arn

  tags = local.base_tags
}

data "aws_iam_policy_document" "scale_out" {
  statement {
    sid       = "DescribeGroup"
    effect    = "Allow"
    actions   = ["autoscaling:DescribeAutoScalingGroups"]
    resources = ["*"]
  }

  statement {
    sid       = "RaiseDesiredCapacity"
    effect    = "Allow"
    actions   = ["autoscaling:SetDesiredCapacity"]
    resources = [aws_autoscaling_group.agent.arn]
  }
}

resource "aws_iam_role_policy" "scale_out" {
  name   = "scale-out"
  role   = aws_iam_role.scale_out.id
  policy = data.aws_iam_policy_document.scale_out.json
}

resource "aws_iam_role_policy_attachment" "scale_out_logs" {
  role       = aws_iam_role.scale_out.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_cloudwatch_log_group" "scale_out" {
  name              = "/aws/lambda/${local.name}-scale-out"
  retention_in_days = 30
  kms_key_id        = var.logs_kms_key_arn

  tags = local.base_tags
}

resource "aws_lambda_function" "scale_out" {
  function_name = "${local.name}-scale-out"
  description   = "Adds one k3s Spot agent when the utilisation alert fires"
  role          = aws_iam_role.scale_out.arn
  runtime       = "python3.12"
  architectures = ["arm64"]
  handler       = "scale_out.handler"
  timeout       = 30

  filename         = data.archive_file.scale_out.output_path
  source_code_hash = data.archive_file.scale_out.output_base64sha256

  reserved_concurrent_executions = 1

  environment {
    variables = {
      ASG_NAME = aws_autoscaling_group.agent.name
    }
  }

  tracing_config {
    mode = "Active"
  }

  depends_on = [aws_cloudwatch_log_group.scale_out, aws_iam_role_policy_attachment.scale_out_logs]

  tags = local.base_tags
}

resource "aws_sns_topic" "scale_out" {
  name              = "${local.name}-scale-out"
  kms_master_key_id = "alias/aws/sns"

  tags = local.base_tags
}

resource "aws_sns_topic_subscription" "scale_out" {
  topic_arn = aws_sns_topic.scale_out.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.scale_out.arn
}

resource "aws_lambda_permission" "scale_out" {
  statement_id  = "AllowSnsInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.scale_out.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.scale_out.arn
}

# ---------------------------------------------------------------------------
# Publish for the bootstrap and observability layers
# ---------------------------------------------------------------------------

resource "aws_ssm_parameter" "published" {
  for_each = {
    agents_asg_name     = aws_autoscaling_group.agent.name
    agents_role_name    = aws_iam_role.agent.name
    nth_queue_arn       = aws_sqs_queue.nth.arn
    nth_queue_url       = aws_sqs_queue.nth.url
    scale_out_topic_arn = aws_sns_topic.scale_out.arn
    agents_max_size     = tostring(var.max_size)
  }

  name        = "/platform/tf/${var.env}/${var.region}/k3s/${each.key}"
  type        = "String"
  value       = each.value
  description = "k3s agents ${each.key} for ${local.name_prefix}"
  tags        = local.base_tags
}
