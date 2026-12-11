terraform {
  required_version = ">= 1.10.0"

  backend "s3" {}

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "config_dir" {
  type    = string
  default = null
}

variable "sso_instance_arn" {
  type    = string
  default = "arn:aws:sso:::instance/ssoins-0000000000000000"
}

locals {
  config_dir = coalesce(var.config_dir, "${path.module}/../../config")
  global     = yamldecode(file("${local.config_dir}/global.yaml"))
  org        = yamldecode(file("${local.config_dir}/org.yaml"))

  envs     = { for f in fileset("${local.config_dir}/envs", "*.yaml") : trimsuffix(f, ".yaml") => yamldecode(file("${local.config_dir}/envs/${f}")) }
  accounts = { for f in fileset("${local.config_dir}/accounts", "*.yaml") : trimsuffix(f, ".yaml") => yamldecode(file("${local.config_dir}/accounts/${f}")) }

  top_ous    = [for ou in local.org.organizational_units : ou if !contains(keys(local.org.ou_parent), ou)]
  nested_ous = local.org.ou_parent
  ou_ids     = merge({ root = data.aws_organizations_organization.this.roots[0].id }, { for k, v in aws_organizations_organizational_unit.top : k => v.id }, { for k, v in aws_organizations_organizational_unit.nested : k => v.id })

  attachments = { for p in flatten([for policy, targets in local.org.scp_attachments : [for t in targets : { policy = policy, target = t }]]) : "${p.policy}:${p.target}" => p }
  assignments = { for p in flatten([for name, a in local.accounts : [for group, ps in local.envs[a.environment].access : { account = name, group = group, ps = ps }]]) : "${p.account}:${p.group}" => p }
}

data "aws_organizations_organization" "this" {}

resource "aws_organizations_organizational_unit" "top" {
  for_each  = toset(local.top_ous)
  name      = each.key
  parent_id = data.aws_organizations_organization.this.roots[0].id
}

resource "aws_organizations_organizational_unit" "nested" {
  for_each  = local.nested_ous
  name      = each.key
  parent_id = aws_organizations_organizational_unit.top[each.value].id
}

resource "aws_organizations_policy" "scp" {
  for_each = toset(keys(local.org.scp_attachments))
  name     = each.key
  type     = "SERVICE_CONTROL_POLICY"

  content = jsonencode(jsondecode(templatefile("${path.module}/../../policies/scp/${each.key}.json.tftpl", {
    allowed_regions     = local.org.allowed_regions
    execution_role_name = local.global.execution_role
    exempt_principals   = ["arn:aws:iam::*:role/${local.global.execution_role}"]
  })))
}

resource "aws_organizations_policy_attachment" "scp" {
  for_each  = local.attachments
  policy_id = aws_organizations_policy.scp[each.value.policy].id
  target_id = local.ou_ids[each.value.target]
}

# To adopt an existing account, set `import: true` in its account file and uncomment this block.
# import {
#   for_each = { for name, a in local.accounts : name => a if try(a.import, false) }
#   to       = aws_organizations_account.this[each.key]
#   id       = each.value.account_id
# }

resource "aws_organizations_account" "this" {
  for_each  = local.accounts
  name      = each.value.name
  email     = each.value.email
  parent_id = local.ou_ids[title(each.value.environment)]

  lifecycle {
    prevent_destroy = true
    ignore_changes  = [role_name]
  }
}

resource "aws_ssoadmin_permission_set" "this" {
  for_each     = local.org.permission_sets
  name         = each.key
  instance_arn = var.sso_instance_arn
}

resource "aws_ssoadmin_managed_policy_attachment" "this" {
  for_each           = local.org.permission_sets
  instance_arn       = var.sso_instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.this[each.key].arn
  managed_policy_arn = each.value
}

resource "aws_ssoadmin_account_assignment" "this" {
  for_each           = local.assignments
  instance_arn       = var.sso_instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.this[each.value.ps].arn
  principal_type     = "GROUP"
  principal_id       = local.org.groups[each.value.group]
  target_type        = "AWS_ACCOUNT"
  target_id          = aws_organizations_account.this[each.value.account].id
}

output "summary" {
  value = {
    scp_targets = { for p, t in local.org.scp_attachments : p => t }
    access      = { for k, a in local.assignments : k => a.ps }
    account_ou  = { for n, a in local.accounts : n => title(a.environment) }
  }
}
