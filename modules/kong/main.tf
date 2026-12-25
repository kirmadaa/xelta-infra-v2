# -----------------------------------------------------------------------------
# modules/kong/main.tf  (PRD s8)
#
#   task (Fargate)
#     config_fetch  init container: downloads kong.yml from S3 into a volume
#     kong          proxy :8000, status :8100, admin 127.0.0.1:8001 (never mapped)
#
# The platform team supplies a baseline kong.yml with a health route only;
# developers own everything after that. Terraform therefore creates the object
# once and ignores later content changes made by the Kong configuration pipeline.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  account_id  = data.aws_caller_identity.current.account_id

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "kong"
      ManagedBy   = "terraform"
    },
    var.tags,
  )

  baseline_config = <<-YAML
    _format_version: "3.0"
    _transform: true

    # Baseline shipped by the platform team. Developers own this file from the
    # first merge to the Kong configuration repository; the pipeline validates it
    # with decK and uploads each version to this bucket.

    services:
      - name: platform-health
        url: http://127.0.0.1:8100
        routes:
          - name: healthz
            paths: ["/healthz"]
            methods: ["GET", "HEAD"]
            strip_path: false
            plugins:
              - name: request-termination
                config:
                  status_code: 200
                  message: ok

    plugins:
      - name: prometheus
  YAML
}

# ---------------------------------------------------------------------------
# Configuration bucket
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "config" {
  bucket        = "${local.name_prefix}-kong-config-${local.account_id}"
  force_destroy = var.force_destroy

  tags = merge(local.base_tags, { Name = "${local.name_prefix}-kong-config" })
}

