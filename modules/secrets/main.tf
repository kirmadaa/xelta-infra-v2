# -----------------------------------------------------------------------------
# modules/secrets/main.tf  (PRD s15 "Secrets", s19 "Secrets")
# -----------------------------------------------------------------------------

locals {
  name_prefix = "${var.org}/${var.env}/${var.region_short}"

  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Region      = var.region
      Component   = "secrets"
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

resource "aws_secretsmanager_secret" "this" {
  for_each = var.secrets

  name                    = "${local.name_prefix}/${each.key}"
  description             = each.value.description
  kms_key_id              = var.kms_key_arn
  recovery_window_in_days = each.value.recovery_window

  dynamic "replica" {
    for_each = toset(each.value.replica_regions)
    content {
      region = replica.value
    }
  }

  tags = merge(local.base_tags, { Name = "${local.name_prefix}/${each.key}" })
}

resource "aws_ssm_parameter" "arns" {
  for_each = aws_secretsmanager_secret.this

  name        = "/platform/tf/${var.env}/${var.region}/secrets/${each.key}"
  type        = "String"
  value       = each.value.arn
  description = "ARN of secret ${each.key}"
  tags        = local.base_tags
}
