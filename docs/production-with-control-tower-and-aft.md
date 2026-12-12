# Taking this to production with Control Tower and AFT

This repository is a hand-built proof of concept. This guide describes how the same design would run in production on AWS Control Tower and Account Factory for Terraform (AFT), what carries over, what is replaced, and what has to be decided first. Nothing here has been deployed. The snippets come from the AWS documentation and the AFT module README, and are marked where they are examples to adapt.

## Why the demo does not use Control Tower and AFT

- **They cannot be simulated.** Control Tower needs a real organisation, and AFT needs a Control Tower landing zone plus a dedicated AFT management account. The AWS guide says the AFT account takes up to 30 minutes to provision and the module another 30 to deploy. Moto, which the demo runs on, implements neither.
- **The brief asks for visible engineering.** The case study asks for architecture decisions and hands-on capability, and accepts a simulated environment. Building vending, bootstrap, rollout and drift by hand shows each step, which a managed service would hide.
- **Most of the design carries over.** The configuration model, the locked guardrails, one state per account, the ring policy and the baseline module are the same either way. Only account vending, bootstrap and the account lifecycle are replaced.

In production, account vending and enrolment should not be maintained by hand. Control Tower owns that lifecycle, together with the log archive and audit accounts and the mandatory controls, and AFT turns account requests into pull requests.

![From this repository to Control Tower and AFT](production-path.png)

## What maps to what

| In this repository | In production | Notes |
|---|---|---|
| `config/accounts/<name>.yaml` and `scripts/new-account.sh` | An account request file in the `aft-account-request` repository | AFT creates the account first, so the real account ID is known before anything is applied. The demo cannot reproduce that |
| `modules/baseline` | The `aft-global-customizations` repository, `terraform/` folder | Applied to every account after provisioning |
| `config/envs/<env>.yaml` and per-account overrides | `aft-account-customizations`, one folder per `account_customizations_name`, plus `custom_fields` | An environment becomes a customization folder, or a custom field the baseline reads |
| `bootstrap/account-role` (StackSet) | Control Tower's own execution role, plus the provisioning customizations repository if more is needed | Control Tower already creates an execution role in each enrolled account |
| `stacks/org` | A Terraform stack in the Control Tower management account | Imports the organisation and the two Control Tower OUs, then owns everything else |
| `scripts/rollout.sh`, `affected.sh` | `aft-invoke-customizations`, called from a pipeline | See "Changing the baseline" |
| `scripts/drift.sh` | A scheduled `plan_only` run | See "Drift" |
| `LandingZone*` pipeline roles | The AFT management account roles | AFT runs its own CodeBuild pipelines |

## Accounts and OUs to start from

Control Tower creates the Security OU with the log archive and audit accounts, and a Sandbox OU. Everything else is Terraform's:

```
Root
├── Security           (Control Tower: log-archive, audit)
├── Sandbox            (Control Tower)
├── AFT                (AFT management account, its own OU as AWS recommends)
├── Infrastructure     (network, shared services)
├── Workloads
│   ├── Dev
│   ├── Test
│   └── Prod
└── PolicyStaging      (one or two accounts used to test new guardrails)
```

Three decisions this layout rests on:

- **Environment as the OU.** Guardrails differ by environment, so the environment is the OU and the team is part of the account name and a tag. A team-per-OU layout puts the team on the guardrail boundary instead.
- **Three levels deep at most.** Organizations allows five, but deep trees make SCP inheritance hard to read.
- **Plan the address space first.** Transit Gateway routing cannot work with overlapping CIDRs, so reserve ranges before any account exists. The demo hands out one `/20` per account from a `/16` per environment, which runs out at 16 per environment. A real estate needs IPAM.

## Deploying AFT

AFT is a Terraform module, and the whole repository is the module. The inputs below are real input names from its README. The values are placeholders.

```hcl
module "aft" {
  source = "github.com/aws-ia/terraform-aws-control_tower_account_factory"

  ct_management_account_id  = var.ct_management_account_id
  log_archive_account_id    = var.log_archive_account_id
  audit_account_id          = var.audit_account_id
  aft_management_account_id = var.aft_management_account_id
  ct_home_region            = "us-east-1"

  vcs_provider                                  = "github"
  account_request_repo_name                     = "northstar/aft-account-request"
  global_customizations_repo_name               = "northstar/aft-global-customizations"
  account_customizations_repo_name              = "northstar/aft-account-customizations"
  account_provisioning_customizations_repo_name = "northstar/aft-account-provisioning-customizations"

  terraform_distribution = "oss"
  terraform_version      = "1.6.1"
}
```