resource "aws_s3_bucket_versioning" "config" {
  bucket = aws_s3_bucket.config.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "config" {
  bucket = aws_s3_bucket.config.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "config" {
  bucket = aws_s3_bucket.config.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "config" {
  bucket = aws_s3_bucket.config.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "config" {
  bucket = aws_s3_bucket.config.id

  rule {
    id     = "expire-old-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      newer_noncurrent_versions = 50
      noncurrent_days           = 90
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "config_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.config.arn, "${aws_s3_bucket.config.arn}/*"]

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

resource "aws_s3_bucket_policy" "config" {
  bucket = aws_s3_bucket.config.id
  policy = data.aws_iam_policy_document.config_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.config]
}

resource "aws_s3_object" "baseline" {
  bucket                 = aws_s3_bucket.config.id
  key                    = var.config_s3_key
  content                = local.baseline_config
  content_type           = "application/x-yaml"
  server_side_encryption = "aws:kms"
  kms_key_id             = var.kms_key_arn

  # The Kong configuration pipeline owns the object after the first apply.
  lifecycle {
    ignore_changes = [content, etag, source_hash, metadata, tags, tags_all]
  }
}

# ---------------------------------------------------------------------------
# Service
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "task" {
  statement {
    sid       = "ReadKongConfig"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${aws_s3_bucket.config.arn}/*"]
  }

  statement {
    sid       = "LocateKongConfig"
    effect    = "Allow"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [aws_s3_bucket.config.arn]
  }

  statement {
    sid       = "DecryptKongConfig"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [var.kms_key_arn]
  }
}

module "service" {
  source = "../ecs-fargate-service"

  org          = var.org
  env          = var.env
  region       = var.region
  region_short = var.region_short
  service_name = "kong"
  cluster_name = var.cluster_name
  cluster_arn  = var.cluster_arn

  task_cpu        = var.task_cpu
  task_memory     = var.task_memory
  container_image = var.kong_image
  container_port  = 8000
  extra_ports     = [{ name = "status", port = 8100 }]

  health_check_command = ["CMD-SHELL", "kong health"]

  container_environment = concat(
    [{ name = "KONG_DATABASE", value = "off" }],
    var.image_renders_config ? [] : [
      { name = "KONG_DECLARATIVE_CONFIG", value = "/kong/kong.yml" },
      { name = "KONG_PLUGINS", value = "bundled" },
      { name = "KONG_ADMIN_LISTEN", value = "127.0.0.1:8001" },
    ],
    [
      { name = "KONG_PROXY_LISTEN", value = "0.0.0.0:8000 reuseport backlog=16384" },
      { name = "KONG_STATUS_LISTEN", value = "0.0.0.0:8100" },
      { name = "KONG_LOG_LEVEL", value = "notice" },
      { name = "KONG_PROXY_ACCESS_LOG", value = "/dev/stdout json_combined" },
      { name = "KONG_ADMIN_ACCESS_LOG", value = "off" },
      { name = "KONG_PROXY_ERROR_LOG", value = "/dev/stderr" },
      { name = "KONG_TRUSTED_IPS", value = join(",", concat([var.vpc_cidr], var.trusted_peer_cidrs)) },
      { name = "KONG_REAL_IP_HEADER", value = "X-Forwarded-For" },
      { name = "KONG_REAL_IP_RECURSIVE", value = "on" },
      { name = "KONG_NGINX_WORKER_PROCESSES", value = "1" },
      { name = "KONG_NGINX_HTTP_LOG_FORMAT", value = "json_combined escape=json '{\"time\":\"$time_iso8601\",\"method\":\"$request_method\",\"uri\":\"$uri\",\"status\":$status,\"bytes\":$body_bytes_sent,\"duration\":$request_time,\"upstream\":\"$upstream_addr\",\"upstream_status\":\"$upstream_status\",\"request_id\":\"$request_id\"}'" },
      { name = "TRAEFIK_HOST", value = var.traefik_host },
    ],
  )

  env_bucket_arn       = var.env_bucket_arn
  env_file_object_keys = var.env_file_object_keys

  extra_container_definitions = var.image_renders_config ? [] : [
    {
      name       = "config_fetch"
      image      = var.config_fetcher_image
      essential  = false
      entryPoint = ["aws"]
      command    = ["s3", "cp", "s3://${aws_s3_bucket.config.id}/${var.config_s3_key}", "/kong/kong.yml", "--region", var.region]

      mountPoints = [{ sourceVolume = "kong-config", containerPath = "/kong", readOnly = false }]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.init.name
          "awslogs-region"        = var.region
          "awslogs-stream-prefix" = "config-fetch"
        }
      }
    },
  ]

  ephemeral_volumes = var.image_renders_config ? [] : ["kong-config"]
  main_mount_points = var.image_renders_config ? [] : [{ sourceVolume = "kong-config", containerPath = "/kong", readOnly = true }]
  main_depends_on   = var.image_renders_config ? [] : [{ containerName = "config_fetch", condition = "SUCCESS" }]

  permissions_boundary_arn = var.permissions_boundary_arn
  create_task_role_policy  = true
  task_role_policy_json    = data.aws_iam_policy_document.task.json
  kms_key_arn              = var.kms_key_arn
  logs_kms_key_arn         = var.logs_kms_key_arn

  subnet_ids         = var.subnet_ids
  security_group_ids = var.security_group_ids

  load_balancers = [{ target_group_arn = var.alb_target_group_arn, container_port = 8000 }]

  private_namespace_id       = var.private_namespace_id
  capacity_provider_strategy = var.capacity_provider_strategy
  desired_count              = var.desired_count
  min_capacity               = var.min_capacity
  max_capacity               = var.max_capacity

  tags = local.base_tags
}

resource "aws_cloudwatch_log_group" "init" {
  name              = "/ecs/${local.name_prefix}-ecs-kong/config-fetch"
  retention_in_days = 7
  kms_key_id        = var.logs_kms_key_arn

  tags = local.base_tags
}

resource "aws_ssm_parameter" "config_bucket" {
  name        = "/platform/tf/${var.env}/${var.region}/kong/config_bucket"
  type        = "String"
  value       = aws_s3_bucket.config.id
  description = "Bucket the Kong configuration pipeline uploads kong.yml to"
  tags        = local.base_tags
}
