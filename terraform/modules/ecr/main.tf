# Amazon ECR repository (optional: images currently live on Docker Hub)
resource "aws_ecr_repository" "app_repo" {
  name                 = var.repository_name
  image_tag_mutability = var.image_tag_mutability

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS" # AWS-managed aws/ecr key; set kms_key for a CMK
    kms_key         = var.kms_key_arn
  }

  tags = {
    Name        = var.repository_name
    Project     = var.project_name
    Environment = var.environment
  }
}

# Lifecycle: expire untagged images after 14 days, keep the newest N images of ANY tag.
# (The old policy matched only v/sha-/prod- prefixes, so CI's plain-SHA tags never expired.)
resource "aws_ecr_lifecycle_policy" "cleanup_policy" {
  repository = aws_ecr_repository.app_repo.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Remove untagged images older than 14 days"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 14
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep the newest ${var.keep_image_count} images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = var.keep_image_count
        }
        action = { type = "expire" }
      }
    ]
  })
}
