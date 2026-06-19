terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

locals {
  common_tags = {
    owner       = "training"
    environment = "lab"
  }
}

# VPC
resource "aws_vpc" "lab" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags = merge(
    local.common_tags,
    { Name = "vpc-ailab-${var.participant_name}" }
  )
}

# Internet Gateway
resource "aws_internet_gateway" "lab" {
  vpc_id = aws_vpc.lab.id
  tags = merge(
    local.common_tags,
    { Name = "igw-ailab-${var.participant_name}" }
  )
}

# Public Subnet (for NAT Gateway)
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.lab.id
  cidr_block              = "10.0.0.0/24"
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true
  tags = merge(
    local.common_tags,
    { Name = "subnet-public-${var.participant_name}" }
  )
}

# Private Subnets
resource "aws_subnet" "app" {
  vpc_id            = aws_vpc.lab.id
  cidr_block        = "10.0.1.0/24"
  availability_zone = data.aws_availability_zones.available.names[0]
  tags = merge(
    local.common_tags,
    { Name = "subnet-app-${var.participant_name}" }
  )
}

resource "aws_subnet" "db" {
  vpc_id            = aws_vpc.lab.id
  cidr_block        = "10.0.2.0/24"
  availability_zone = data.aws_availability_zones.available.names[0]
  tags = merge(
    local.common_tags,
    { Name = "subnet-db-${var.participant_name}" }
  )
}

# Data source for availability zones
data "aws_availability_zones" "available" {
  state = "available"
}

# Elastic IP for NAT Gateway
resource "aws_eip" "nat" {
  domain = "vpc"
  tags = merge(
    local.common_tags,
    { Name = "eip-nat-${var.participant_name}" }
  )
  depends_on = [aws_internet_gateway.lab]
}

# NAT Gateway
resource "aws_nat_gateway" "lab" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public.id
  tags = merge(
    local.common_tags,
    { Name = "nat-${var.participant_name}" }
  )
  depends_on = [aws_internet_gateway.lab]
}

# Public Route Table
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.lab.id
  tags = merge(
    local.common_tags,
    { Name = "rt-public-${var.participant_name}" }
  )
}

resource "aws_route" "public_internet_gateway" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.lab.id
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Private Route Table
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.lab.id
  tags = merge(
    local.common_tags,
    { Name = "rt-private-${var.participant_name}" }
  )
}

resource "aws_route" "private_nat_gateway" {
  route_table_id         = aws_route_table.private.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.lab.id
}

resource "aws_route_table_association" "app" {
  subnet_id      = aws_subnet.app.id
  route_table_id = aws_route_table.private.id
}

resource "aws_route_table_association" "db" {
  subnet_id      = aws_subnet.db.id
  route_table_id = aws_route_table.private.id
}

# Security Groups
# App Security Group
resource "aws_security_group" "app" {
  name_prefix = "sg-app-"
  description = "Security group for app servers"
  vpc_id      = aws_vpc.lab.id
  tags = merge(
    local.common_tags,
    { Name = "sg-app-${var.participant_name}" }
  )
}

resource "aws_vpc_security_group_ingress_rule" "app_ssh" {
  security_group_id = aws_security_group.app.id
  description       = "SSH from anywhere (EC2 Instance Connect compatible)"
  from_port         = 22
  to_port           = 22
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
  tags = {
    Name = "allow-ssh"
  }
}

resource "aws_vpc_security_group_ingress_rule" "app_rdp" {
  security_group_id = aws_security_group.app.id
  description       = "RDP from anywhere"
  from_port         = 3389
  to_port           = 3389
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
  tags = {
    Name = "allow-rdp"
  }
}

resource "aws_vpc_security_group_egress_rule" "app_outbound" {
  security_group_id = aws_security_group.app.id
  description       = "Allow all outbound traffic"
  from_port         = 0
  to_port           = 65535
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
  tags = {
    Name = "allow-all-outbound"
  }
}

# DB Security Group
resource "aws_security_group" "db" {
  name_prefix = "sg-db-"
  description = "Security group for database servers"
  vpc_id      = aws_vpc.lab.id
  tags = merge(
    local.common_tags,
    { Name = "sg-db-${var.participant_name}" }
  )
}

resource "aws_vpc_security_group_ingress_rule" "db_postgres" {
  security_group_id = aws_security_group.db.id
  description       = "PostgreSQL from app subnet"
  from_port         = 5432
  to_port           = 5432
  ip_protocol       = "tcp"
  cidr_ipv4         = "10.0.1.0/24"
  tags = {
    Name = "allow-postgres"
  }
}