Points from the AWS guide worth planning for:

- Deploy it with credentials that last at least 60 minutes. A timeout fails the deployment.
- The module does not manage its own state backend. Keep the state, or configure an S3 backend, because later AFT upgrades need it.
- Terraform 1.6.1 or later is required, up to but not including 2.0.
- New AFT customers in some Regions cannot connect a third-party VCS, and some Regions do not support AFT at all. Check the home Region against the list in the Control Tower limitations page before committing to one.
- `account_vending_method` is `service_catalog` by default. The `organizations` method creates accounts through Organizations and relies on Control Tower auto-enrolment, and needs a landing zone at version 3.1 or later.

## Requesting an account

A request is a Terraform module call in the `aft-account-request` repository. This replaces the YAML file in `config/accounts/`. The fields are the documented parameters. The values are examples.

```hcl
module "nsa_booking_prod" {
  source = "./modules/aft-account-request"

  control_tower_parameters = {
    AccountEmail              = "aws+booking-prod@northstar-airlines.example"
    AccountName               = "nsa-booking-prod"
    ManagedOrganizationalUnit = "Prod (ou-xxxx-xxxxxxxx)"
    SSOUserEmail              = "aws+booking-prod@northstar-airlines.example"
    SSOUserFirstName          = "Platform"
    SSOUserLastName           = "Team"
  }

  account_tags = {
    team        = "booking"
    environment = "prod"
    ring        = "prod"
  }

  change_management_parameters = {
    change_requested_by = "platform-team"
    change_reason       = "New booking production account"
  }

  custom_fields = {
    environment = "prod"
    cost_center = "CC-1001"
  }

  account_customizations_name = "prod"
}
```

- `module name` must be unique per request.
- A nested OU must be written as `OUName (ou-id)`.
- `control_tower_parameters` cannot be changed while the account is being provisioned.
- `custom_fields` are deployed as SSM parameters in the new account under `/aft/account-request/custom-fields/`. This is how the baseline reads the environment, and it is the production form of what `config/envs` does here.
- `account_tags` tag the account in Organizations. The include filter of `aft-invoke-customizations` selects by these tags, so the ring belongs here and not in `custom_fields`.

Accounts are processed first in, first out, and AFT creates several at a time.

## The order things run in

1. The request is merged and the pipeline queues it.
2. The account is provisioned in the Control Tower management account.
3. Provisioning customizations run in a Step Functions state machine.
4. Global customizations run, which is where `modules/baseline` lives.
5. Account customizations run, selected by `account_customizations_name`.

Global and account customizations are Terraform, Bash or Python. Provisioning customizations are a Step Functions state machine for integrations that are not Terraform.

## Scale

The limits below are from the AWS documentation. They are quotas and tested defaults, not measurements of this design.

| Limit | Value |
|---|---|
| Accounts in a Control Tower landing zone | 10,000, and 1,000 per OU (not adjustable) |
| Account operations in progress at once (Control Tower, Organizations) | 5 |
| AFT `concurrent_account_factory_actions` and `maximum_concurrent_customizations` | 5 and 5, the tested defaults. AWS says higher values may reduce stability |
| SCPs attached directly to a root, OU or account | 10 |
| SCP document size | 10,240 characters |
| OU nesting | 5 levels |
| Control Tower Auto Enroll | one account move at a time per destination OU |

What this means in practice:

- Account count is not the constraint. Throughput is. At 5 customization runs at a time, a baseline change to 500 accounts is about 100 batches. Multiply by the time one run takes to get the elapsed time. That figure has not been measured here.
- This is why the ring policy still matters. AFT decides how many run at once, and a ring policy decides what runs first and when to stop.
- Moving an account directly in Organizations, and enrolling accounts through Auto Enroll, do not emit the event that customization triggers listen for. Neither runs customizations on its own, so re-run them manually with `aft-invoke-customizations`. A moved account is also out of sync with Control Tower governance until it is re-enrolled.

## Changing the baseline across accounts

Push the change to the global or account customizations repository, and nothing happens yet. A Step Functions run starts the pipelines. The state machine is `aft-invoke-customizations`, in the AFT management account, and it takes include and exclude lists by account, OU, tag or all accounts. This is the production form of the ring and `ACCOUNTS` selection used here.

A preview before anything is applied (`plan_only` runs `terraform plan` in place of apply):

```json
{
  "include": [
    { "type": "tags", "target_value": [ { "ring": "canary" } ] }
  ],
  "plan_only": true
}
```

