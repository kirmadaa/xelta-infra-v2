# Each region owns its ECR repositories (no replication). ECS and k3s in this
# region pull only from this registry.

resource "aws_ecr_repository" "this" {
  #checkov:skip=CKV_AWS_136:AES256 (AWS-managed) encryption; a CMK per region is not justified for images
  for_each             = var.ecr.enabled ? toset(var.ecr.repositories) : toset([])
  name                 = "${var.ecr.repository_prefix}${each.value}"
  image_tag_mutability = "IMMUTABLE" # deploy by unique tags only
  force_delete         = true        # teardown: delete repos with their images

  image_scanning_configuration {
    scan_on_push = true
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
