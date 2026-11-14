# Each region owns its ECR repositories (no replication). ECS and k3s in this
# region pull only from this registry.

resource "aws_ecr_repository" "this" {
  for_each             = var.ecr.enabled ? toset(var.ecr.repositories) : toset([])
  name                 = "${var.ecr.repository_prefix}${each.value}"
  image_tag_mutability = var.ecr.image_tag_mutability
  force_delete         = false

  image_scanning_configuration {
    scan_on_push = var.ecr.scan_on_push
  }

  encryption_configuration {
    encryption_type = "AES256"
  }

  tags = local.tags
}

resource "aws_ecr_lifecycle_policy" "this" {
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