Then the real run for the same canary accounts, and again for each later ring:

```json
{
  "include": [
    { "type": "tags", "target_value": [ { "ring": "canary" } ] }
  ]
}
```

To re-run customizations without repeating provisioning, add `"bypass_steps": ["provisioning_bootstrap"]`.

The ring order from this repository would live in the pipeline that calls the state machine: start the canary ring, wait for its customization pipelines to finish, check the result, then start the next ring. The AFT documentation describes no failure threshold that stops a ring, so that stop rule has to be written around it. Prod approval can use a GitHub environment with required reviewers on that pipeline.

## State

AWS documents that AFT creates its own backend, and that the AFT module itself does not manage a backend for its own state.

| What | Source in the documentation |
|---|---|
| Backend module | the AFT module includes `aft-backend`, with an S3 bucket and a lock table, KMS keys and replication to a secondary Region (`tf_backend_secondary_region`) |
| Purpose | state tracking for AFT's own state and, for the open-source Terraform distribution, for the customization runs |
| The module's own state | not managed. Keep the state file after applying the module, or configure an S3 backend, because later upgrades need it |
| Plan-only output | a separate encrypted S3 bucket in the AFT management account, 30 days retention by default |

The AWS documentation does not describe the key layout inside that backend, nor whether customization state is held per account or per customization. Check the `aft-backend` module before relying on a layout.

Proposed layout for production:

| State | Where | Key | Why |
|---|---|---|---|
| AFT pipeline state | AFT management account, the `aft-backend` bucket and lock table | managed by AFT | AFT creates and owns it |
| The AFT module deployment | an S3 backend you create | `aft/terraform.tfstate` | the module does not manage this one |
| The organisation stack | management account bucket | `org/terraform.tfstate` | one per organisation: SCPs, OUs, delegated administration |
| Account baseline | AFT's backend, per account | per account | one failed account cannot block or corrupt another |
| Prod baseline, if run outside AFT | a separate bucket readable only by the prod apply role | `baseline/<env>/<account_id>.tfstate` | the demo already scopes each apply role to its prefix, and a separate bucket adds its own key and bucket policy |

## Drift

A scheduled `plan_only` run per ring is the production form of `scripts/drift.sh`. AFT publishes failures to an SNS topic (`aft-failure-notifications`), which should go to the on-call channel. Treat production drift as an incident, and record any console change in code within a set time.

## Guardrails

Terraform owns the SCPs, with `prevent_destroy` set on OUs and SCPs so a stray destroy cannot remove them. Four rules from the SCP design that matter in production:

- **Stage new SCPs.** Attach a new SCP to the PolicyStaging OU first, then Sandbox, then Workloads, with a variable that decides how far it has been promoted. This answers the gap in this repository, where an SCP change reaches an OU in one step.
- **Test before attaching.** `aws iam simulate-principal-policy` checks an SCP for a deny case, an allow case and a global-service case. Moto cannot do this, so it only works against real AWS.
- **Know the rollback.** Detach the policy with `aws organizations detach-policy`, then remove the attachment from Terraform state with `terraform state rm`. Skipping the second step means the next apply attaches it again.
- **Stay under the quotas.** Control Tower attaches its own SCPs to the OUs it manages, so leave room under the limit of 10.

The management account is not affected by SCPs, so nothing else should run in it.

### SCPs worth adding

The five SCPs in `policies/scp/` cover the baseline. A production catalogue would grow towards the list below. Only the "built" rows exist in this repository.

| SCP | What it denies | Attach to | Status here |
|---|---|---|---|
| Required tags | creating taggable resources, starting with EC2 instances, without the `cost_center` and `owner` tags | Workloads | not built. The baseline sets the tags with Terraform `default_tags`, but nothing enforces them |
| Region restriction | any action outside the approved regions, except global services | root | built (`region-restriction`) |
| Root user lockdown | every action by the root user of a member account | root | built (`DenyRootUser` in `baseline-guardrails`) |
| No long-lived credentials | IAM users, access keys and login profiles | Test, Prod | built (`deny-iam-users`) |
| Data protection | KMS key deletion, backup vault and recovery point deletion | Prod | built (`prod-data-protection`) |
| Protect Control Tower | changing or deleting the stacks, roles, trail, Config rules and log groups that Control Tower creates | root | not applicable here, Control Tower is not simulated. `baseline-guardrails` protects this repository's own roles |
| Quarantine | all new actions, with an exception for the break-glass role | one account | `deny-all` exists on the Suspended OU. Production attaches it to the single account under investigation |
| Sandbox cost limits | large instance types and costly services | a Sandbox OU | not built, there is no Sandbox OU here |
| Compliance scope | services outside the compliance scope, unencrypted S3 writes and public S3 ACLs for workloads that handle card data | a dedicated OU | not built. NorthStar takes card payments, so PCI scope is the likely first one, reviewed with the compliance team |

