mock_provider "aws" {}

override_resource {
  target = terraform_data.guardrails
}

run "prod_differs_from_dev" {
  command = plan

  variables {
    account = "nsa-booking-prod"
  }

  assert {
    condition     = output.summary.baseline.password_max_age_days == 60 && length(output.summary.subnets) == 3
    error_message = "prod uses 60 day passwords and 3 AZs"
  }
}

run "dev_profile" {
  command = plan

  variables {
    account = "nsa-booking-dev"
  }

  assert {
    condition     = output.summary.baseline.password_max_age_days == 90 && length(output.summary.subnets) == 2
    error_message = "dev uses the global password age and 2 AZs"
  }
}