resource "aws_vpc_security_group_egress_rule" "db_outbound" {
  security_group_id = aws_security_group.db.id
  description       = "Allow all outbound traffic"
  from_port         = 0
  to_port           = 65535
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
  tags = {
    Name = "allow-all-outbound"
  }
}

# IAM Role for EC2 Instance Connect and CloudWatch Logs
resource "aws_iam_role" "ec2_role" {
  name_prefix = "ec2-ailab-role-"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
      }
    ]
  })
  
  tags = local.common_tags
}

# Attach policies for EC2 Instance Connect and CloudWatch Logs
resource "aws_iam_role_policy_attachment" "ec2_instance_connect" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/EC2InstanceConnect"
}

resource "aws_iam_role_policy_attachment" "cloudwatch_agent" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

# Policy for S3 access
resource "aws_iam_role_policy" "s3_access" {
  name_prefix = "s3-access-"
  role        = aws_iam_role.ec2_role.id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject"
        ]
        Resource = "${aws_s3_bucket.lab.arn}/*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name_prefix = "ec2-ailab-profile-"
  role        = aws_iam_role.ec2_role.name
}

# CloudWatch Log Group
resource "aws_cloudwatch_log_group" "lab" {
  name_prefix       = "/aws/ec2/ailab/"
  retention_in_days = 7
  tags              = local.common_tags
}

# S3 Bucket for diagnostics
resource "aws_s3_bucket" "lab" {
  bucket_prefix = "ailab-${var.participant_name}-"
  tags = merge(
    local.common_tags,
    { Name = "bucket-ailab-${var.participant_name}" }
  )
}

resource "aws_s3_bucket_versioning" "lab" {
  bucket = aws_s3_bucket.lab.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "lab" {
  bucket = aws_s3_bucket.lab.id
  
  rule {
    id     = "delete-old-versions"
    status = "Enabled"
    
    noncurrent_version_expiration {
      noncurrent_days = 7
    }
  }
}

# Latest Ubuntu 22.04 LTS AMI
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical
  
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }
  
  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# Latest Windows Server 2022 AMI
data "aws_ami" "windows" {
  most_recent = true
  owners      = ["801119661308"] # Amazon
  
  filter {
    name   = "name"
    values = ["Windows_Server-2022-English-Core-Base-*"]
  }
}

# EC2 Instances
# App Server (Linux)
resource "aws_instance" "app" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t3.medium" # AWS equivalent to Azure Standard_B2ms
  subnet_id              = aws_subnet.app.id
  iam_instance_profile   = aws_iam_instance_profile.ec2_profile.name
  vpc_security_group_ids = [aws_security_group.app.id]
  
  monitoring                  = true
  associate_public_ip_address = false
  
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 30
    delete_on_termination = true
    encrypted             = false
    tags = {
      Name = "vol-app-root"
    }
  }
  
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  
  tags = merge(
    local.common_tags,
    { Name = "ec2-app-${var.participant_name}" }
  )
}

# DB Server (Linux with PostgreSQL)
resource "aws_instance" "db" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t3.medium"
  subnet_id              = aws_subnet.db.id
  iam_instance_profile   = aws_iam_instance_profile.ec2_profile.name
  vpc_security_group_ids = [aws_security_group.db.id]
  
  user_data = base64encode(file("${path.module}/cloud-init-db.yaml"))
  
  monitoring                  = true
  associate_public_ip_address = false
  
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 30
    delete_on_termination = true
    encrypted             = false
    tags = {
      Name = "vol-db-root"
    }
  }
  
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  
  tags = merge(
    local.common_tags,
    { Name = "ec2-db-${var.participant_name}" }
  )
}

# Windows Server
resource "aws_instance" "win" {
  ami                    = data.aws_ami.windows.id
  instance_type          = "t3.small" # AWS equivalent to Azure Standard_B2s
  subnet_id              = aws_subnet.app.id
  iam_instance_profile   = aws_iam_instance_profile.ec2_profile.name
  vpc_security_group_ids = [aws_security_group.app.id]
  
  monitoring                  = true
  associate_public_ip_address = false
  
  # Windows requires initial admin password
  get_password_data = true
  
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 128
    delete_on_termination = true
    encrypted             = false
    tags = {
      Name = "vol-win-root"
    }
  }
  
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  
  tags = merge(
    local.common_tags,
    { Name = "ec2-win-${var.participant_name}" }
  )
}

# CloudWatch Log Agent Configuration (for future use if needed)
# This would be deployed via user_data or Systems Manager to forward logs to CloudWatch
