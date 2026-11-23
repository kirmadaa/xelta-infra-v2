# -----------------------------------------------------------------------------
# modules/dr-automation/main.tf
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  partition   = data.aws_partition.current.partition
  account_id  = data.aws_caller_identity.current.account_id

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "dr-automation"
      ManagedBy   = "terraform"
    },
    var.tags,
  )

  service_arns = [
    for s in var.service_names :
    "arn:${local.partition}:ecs:${var.region}:${local.account_id}:service/${var.cluster_name}/${s}"
  ]
}

data "archive_file" "spot_fallback" {
  type        = "zip"
  source_file = "${path.module}/src/spot_fallback.py"
  output_path = "${path.module}/.build/spot_fallback.zip"
}

data "aws_iam_policy_document" "trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "spot_fallback" {
  name                 = "${local.name_prefix}-spot-fallback"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  permissions_boundary = var.permissions_boundary_arn

  tags = local.base_tags
}

data "aws_iam_policy_document" "spot_fallback" {
  statement {
    sid       = "InspectServices"
    effect    = "Allow"
    actions   = ["ecs:DescribeServices"]
    resources = local.service_arns
  }

  statement {
    sid       = "SwitchStrategy"
    effect    = "Allow"
    actions   = ["ecs:UpdateService"]
    resources = local.service_arns
  }

  statement {
    sid       = "Notify"
    effect    = "Allow"
    actions   = ["sns:Publish"]
    resources = [var.alerts_topic_arn]
  }

  statement {
    sid       = "NotifyKey"
    effect    = "Allow"
    actions   = ["kms:GenerateDataKey*", "kms:Decrypt"]
    resources = [var.alerts_kms_key_arn]
  }
}

resource "aws_iam_role_policy" "spot_fallback" {
  name   = "spot-fallback"
  role   = aws_iam_role.spot_fallback.id
  policy = data.aws_iam_policy_document.spot_fallback.json
}

resource "aws_iam_role_policy_attachment" "logs" {
  role       = aws_iam_role.spot_fallback.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_cloudwatch_log_group" "spot_fallback" {
  name              = "/aws/lambda/${local.name_prefix}-spot-fallback"
  retention_in_days = 30
  kms_key_id        = var.logs_kms_key_arn

  tags = local.base_tags
}

resource "aws_lambda_function" "spot_fallback" {
  function_name = "${local.name_prefix}-spot-fallback"
  description   = "Switches ECS services to on-demand Fargate when Spot capacity is unavailable"
  role          = aws_iam_role.spot_fallback.arn
  runtime       = "python3.12"
  architectures = ["arm64"]
  handler       = "spot_fallback.handler"
  timeout       = 30

  filename         = data.archive_file.spot_fallback.output_path
  source_code_hash = data.archive_file.spot_fallback.output_base64sha256

  reserved_concurrent_executions = 1

  environment {
    variables = {
      CLUSTER_NAME  = var.cluster_name
      SERVICE_NAMES = join(",", var.service_names)
      TOPIC_ARN     = var.alerts_topic_arn
    }
  }

  tracing_config {
    mode = "Active"
  }

  depends_on = [aws_cloudwatch_log_group.spot_fallback, aws_iam_role_policy_attachment.logs]

  tags = local.base_tags
}

resource "aws_cloudwatch_event_rule" "placement_failure" {
  name        = "${local.name_prefix}-ecs-placement-failure"
  description = "ECS cannot place tasks (Fargate Spot capacity shortage)"

  event_pattern = jsonencode({
    source        = ["aws.ecs"]
    "detail-type" = ["ECS Service Action"]
    detail = {
      eventName  = ["SERVICE_TASK_PLACEMENT_FAILURE"]
      clusterArn = [var.cluster_arn]
    }
  })

  tags = local.base_tags
}

resource "aws_cloudwatch_event_target" "placement_failure" {
  rule = aws_cloudwatch_event_rule.placement_failure.name
  arn  = aws_lambda_function.spot_fallback.arn
}

resource "aws_lambda_permission" "events" {
  statement_id  = "AllowEventBridgeInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.spot_fallback.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.placement_failure.arn
}
