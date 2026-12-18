variable "ssh_public_key" {
  type        = string
  description = "Contents of the Mac's SSH public key."
}

data "aws_ecr_repository" "rails" {
  name = "practice-terraform-rails"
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
        Resource = data.aws_ecr_repository.rails.arn
      },
    ]
  })
}

resource "aws_iam_instance_profile" "rails" {
  name = "practice-terraform-rails-ec2"
  role = aws_iam_role.rails.name
}

resource "aws_key_pair" "rails" {
  key_name   = "practice-terraform-rails"
  public_key = var.ssh_public_key
}

resource "aws_instance" "rails" {
  # Ubuntu Server 24.04 LTS (Noble), Arm64.
  ami                         = "ami-05d02eb818f393198"
  instance_type               = "t4g.small"
  subnet_id                   = aws_subnet.public.id
  associate_public_ip_address = true
  vpc_security_group_ids      = [aws_security_group.rails.id]
  key_name                    = aws_key_pair.rails.key_name
  iam_instance_profile        = aws_iam_instance_profile.rails.name
  user_data_base64            = base64gzip(file("${path.module}/../deploy/rails-x/install-docker.sh"))

  depends_on = [
    aws_iam_role_policy.rails_ecr_pull,
    aws_route_table_association.public,
    aws_vpc_security_group_egress_rule.rails,
  ]

  credit_specification {
    cpu_credits = "standard"
  }

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 12
    encrypted   = true
  }
}

output "ec2_public_ip" {
  value = aws_instance.rails.public_ip
}

output "ecr_repository_url" {
  value = data.aws_ecr_repository.rails.repository_url
}

# Re-enable the commented RDS blocks after the EC2 smoke test.
# variable "rds_admin_password" {
#   type        = string
#   description = "RDS PostgreSQL administrator password."
#   sensitive   = true
#   ephemeral   = true
# }

# resource "aws_db_subnet_group" "main" {
#   name       = "practice-terraform"
#   subnet_ids = [for subnet in aws_subnet.database : subnet.id]
# }

# resource "aws_db_instance" "postgresql" {
#   identifier                 = "practice-terraform"
#   engine                     = "postgres"
#   engine_version             = "16"
#   instance_class             = "db.t4g.micro"
#   allocated_storage          = 20
#   storage_type               = "gp3"
#   storage_encrypted          = true
#   availability_zone          = aws_subnet.public.availability_zone
#   multi_az                   = false
#   publicly_accessible        = false
#   db_subnet_group_name       = aws_db_subnet_group.main.name
#   vpc_security_group_ids     = [aws_security_group.database.id]
#   username                   = "postgres"
#   password_wo                = var.rds_admin_password
#   password_wo_version        = 1
#   skip_final_snapshot        = true
#   auto_minor_version_upgrade = true
# }

# output "rds_hostname" {
#   value = aws_db_instance.postgresql.address
# }
