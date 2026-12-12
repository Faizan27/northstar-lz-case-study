terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "github_repo" {
  type    = string
  default = "northstar-airlines/landing-zone"
}

variable "state_bucket" {
  type    = string
  default = "nsa-tfstate"
}

variable "environments" {
  type    = list(string)
  default = ["dev", "test", "prod"]
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "plan_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repo}:pull_request", "repo:${var.github_repo}:ref:refs/heads/main"]
    }
  }
}

data "aws_iam_policy_document" "apply_trust" {
  for_each = toset(var.environments)

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repo}:environment:${each.key}"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:ref"
      values   = ["refs/heads/main"]
    }
  }
}

resource "aws_iam_role" "plan" {
  name                 = "LandingZonePlan"
  max_session_duration = 3600
  assume_role_policy   = data.aws_iam_policy_document.plan_trust.json
}

resource "aws_iam_role" "apply" {
  for_each             = toset(var.environments)
  name                 = "LandingZoneApply-${each.key}"
  max_session_duration = 3600
  assume_role_policy   = data.aws_iam_policy_document.apply_trust[each.key].json
}

data "aws_iam_policy_document" "apply" {
  for_each = toset(var.environments)

  statement {
    actions   = ["sts:AssumeRole"]
    resources = ["arn:aws:iam::*:role/PlatformTerraformExecution"]
  }
  statement {
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/baseline/${each.key}/*"]
  }
  statement {
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn]
    condition {
      test     = "StringLikeIfExists"
      variable = "s3:prefix"
      values   = ["baseline/${each.key}/*"]
    }
  }
}

data "aws_iam_policy_document" "plan" {
  statement {
    actions   = ["sts:AssumeRole"]
    resources = ["arn:aws:iam::*:role/PlatformTerraformPlan"]
  }
  statement {
    actions   = ["s3:GetObject", "s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn, "${aws_s3_bucket.state.arn}/*"]
  }
}

resource "aws_s3_bucket" "state" {
  bucket = var.state_bucket
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_iam_role_policy" "apply" {
  for_each = aws_iam_role.apply
  name     = "assume-and-state"
  role     = each.value.name
  policy   = data.aws_iam_policy_document.apply[each.key].json
}

resource "aws_iam_role_policy" "plan" {
  name   = "plan-assume-and-read-state"
  role   = aws_iam_role.plan.name
  policy = data.aws_iam_policy_document.plan.json
}
