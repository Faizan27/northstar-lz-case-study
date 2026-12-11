terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

locals {
  azs     = [for i in range(var.network.az_count) : "us-east-1${["a", "b", "c"][i]}"]
  subnets = { for i, az in local.azs : az => cidrsubnet(var.network.vpc_cidr, 4, i) }
}

resource "aws_iam_account_alias" "this" {
  account_alias = var.name
}

resource "aws_iam_account_password_policy" "this" {
  minimum_password_length        = var.baseline.password_min_length
  max_password_age               = var.baseline.password_max_age_days
  password_reuse_prevention      = 24
  require_lowercase_characters   = true
  require_uppercase_characters   = true
  require_numbers                = true
  require_symbols                = true
  allow_users_to_change_password = true
}

resource "aws_ebs_encryption_by_default" "this" {
  enabled = var.baseline.ebs_default_encryption
}

resource "aws_s3_account_public_access_block" "this" {
  block_public_acls       = var.baseline.s3_block_public_access
  block_public_policy     = var.baseline.s3_block_public_access
  ignore_public_acls      = var.baseline.s3_block_public_access
  restrict_public_buckets = var.baseline.s3_block_public_access
}

resource "aws_vpc" "this" {
  cidr_block           = var.network.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.name}-vpc" }
}

resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id
}

resource "aws_subnet" "private" {
  for_each          = local.subnets
  vpc_id            = aws_vpc.this.id
  availability_zone = each.key
  cidr_block        = each.value
  tags              = { Name = "${var.name}-private-${each.key}" }
}

resource "aws_flow_log" "this" {
  count                = var.baseline.vpc_flow_logs ? 1 : 0
  vpc_id               = aws_vpc.this.id
  traffic_type         = "ALL"
  log_destination_type = "s3"
  log_destination      = var.shared.flow_log_bucket_arn
}

resource "aws_iam_policy" "boundary" {
  name = "PlatformPermissionsBoundary"
  path = "/platform/"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "*"
        Resource = "*"
      },
      {
        Effect   = "Deny"
        Action   = ["iam:*"]
        Resource = ["arn:aws:iam::${var.account_id}:role/platform/*", "arn:aws:iam::${var.account_id}:policy/platform/*"]
      },
      {
        Effect   = "Deny"
        Action   = ["iam:CreateUser", "iam:CreateAccessKey", "organizations:*"]
        Resource = "*"
      },
    ]
  })
}

resource "aws_iam_role" "security_audit" {
  name = "PlatformSecurityAudit"
  path = "/platform/"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::${var.security_account_id}:root" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "security_audit" {
  role       = aws_iam_role.security_audit.name
  policy_arn = "arn:aws:iam::aws:policy/SecurityAudit"
}

resource "aws_iam_role" "workload_deployer" {
  name                 = "WorkloadDeployer"
  path                 = "/workload/"
  permissions_boundary = var.deployer.use_boundary ? aws_iam_policy.boundary.arn : null

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::${var.cicd_account_id}:root" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "workload_deployer" {
  for_each   = toset(var.deployer.managed_policy_arns)
  role       = aws_iam_role.workload_deployer.name
  policy_arn = each.value
}
