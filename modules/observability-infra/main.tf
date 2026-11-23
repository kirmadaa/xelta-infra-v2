# -----------------------------------------------------------------------------
# modules/observability-infra/main.tf
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  account_id  = data.aws_caller_identity.current.account_id
  partition   = data.aws_partition.current.partition

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "observability"
      ManagedBy   = "terraform"
    },
    var.tags,
  )

  buckets = {
    loki  = var.loki_retention_days
    tempo = var.tempo_retention_days
  }
}

# ---------------------------------------------------------------------------
# Object storage for Loki and Tempo
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "this" {
  for_each = local.buckets

  bucket        = "${local.name_prefix}-${each.key}-${local.account_id}"
  force_destroy = false

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-${each.key}" })
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  for_each = aws_s3_bucket.this

  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id

  rule {
    id     = "retention-backstop"
    status = "Enabled"

    filter {}

    expiration {
      days = local.buckets[each.key]
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 3
    }
  }
}

data "aws_iam_policy_document" "bucket_tls" {
  for_each = aws_s3_bucket.this

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [each.value.arn, "${each.value.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id
  policy = data.aws_iam_policy_document.bucket_tls[each.key].json

  depends_on = [aws_s3_bucket_public_access_block.this]
}

# ---------------------------------------------------------------------------
# Alert topic with a dedicated key so CloudWatch and EventBridge can publish
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "alerts_key" {
  statement {
    sid       = "AccountAdministration"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }
  }

  statement {
    sid       = "AllowAlarmAndEventPublishers"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey*"]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com", "events.amazonaws.com", "sns.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_kms_key" "alerts" {
  description             = "${local.name_prefix} alert topic encryption"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.alerts_key.json

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-kms-alerts" })
}

resource "aws_kms_alias" "alerts" {
  name          = "alias/${var.org}/${var.env}/${var.region_short}/alerts"
  target_key_id = aws_kms_key.alerts.key_id
}

resource "aws_sns_topic" "alerts" {
  name              = "${local.name_prefix}-alerts"
  kms_master_key_id = aws_kms_key.alerts.arn

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-alerts" })
}

data "aws_iam_policy_document" "alerts_topic" {
  statement {
    sid       = "AllowAwsServicesToPublish"
    effect    = "Allow"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]

    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com", "events.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts_topic.json
}

resource "aws_sns_topic_subscription" "email" {
  count = var.alert_email == "" ? 0 : 1

  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_sns_topic_subscription" "pager" {
  count = nonsensitive(var.pager_https_endpoint) == "" ? 0 : 1

  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "https"
  endpoint  = var.pager_https_endpoint
}

# ---------------------------------------------------------------------------
# IRSA roles for the observability add-ons
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "loki" {
  statement {
    sid       = "Objects"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.this["loki"].arn}/*"]
  }

  statement {
    sid       = "Bucket"
    effect    = "Allow"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [aws_s3_bucket.this["loki"].arn]
  }

  statement {
    sid       = "Key"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [var.kms_key_arn]
  }
}

data "aws_iam_policy_document" "tempo" {
  statement {
    sid       = "Objects"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.this["tempo"].arn}/*"]
  }

  statement {
    sid       = "Bucket"
    effect    = "Allow"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [aws_s3_bucket.this["tempo"].arn]
  }

  statement {
    sid       = "Key"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [var.kms_key_arn]
  }
}

# CloudWatch exporter: read-only on a short allow-list of AWS service metrics.
data "aws_iam_policy_document" "cloudwatch_exporter" {
  statement {
    sid    = "ReadMetrics"
    effect = "Allow"
    actions = [
      "cloudwatch:GetMetricData",
      "cloudwatch:GetMetricStatistics",
      "cloudwatch:ListMetrics",
      "tag:GetResources",
    ]
    resources = ["*"]
  }
}

# Prometheus finds Fargate task metric endpoints through Cloud Map.
data "aws_iam_policy_document" "prometheus" {
  statement {
    sid    = "DiscoverEcsServices"
    effect = "Allow"
    actions = [
      "servicediscovery:ListNamespaces",
      "servicediscovery:ListServices",
      "servicediscovery:ListInstances",
      "servicediscovery:DiscoverInstances",
      "servicediscovery:GetInstancesHealthStatus",
    ]
    resources = ["*"]
  }
}

# Alertmanager publishes the utilisation alert to the agent scale-out topic
# with SigV4; the topic ARN is supplied by the caller through a separate policy.
data "aws_iam_policy_document" "alertmanager" {
  statement {
    sid       = "PublishAlerts"
    effect    = "Allow"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
  }

  statement {
    sid       = "AlertKey"
    effect    = "Allow"
    actions   = ["kms:GenerateDataKey*", "kms:Decrypt"]
    resources = [aws_kms_key.alerts.arn]
  }
}

locals {
  irsa_roles = {
    loki = {
      service_account = "loki"
      policy          = data.aws_iam_policy_document.loki.json
    }
    tempo = {
      service_account = "tempo"
      policy          = data.aws_iam_policy_document.tempo.json
    }
    cloudwatch-exporter = {
      service_account = "cloudwatch-exporter"
      policy          = data.aws_iam_policy_document.cloudwatch_exporter.json
    }
    prometheus = {
      service_account = "prometheus"
      policy          = data.aws_iam_policy_document.prometheus.json
    }
    alertmanager = {
      service_account = "alertmanager"
      policy          = data.aws_iam_policy_document.alertmanager.json
    }
  }
}

module "irsa" {
  source   = "../iam-service-account-role"
  for_each = local.irsa_roles

  org          = var.org
  env          = var.env
  region_short = var.region_short

  service_name = each.value.service_account
  namespace    = "observability"

  oidc_issuer_url          = var.oidc_issuer_url
  oidc_provider_arn        = var.oidc_provider_arn
  permissions_boundary_arn = var.permissions_boundary_arn
  attach_inline_policy     = true
  inline_policy_json       = each.value.policy

  tags = local.base_tags
}

# ---------------------------------------------------------------------------
# CloudWatch alarms that do not depend on the k3s-hosted stack
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  count = var.alb_arn_suffix == "" ? 0 : 1

  alarm_name          = "${local.name_prefix}-alb-5xx-rate"
  alarm_description   = "ALB target 5xx responses exceed 1% of requests for 10 minutes (PRD s18 API latency/5xx)"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  threshold           = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]

  metric_query {
    id          = "rate"
    expression  = "100 * errors / MAX([errors, requests])"
    label       = "5xx percent"
    return_data = true
  }

  metric_query {
    id = "errors"
    metric {
      metric_name = "HTTPCode_Target_5XX_Count"
      namespace   = "AWS/ApplicationELB"
      period      = 300
      stat        = "Sum"
      dimensions  = { LoadBalancer = var.alb_arn_suffix }
    }
  }

  metric_query {
    id = "requests"
    metric {
      metric_name = "RequestCount"
      namespace   = "AWS/ApplicationELB"
      period      = 300
      stat        = "Sum"
      dimensions  = { LoadBalancer = var.alb_arn_suffix }
    }
  }

  tags = local.base_tags
}

resource "aws_cloudwatch_metric_alarm" "unhealthy_hosts" {
  for_each = var.alb_arn_suffix == "" ? {} : var.target_group_arn_suffixes

  alarm_name          = "${local.name_prefix}-${each.key}-unhealthy-hosts"
  alarm_description   = "Target group ${each.key} has unhealthy targets for 5 minutes"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 5
  threshold           = 0
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
    TargetGroup  = each.value
  }

  tags = local.base_tags
}

resource "aws_cloudwatch_metric_alarm" "no_healthy_hosts" {
  for_each = var.alb_arn_suffix == "" ? {} : var.target_group_arn_suffixes

  alarm_name          = "${local.name_prefix}-${each.key}-no-healthy-hosts"
  alarm_description   = "Target group ${each.key} has no healthy targets: region is failing its health checks"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 2
  threshold           = 1
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HealthyHostCount"
  statistic           = "Minimum"
  period              = 60
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
    TargetGroup  = each.value
  }

  tags = local.base_tags
}

resource "aws_cloudwatch_metric_alarm" "nat_port_allocation" {
  count = var.nat_gateway_id == "" ? 0 : 1

  alarm_name          = "${local.name_prefix}-nat-port-allocation"
  alarm_description   = "NAT gateway cannot allocate ports"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  threshold           = 0
  namespace           = "AWS/NATGateway"
  metric_name         = "ErrorPortAllocation"
  statistic           = "Sum"
  period              = 300
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  dimensions = { NatGatewayId = var.nat_gateway_id }

  tags = local.base_tags
}

resource "aws_cloudwatch_metric_alarm" "k3s_server_status" {
  count = var.k3s_server_asg_name == "" ? 0 : 1

  alarm_name          = "${local.name_prefix}-k3s-server-status-check"
  alarm_description   = "k3s server instance failed EC2 status checks; the region will drain at Cloudflare (PRD s9)"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  threshold           = 0
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed"
  statistic           = "Maximum"
  period              = 60
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]

  dimensions = { AutoScalingGroupName = var.k3s_server_asg_name }

  tags = local.base_tags
}

resource "aws_cloudwatch_metric_alarm" "ecs_cpu" {
  for_each = var.ecs_cluster_name == "" ? toset([]) : toset(var.ecs_service_names)

  alarm_name          = "${local.name_prefix}-ecs-${each.value}-cpu-high"
  alarm_description   = "ECS service ${each.value} CPU above 90% for 15 minutes"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  threshold           = 90
  namespace           = "AWS/ECS"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 300
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  dimensions = {
    ClusterName = var.ecs_cluster_name
    ServiceName = each.value
  }

  tags = local.base_tags
}

resource "aws_cloudwatch_metric_alarm" "ecs_memory" {
  for_each = var.ecs_cluster_name == "" ? toset([]) : toset(var.ecs_service_names)

  alarm_name          = "${local.name_prefix}-ecs-${each.value}-memory-high"
  alarm_description   = "ECS service ${each.value} memory above 90% for 10 minutes (PRD s18 memory pressure)"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  threshold           = 90
  namespace           = "AWS/ECS"
  metric_name         = "MemoryUtilization"
  statistic           = "Average"
  period              = 300
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  dimensions = {
    ClusterName = var.ecs_cluster_name
    ServiceName = each.value
  }

  tags = local.base_tags
}

# Spot interruptions are informational unless frequent (PRD s18).
resource "aws_cloudwatch_event_rule" "spot_interruption" {
  name        = "${local.name_prefix}-spot-interruption"
  description = "EC2 Spot interruption warnings in this region"

  event_pattern = jsonencode({
    source        = ["aws.ec2"]
    "detail-type" = ["EC2 Spot Instance Interruption Warning"]
  })

  tags = local.base_tags
}

resource "aws_cloudwatch_event_target" "spot_interruption" {
  rule = aws_cloudwatch_event_rule.spot_interruption.name
  arn  = aws_sns_topic.alerts.arn
}

# ---------------------------------------------------------------------------
# Publish for the GitOps repository
# ---------------------------------------------------------------------------

resource "aws_ssm_parameter" "published" {
  for_each = {
    loki_bucket      = aws_s3_bucket.this["loki"].id
    tempo_bucket     = aws_s3_bucket.this["tempo"].id
    alerts_topic_arn = aws_sns_topic.alerts.arn
  }

  name        = "/platform/tf/${var.env}/${var.region}/observability/${each.key}"
  type        = "String"
  value       = each.value
  description = "Observability ${each.key} for ${local.name_prefix}"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "irsa" {
  for_each = module.irsa

  name        = "/platform/tf/${var.env}/${var.region}/observability/irsa_role_arn/${each.key}"
  type        = "String"
  value       = each.value.role_arn
  description = "IRSA role for ${each.key}"
  tags        = local.base_tags
}
