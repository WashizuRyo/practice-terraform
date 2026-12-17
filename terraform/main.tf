terraform {
  required_version = ">= 1.11"

  backend "local" {}

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region              = "ap-northeast-1"
  allowed_account_ids = [var.aws_account_id]

  default_tags {
    tags = {
      Project = "practice-terraform"
    }
  }
}

variable "aws_account_id" {
  type        = string
  description = "AWS account ID confirmed with aws sts get-caller-identity."
}

variable "ssh_ipv4_cidr" {
  type        = string
  description = "The Mac's public IPv4 address as a /32 CIDR."

  validation {
    condition     = can(cidrnetmask(var.ssh_ipv4_cidr)) && endswith(var.ssh_ipv4_cidr, "/32")
    error_message = "Set ssh_ipv4_cidr to one IPv4 address with a /32 prefix."
  }
}

variable "ssh_public_key" {
  type        = string
  description = "Contents of the Mac's SSH public key."
}

# Re-enable the commented RDS blocks after the EC2 smoke test.
# variable "rds_admin_password" {
#   type        = string
#   description = "RDS PostgreSQL administrator password."
#   sensitive   = true
#   ephemeral   = true
# }

data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/noble/stable/current/arm64/hvm/ebs-gp3/ami-id"
}

resource "aws_vpc" "main" {
  cidr_block           = "10.42.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
}

resource "aws_subnet" "public" {
  vpc_id            = aws_vpc.main.id
  availability_zone = "ap-northeast-1a"
  cidr_block        = "10.42.1.0/24"
}

# resource "aws_subnet" "database" {
#   for_each = {
#     ap-northeast-1a = "10.42.11.0/24"
#     ap-northeast-1c = "10.42.12.0/24"
#   }
#
#   vpc_id            = aws_vpc.main.id
#   availability_zone = each.key
#   cidr_block        = each.value
# }

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_security_group" "rails" {
  name   = "practice-terraform-rails"
  vpc_id = aws_vpc.main.id
}

resource "aws_vpc_security_group_ingress_rule" "ssh" {
  security_group_id = aws_security_group.rails.id
  cidr_ipv4         = var.ssh_ipv4_cidr
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
}

resource "aws_vpc_security_group_egress_rule" "rails" {
  security_group_id = aws_security_group.rails.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# resource "aws_security_group" "database" {
#   name   = "practice-terraform-database"
#   vpc_id = aws_vpc.main.id
# }

# resource "aws_vpc_security_group_ingress_rule" "postgresql" {
#   security_group_id            = aws_security_group.database.id
#   referenced_security_group_id = aws_security_group.rails.id
#   ip_protocol                  = "tcp"
#   from_port                    = 5432
#   to_port                      = 5432
# }

resource "aws_key_pair" "rails" {
  key_name   = "practice-terraform-rails"
  public_key = var.ssh_public_key
}

resource "aws_instance" "rails" {
  ami                         = data.aws_ssm_parameter.ubuntu.value
  instance_type               = "t4g.small"
  subnet_id                   = aws_subnet.public.id
  associate_public_ip_address = true
  vpc_security_group_ids      = [aws_security_group.rails.id]
  key_name                    = aws_key_pair.rails.key_name
  iam_instance_profile        = aws_iam_instance_profile.rails.name
  user_data_base64 = base64gzip(templatefile("${path.module}/../deploy/rails-x/user-data.sh.tftpl", {
    install_docker = filebase64("${path.module}/../deploy/rails-x/install-docker.sh")
    deploy         = filebase64("${path.module}/../deploy/rails-x/deploy.sh")
    compose        = filebase64("${path.module}/../deploy/rails-x/compose.yml")
    image          = var.rails_image_digest == null ? "" : "${aws_ecr_repository.rails.repository_url}@${data.aws_ecr_image.rails[0].image_digest}"
  }))

  depends_on = [
    aws_iam_role_policy.rails_ecr_pull,
    aws_route_table_association.public,
    aws_vpc_security_group_egress_rule.rails,
  ]

  lifecycle {
    precondition {
      condition     = var.rails_image_digest != null
      error_message = "Push the Rails image to ECR, then set rails_image_digest before creating EC2."
    }
  }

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

output "ec2_public_ip" {
  value = aws_instance.rails.public_ip
}

# output "rds_hostname" {
#   value = aws_db_instance.postgresql.address
# }
