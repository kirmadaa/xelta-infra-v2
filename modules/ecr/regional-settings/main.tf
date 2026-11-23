# Per-region ECR registry settings: creation templates (so replicated repositories
# inherit immutability, encryption and lifecycle), pull-through cache rules and
# continuous scanning. Instantiated once per region with that region's provider.

resource "aws_ecr_repository_creation_template" "immutable" {
  for_each = toset(["apps", "platform"])

  prefix               = each.value
  description          = "Immutable, KMS-encrypted repositories under ${each.value}/"
  applied_for          = ["REPLICATION"]
  image_tag_mutability = "IMMUTABLE"
  lifecycle_policy     = var.lifecycle_policy_json

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = var.kms_key_arn
  }

  resource_tags = var.tags
}

# Cached third-party images keep moving tags, so mirrored repositories are mutable.
resource "aws_ecr_repository_creation_template" "mirror" {
  count = length(var.pull_through_cache_rules) > 0 ? 1 : 0

  prefix               = "mirror"
  description          = "Pull-through cache repositories"
  applied_for          = ["PULL_THROUGH_CACHE"]
  image_tag_mutability = "MUTABLE"
  lifecycle_policy     = var.lifecycle_policy_json

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = var.kms_key_arn
  }

  resource_tags = var.tags
}

resource "aws_ecr_pull_through_cache_rule" "this" {
  for_each = var.pull_through_cache_rules

  ecr_repository_prefix = "mirror/${each.key}"
  upstream_registry_url = each.value.upstream_registry_url
}

resource "aws_ecr_registry_scanning_configuration" "this" {
  scan_type = "ENHANCED"

  dynamic "rule" {
    for_each = var.scan_filters
    content {
      scan_frequency = "CONTINUOUS_SCAN"
      repository_filter {
        filter      = "${rule.value}*"
        filter_type = "WILDCARD"
      }
    }
  }
}
