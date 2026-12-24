# -----------------------------------------------------------------------------
# modules/kms/main.tf
# Xelta KMS module — four CMKs (data, logs, secrets, state) per region,
# with key policies, rotation, aliases, and SSM parameter publishing.
# -----------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Locals
# ---------------------------------------------------------------------------

locals {
  name_prefix = "${var.org}-${var.env}-${var.region_short}"
  ssm_prefix  = "/platform/tf/${var.env}/${var.region}/kms"

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "kms"
      ManagedBy   = "terraform"
    },
    var.tags
  )
}

data "aws_caller_identity" "current" {}

# ---------------------------------------------------------------------------
# Key policy template — allows the account root full CMK access.
# Individual resource policies (IAM) narrow this further.
# ---------------------------------------------------------------------------

locals {
  account_id = data.aws_caller_identity.current.account_id

  key_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "EnableRootAccountAccess"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${local.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        # Allow log delivery (VPC flow logs, ALB access logs) to write SSE-KMS objects
        Sid    = "AllowLogDeliveryService"
        Effect = "Allow"
        Principal = {
          Service = ["delivery.logs.amazonaws.com", "logging.s3.amazonaws.com"]
        }
        Action   = ["kms:GenerateDataKey*", "kms:Decrypt", "kms:DescribeKey"]
        Resource = "*"
        Condition = {
          StringEquals = { "aws:SourceAccount" = local.account_id }
        }
      },
      {
        # Allow CloudWatch Logs to use this key for log encryption
        Sid    = "AllowCloudWatchLogs"
        Effect = "Allow"
        Principal = {
          Service = "logs.${var.region}.amazonaws.com"
        }
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:DescribeKey",
        ]
        Resource = "*"
        Condition = {
          ArnLike = {
            "kms:EncryptionContext:aws:logs:arn" = "arn:aws:logs:${var.region}:${local.account_id}:*"
          }
        }
      },
    ]
  })
}

# The data key additionally admits the Auto Scaling service-linked role, which
# needs a grant to launch instances with CMK-encrypted EBS volumes. A condition on
# the principal ARN is used instead of naming the role so the key can be created
# before the service-linked role exists.
locals {
  data_key_policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(jsondecode(local.key_policy).Statement, [
      {
        Sid       = "AllowAutoScalingServiceLinkedRole"
        Effect    = "Allow"
        Principal = { AWS = "*" }
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:DescribeKey",
        ]
        Resource = "*"
        Condition = {
          StringEquals = { "kms:CallerAccount" = local.account_id }
          ArnLike = {
            "aws:PrincipalArn" = "arn:aws:iam::${local.account_id}:role/aws-service-role/autoscaling.amazonaws.com/AWSServiceRoleForAutoScaling*"
          }
        }
      },
      {
        Sid       = "AllowAutoScalingServiceLinkedRoleGrants"
        Effect    = "Allow"
        Principal = { AWS = "*" }
        Action    = "kms:CreateGrant"
        Resource  = "*"
        Condition = {
          StringEquals = { "kms:CallerAccount" = local.account_id }
          ArnLike = {
            "aws:PrincipalArn" = "arn:aws:iam::${local.account_id}:role/aws-service-role/autoscaling.amazonaws.com/AWSServiceRoleForAutoScaling*"
          }
          Bool = { "kms:GrantIsForAWSResource" = "true" }
        }
      },
    ])
  })
}

# ---------------------------------------------------------------------------
# KMS CMK — data  (EBS, RDS encryption)
# ---------------------------------------------------------------------------

resource "aws_kms_key" "data" {
  description             = "${local.name_prefix} data-at-rest encryption key (EBS / RDS)"
  deletion_window_in_days = var.deletion_window_in_days
  enable_key_rotation     = var.enable_key_rotation
  policy                  = local.data_key_policy

  tags = merge(local.base_tags, {
    Name    = "${local.name_prefix}-kms-data"
    Purpose = "data"
  })
}

resource "aws_kms_alias" "data" {
  name          = "alias/${var.org}/${var.env}/${var.region_short}/data"
  target_key_id = aws_kms_key.data.key_id
}

