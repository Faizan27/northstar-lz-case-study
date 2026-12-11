mock_provider "aws" {
  mock_data "aws_organizations_organization" {
    defaults = {
      roots = [{ id = "r-abcd" }]
    }
  }
}

run "accounts_land_in_their_environment_ou" {
  command = plan

  assert {
    condition     = output.summary.account_ou["nsa-booking-prod"] == "Prod" && output.summary.account_ou["nsa-booking-dev"] == "Dev"
    error_message = "accounts must sit in the OU of their environment"
  }
}

run "prod_carries_stricter_guardrails" {
  command = plan

  assert {
    condition     = contains(output.summary.scp_targets["prod-data-protection"], "Prod") && !contains(output.summary.scp_targets["deny-iam-users"], "Dev")
    error_message = "prod must carry data protection and dev must not carry deny-iam-users"
  }
}

run "developers_are_read_only_in_prod" {
  command = plan

  assert {
    condition     = output.summary.access["nsa-booking-dev:Developers"] == "Developer" && output.summary.access["nsa-booking-prod:Developers"] == "ReadOnly"
    error_message = "developers build in dev and are read-only in prod"
  }
}

run "every_account_gets_an_ou_and_access" {
  command = plan

  assert {
    condition = alltrue([
      for name, ou in output.summary.account_ou :
      contains(["Dev", "Test", "Prod"], ou) && contains(keys(output.summary.access), "${name}:Developers")
    ])
    error_message = "every account file must land in an environment OU and receive its environment's access"
  }
}
