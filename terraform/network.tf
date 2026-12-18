variable "ssh_ipv4_cidr" {
  type        = string
  description = "The Mac's public IPv4 address as a /32 CIDR."

  validation {
    condition     = can(cidrnetmask(var.ssh_ipv4_cidr)) && endswith(var.ssh_ipv4_cidr, "/32")
    error_message = "Set ssh_ipv4_cidr to one IPv4 address with a /32 prefix."
  }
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