**Required tags.** AWS documents that tag policies do not enforce missing tag keys. Its guidance for that case is to use an SCP that stops IAM principals creating certain resource types when the request lacks the tags. A first version for EC2 instances looks like this:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "RequireCostCenterTag",
      "Effect": "Deny",
      "Action": "ec2:RunInstances",
      "Resource": "arn:aws:ec2:*:*:instance/*",
      "Condition": { "Null": { "aws:RequestTag/cost_center": "true" } }
    },
    {
      "Sid": "RequireOwnerTag",
      "Effect": "Deny",
      "Action": "ec2:RunInstances",
      "Resource": "arn:aws:ec2:*:*:instance/*",
      "Condition": { "Null": { "aws:RequestTag/owner": "true" } }
    }
  ]
}
```

- **One statement per tag.** Keys in the same condition block are combined with AND, so a single statement listing both keys would deny only when both tags are missing.
- **Coverage is per action.** Only actions that support the request tag condition key, and resource types that can be tagged at creation, are covered. Check each service's condition keys before relying on it, and expect to add statements one resource type at a time.
- **Tags must be in the create request.** Terraform's `default_tags` normally send them, but check each resource type in the staging OU first, because a tag added after creation does not satisfy this SCP.
- **Add a detective check.** An AWS Config required-tags rule reports resources that slipped through, and a tag policy keeps the values and capitalisation consistent.
- **Not tested here.** The JSON is valid and sits well under the 10,240 character limit, but moto does not evaluate SCPs, so the behaviour has not been run.

## Operations to prepare before the first account

- **Break-glass.** A cross-account role created in every account by the global customization, with a one hour session, an alert when it is assumed and a review within a day.
- **Quarantine.** A deny-all SCP attached to one account, not an OU, with an exception for the break-glass role, so forensics stay possible.
- **New-account validation.** After vending, check CloudTrail, the Config recorder, GuardDuty, Security Hub, the S3 account public access block, EBS default encryption and the number of attached SCPs. Do not hand the account over until the checks pass.
- **Identity.** Use Identity Center with permission sets by job function and no long-lived IAM users. Where the baseline has to reference customer-managed policies, they must exist in the account first.
- **Delegated administration.** Run security services from the audit account and Identity Center from its own account, so the management account stays quiet.

## What AFT does not give you

- **Ring order and stop rules.** AFT runs the accounts you select, 5 at a time. Order, thresholds and promotion are yours to build around it.
- **A change-impact view across accounts.** `plan_only` plans accounts one run at a time. A pull request that shows the affected accounts, like `scripts/affected.sh` here, has to be built.
- **Re-runs on every event.** Account moves made outside AFT and Auto Enroll do not trigger customizations.
- **Its own state.** The AFT module's state is yours to keep.

## Existing accounts

Control Tower enrolment deploys its baseline into an account, applies the OU's mandatory controls and turns on AWS Config, so an account that already has a Config recorder or delivery channel must have them removed first. It does not create a VPC or remove an existing one. An OU of up to 1,000 accounts can be registered at once. For code ownership, AFT can manage an account it did not create, if the account is enrolled and is in the same organisation. Review the guardrail impact before moving an account under an OU, and apply the baseline to a small group first.

## Sources

- [Deploy AFT](https://docs.aws.amazon.com/controltower/latest/userguide/aft-getting-started.html) and [customization options](https://docs.aws.amazon.com/controltower/latest/userguide/aft-account-customization-options.html), AWS documentation.
- [Account request parameters](https://docs.aws.amazon.com/controltower/latest/userguide/aft-provision-account.html) and [Control Tower limitations](https://docs.aws.amazon.com/controltower/latest/userguide/limits.html), AWS documentation.
- [`aws-ia/terraform-aws-control_tower_account_factory`](https://github.com/aws-ia/terraform-aws-control_tower_account_factory), the module and its README.
- [AFT tutorial](https://developer.hashicorp.com/terraform/tutorials/aws/aws-control-tower-aft), HashiCorp.
- [`aws-ia/terraform-aws-iam-identity-center`](https://github.com/aws-ia/terraform-aws-iam-identity-center), for managing permission sets and assignments.
