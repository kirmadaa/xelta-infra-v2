# -----------------------------------------------------------------------------
# modules/ecr/main.tf  (PRD s14)
# Source registry in the default provider's region; replication to the two
# destination regions; per-region registry settings in all three.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}

locals {
  base_tags = merge(
    {
      Project     = var.org
      Environment = var.env
      Component   = "ecr"
      ManagedBy   = "terraform"
    },
    var.tags,
  )

  repositories = merge(
    { for n in var.repository_names : "apps/${n}" => "apps" },
    { for n in var.platform_repositories : "platform/${n}" => "platform" },
  )

  lifecycle_policy_json = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged images after ${var.untagged_expiry_days} days"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = var.untagged_expiry_days
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep the ${var.lifecycle_keep_count} most recent tagged images"
        selection = {
          tagStatus      = "tagged"
          tagPatternList = ["*"]
          countType      = "imageCountMoreThan"
          countNumber    = var.lifecycle_keep_count
        }
        action = { type = "expire" }
      },
    ]
  })
}

resource "aws_ecr_repository" "this" {
  for_each = local.repositories

  name                 = each.key
  image_tag_mutability = "IMMUTABLE"
  force_delete         = false

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = var.kms_key_arn
  }

  tags = merge(local.base_tags, { Name = each.key, RepositoryClass = each.value })
}

resource "aws_ecr_lifecycle_policy" "this" {
  for_each = aws_ecr_repository.this

  repository = each.value.name
  policy     = local.lifecycle_policy_json
}

# ---------------------------------------------------------------------------
# Cross-region replication from the source registry (apps/ and platform/ only)
# ---------------------------------------------------------------------------

resource "aws_ecr_replication_configuration" "this" {
  replication_configuration {
    rule {
      dynamic "destination" {
        for_each = toset(var.destination_regions)
        content {
          region      = destination.value
          registry_id = data.aws_caller_identity.current.account_id
        }
      }

      repository_filter {
        filter      = "apps/"
        filter_type = "PREFIX_MATCH"
      }

      repository_filter {
        filter      = "platform/"
        filter_type = "PREFIX_MATCH"
      }
    }
  }
}

# ---------------------------------------------------------------------------
# Registry settings in each region
# ---------------------------------------------------------------------------

module "settings_source" {
  source = "./regional-settings"

  kms_key_arn              = var.kms_key_arn
  lifecycle_policy_json    = local.lifecycle_policy_json
  pull_through_cache_rules = var.pull_through_cache_rules
  tags                     = local.base_tags
}

module "settings_aps1" {
  source    = "./regional-settings"
  providers = { aws = aws.aps1 }

  kms_key_arn              = var.destination_kms_key_arns["ap-south-1"]
  lifecycle_policy_json    = local.lifecycle_policy_json
  pull_through_cache_rules = var.pull_through_cache_rules
  tags                     = local.base_tags
}

module "settings_eun1" {
  source    = "./regional-settings"
  providers = { aws = aws.eun1 }

  kms_key_arn              = var.destination_kms_key_arns["eu-north-1"]
  lifecycle_policy_json    = local.lifecycle_policy_json
  pull_through_cache_rules = var.pull_through_cache_rules
  tags                     = local.base_tags
}
