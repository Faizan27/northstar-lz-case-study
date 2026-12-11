mock_provider "aws" {}

run "locked_key_override_fails_the_plan" {
  command = plan

  variables {
    account    = "nsa-bad-override"
    config_dir = "tests/fixtures"
  }

  expect_failures = [terraform_data.guardrails]
}
