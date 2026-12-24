# -----------------------------------------------------------------------------
# modules/ecs-cluster/main.tf  (PRD s7)
# Fargate + Fargate Spot cluster, Cloud Map private namespace, and the
# per-region S3 bucket for ECS environment files.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}

locals {
  name_prefix    = "${var.org}-${var.env}-${var.region_short}"
  namespace_name = coalesce(var.namespace_name, "ecs.${var.region}.platform.internal")
  account_id     = data.aws_caller_identity.current.account_id

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "ecs-cluster"
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

resource "aws_cloudwatch_log_group" "exec" {
  name              = "/ecs/${local.name_prefix}/exec"
  retention_in_days = 30
  kms_key_id        = var.logs_kms_key_arn

  tags = local.base_tags
}

resource "aws_ecs_cluster" "this" {
  name = "${local.name_prefix}-ecs"

  setting {
    name  = "containerInsights"
    value = var.enable_container_insights ? "enabled" : "disabled"
  }

  configuration {
    execute_command_configuration {
      kms_key_id = var.kms_key_arn
      logging    = "OVERRIDE"

      log_configuration {
        cloud_watch_encryption_enabled = true
        cloud_watch_log_group_name     = aws_cloudwatch_log_group.exec.name
      }
    }
  }

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-ecs" })
}

resource "aws_ecs_cluster_capacity_providers" "this" {
  cluster_name       = aws_ecs_cluster.this.name
  capacity_providers = ["FARGATE", "FARGATE_SPOT"]

  # Default for any service that does not set its own strategy:
  # one on-demand task, then 20% on-demand / 80% Spot.
  default_capacity_provider_strategy {
    capacity_provider = "FARGATE"
    base              = 1
    weight            = 1
  }

  default_capacity_provider_strategy {
    capacity_provider = "FARGATE_SPOT"
    base              = 0
    weight            = 4
  }
}

resource "aws_service_discovery_private_dns_namespace" "this" {
  name        = local.namespace_name
  description = "ECS service discovery for ${local.name_prefix}"
  vpc         = var.vpc_id

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-cloudmap" })
}

# ---------------------------------------------------------------------------
# Environment-file bucket (PRD s7 "Environment configuration")
# Terraform creates the bucket and policy, never the contents: CI uploads the
# .env objects so values stay out of state.
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "env" {
  bucket        = "${local.name_prefix}-ecs-env-${local.account_id}"
  force_destroy = var.force_destroy

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-ecs-env" })
}

resource "aws_s3_bucket_versioning" "env" {
  bucket = aws_s3_bucket.env.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "env" {
  bucket = aws_s3_bucket.env.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "env" {
  bucket = aws_s3_bucket.env.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "env" {
  bucket = aws_s3_bucket.env.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "env" {
  bucket = aws_s3_bucket.env.id

  rule {
    id     = "expire-old-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 90
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "env_bucket" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.env.arn,
      "${aws_s3_bucket.env.arn}/*",
    ]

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

resource "aws_s3_bucket_policy" "env" {
  bucket = aws_s3_bucket.env.id
  policy = data.aws_iam_policy_document.env_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.env]
}