# ---------------------------------------------------------------------------
# KMS CMK — logs  (CloudWatch Logs, S3 flow logs)
# ---------------------------------------------------------------------------

resource "aws_kms_key" "logs" {
  description             = "${local.name_prefix} logs encryption key (CloudWatch / S3)"
  deletion_window_in_days = var.deletion_window_in_days
  enable_key_rotation     = var.enable_key_rotation
  policy                  = local.key_policy

  tags = merge(local.base_tags, {
    Name    = "${local.name_prefix}-kms-logs"
    Purpose = "logs"
  })
}

resource "aws_kms_alias" "logs" {
  name          = "alias/${var.org}/${var.env}/${var.region_short}/logs"
  target_key_id = aws_kms_key.logs.key_id
}

# ---------------------------------------------------------------------------
# KMS CMK — secrets  (SSM SecureString parameters)
# ---------------------------------------------------------------------------

resource "aws_kms_key" "secrets" {
  description             = "${local.name_prefix} secrets encryption key (SSM SecureString parameters)"
  deletion_window_in_days = var.deletion_window_in_days
  enable_key_rotation     = var.enable_key_rotation
  policy                  = local.key_policy

  tags = merge(local.base_tags, {
    Name    = "${local.name_prefix}-kms-secrets"
    Purpose = "secrets"
  })
}

resource "aws_kms_alias" "secrets" {
  name          = "alias/${var.org}/${var.env}/${var.region_short}/secrets"
  target_key_id = aws_kms_key.secrets.key_id
}

# ---------------------------------------------------------------------------
# KMS CMK — state  (Terraform S3 state bucket)
# ---------------------------------------------------------------------------

resource "aws_kms_key" "state" {
  description             = "${local.name_prefix} state encryption key (Terraform S3 backend)"
  deletion_window_in_days = var.deletion_window_in_days
  enable_key_rotation     = var.enable_key_rotation
  policy                  = local.key_policy

  tags = merge(local.base_tags, {
    Name    = "${local.name_prefix}-kms-state"
    Purpose = "state"
  })
}

resource "aws_kms_alias" "state" {
  name          = "alias/${var.org}/${var.env}/${var.region_short}/state"
  target_key_id = aws_kms_key.state.key_id
}

# ---------------------------------------------------------------------------
# SSM Parameters — publish key ARNs for downstream layers
# ---------------------------------------------------------------------------

resource "aws_ssm_parameter" "data_key_arn" {
  name        = "${local.ssm_prefix}/data"
  type        = "String"
  value       = aws_kms_key.data.arn
  description = "KMS key ARN for data-at-rest encryption in ${local.name_prefix}"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "logs_key_arn" {
  name        = "${local.ssm_prefix}/logs"
  type        = "String"
  value       = aws_kms_key.logs.arn
  description = "KMS key ARN for log encryption in ${local.name_prefix}"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "secrets_key_arn" {
  name        = "${local.ssm_prefix}/secrets"
  type        = "String"
  value       = aws_kms_key.secrets.arn
  description = "KMS key ARN for SecureString parameters in ${local.name_prefix}"
  tags        = local.base_tags
}

resource "aws_ssm_parameter" "state_key_arn" {
  name        = "${local.ssm_prefix}/state"
  type        = "String"
  value       = aws_kms_key.state.arn
  description = "KMS key ARN for Terraform state bucket in ${local.name_prefix}"
  tags        = local.base_tags
}

# ---------------------------------------------------------------------------
# Account-level EBS default encryption (PRD s15: "EBS encryption by default on")
# ---------------------------------------------------------------------------

resource "aws_ebs_encryption_by_default" "this" {
  count = var.manage_ebs_account_defaults ? 1 : 0

  enabled = true
}

resource "aws_ebs_default_kms_key" "this" {
  count = var.manage_ebs_account_defaults ? 1 : 0

  key_arn    = aws_kms_key.data.arn
  depends_on = [aws_ebs_encryption_by_default.this]
}
