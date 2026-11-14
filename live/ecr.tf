# ECR repositories live in the hub region (Mumbai) and replicate to every other
# enabled region, so ECS and k3s always pull from a same-region registry.

data "aws_caller_identity" "hub" {
  provider = aws.ap_south_1
}

locals {
  ecr_replica_regions = [for r in local.supported_regions : r if local.enabled[r] && r != local.hub_region]
}

resource "aws_ecr_repository" "this" {
  provider             = aws.ap_south_1
  for_each             = var.ecr.enabled ? toset(var.ecr.repositories) : toset([])
  name                 = each.value
  image_tag_mutability = var.ecr.image_tag_mutability
  force_delete         = false

  image_scanning_configuration {
    scan_on_push = var.ecr.scan_on_push
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "this" {
  provider   = aws.ap_south_1
  for_each   = aws_ecr_repository.this
  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "keep last ${var.ecr.keep_last_images} images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = var.ecr.keep_last_images
      }
      action = { type = "expire" }
    }]
  })
}

# Registry-level (one per account+region). Only manage it from one env per account.
resource "aws_ecr_replication_configuration" "this" {
  provider = aws.ap_south_1
  count    = var.ecr.enabled && var.ecr.replicate && length(local.ecr_replica_regions) > 0 ? 1 : 0

  replication_configuration {
    rule {
      dynamic "destination" {
        for_each = local.ecr_replica_regions
        content {
          region      = destination.value
          registry_id = data.aws_caller_identity.hub.account_id
        }
      }

      dynamic "repository_filter" {
        for_each = var.ecr.repositories
        content {
          filter      = repository_filter.value
          filter_type = "PREFIX_MATCH"
        }
      }
    }
  }
}
