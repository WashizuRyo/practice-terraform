variable "rails_image_digest" {
  type        = string
  description = "Digest of the Rails image already published to ECR."
  default     = null

  validation {
    condition     = var.rails_image_digest == null || can(regex("^sha256:[0-9a-f]{64}$", var.rails_image_digest))
    error_message = "Use an ECR image digest in the form sha256:<64 lowercase hexadecimal characters>."
  }
}

resource "aws_ecr_repository" "rails" {
  name                 = "practice-terraform-rails"
  image_tag_mutability = "IMMUTABLE"
}

data "aws_ecr_image" "rails" {
  count           = var.rails_image_digest == null ? 0 : 1
  repository_name = aws_ecr_repository.rails.name
  image_digest    = var.rails_image_digest
}

resource "aws_iam_role" "rails" {
  name = "practice-terraform-rails-ec2"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "rails_ecr_pull" {
  name = "pull-rails-from-ecr"
  role = aws_iam_role.rails.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:BatchGetImage",
          "ecr:GetDownloadUrlForLayer",
        ]
        Resource = aws_ecr_repository.rails.arn
      },
    ]
  })
}

resource "aws_iam_instance_profile" "rails" {
  name = "practice-terraform-rails-ec2"
  role = aws_iam_role.rails.name
}

output "ecr_repository_url" {
  value = aws_ecr_repository.rails.repository_url
}
