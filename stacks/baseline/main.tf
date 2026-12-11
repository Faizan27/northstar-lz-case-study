terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {}
}

locals {
  config_dir = coalesce(var.config_dir, "${path.module}/../../config")
  global     = yamldecode(file("${local.config_dir}/global.yaml"))
  acct       = yamldecode(file("${local.config_dir}/accounts/${var.account}.yaml"))
  env        = yamldecode(file("${local.config_dir}/envs/${local.acct.environment}.yaml"))

  baseline = merge(local.global.baseline, local.env.baseline, try(local.acct.baseline, {}))
  network  = merge(local.env.network, { vpc_cidr = local.acct.vpc_cidr })
  tags     = merge(local.global.tags, try(local.acct.tags, {}), { environment = local.env.name, owner = local.acct.owner, cost_center = local.acct.cost_center })

  violations = [for k in local.global.locked : k if local.baseline[k] != local.global.baseline[k]]
}

provider "aws" {
  region              = local.global.org.home_region
  allowed_account_ids = [local.acct.account_id]

  assume_role {
    role_arn     = "arn:aws:iam::${local.acct.account_id}:role/${coalesce(var.role_name, local.global.execution_role)}"
    session_name = "lz-${var.account}"
  }

  default_tags {
    tags = local.tags
  }
}

resource "terraform_data" "guardrails" {
  lifecycle {
    precondition {
      condition     = length(local.violations) == 0
      error_message = "${var.account} overrides locked guardrails: ${join(", ", local.violations)}"
    }
  }
}

module "baseline" {
  source = "../../modules/baseline"

  name                = local.acct.name
  account_id          = local.acct.account_id
  environment         = local.env.name
  cicd_account_id     = local.global.org.cicd_account_id
  security_account_id = local.global.org.security_account_id
  baseline            = local.baseline
  network             = local.network
  deployer            = local.env.deployer
  shared = {
    flow_log_bucket_arn = local.global.org.flow_log_bucket_arn
    transit_gateway_id  = local.global.org.transit_gateway_id
  }

  depends_on = [terraform_data.guardrails]
}

output "summary" {
  value = {
    account  = local.acct.name
    env      = local.env.name
    ring     = try(local.acct.ring, local.env.ring)
    baseline = local.baseline
    subnets  = module.baseline.private_subnet_cidrs
  }
}
