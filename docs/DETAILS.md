# NorthStar Airlines: AWS landing zone automation, full details

This is the long reference. The short version is in [README.md](../README.md), and the demo is walked through in [demo.md](demo.md).

This repository is a proof of concept for the NorthStar Airlines public cloud case study. It shows how one reusable Terraform baseline, driven by layered YAML configuration, is applied to every AWS account in an organisation, with dev, test and prod differing only through configuration. It runs locally and in GitHub Actions against [moto](https://github.com/getmoto/moto), an AWS API emulator, so no AWS account is needed.

Section [Case study requirements and where they are answered](#case-study-requirements-and-where-they-are-answered) maps each requirement to the code and to the part of the demo that shows it.

## Contents

- [Quick start](#quick-start)
- [Scope and assumptions](#scope-and-assumptions)
- [Architecture](#architecture)
- [Configuration model](#configuration-model)
- [Managing many accounts and environments in Terraform](#managing-many-accounts-and-environments-in-terraform)
- [CI/CD and credentials](#cicd-and-credentials)
- [Management account and new accounts](#management-account-and-new-accounts)
- [Guardrails and bootstraps](#guardrails-and-bootstraps)
- [Org-wide change, drift, failures and scale](#org-wide-change-drift-failures-and-scale)
- [Demo script](#demo-script)
- [What the demo does and does not prove](#what-the-demo-does-and-does-not-prove)
- [Repository layout](#repository-layout)
- [Production recommendation and next steps](#production-recommendation-and-next-steps)
- [Case study requirements and where they are answered](#case-study-requirements-and-where-they-are-answered)
- [AI usage](#ai-usage)

## Quick start

Prerequisites: Python 3.13, Terraform 1.10 or newer (`.bin/terraform` is used if present) and `curl`. Docker is not required.

```
make venv    # once: installs moto[all,server] into .venv
make test    # terraform fmt check, then terraform test for both stacks
make demo    # the whole demo in 13 steps, printing each command and its output (about 4 minutes, see demo.md)
make add-account NAME=nsa-crewops-dev ENVIRONMENT=dev ID=200000000041
make down    # stops moto and removes .demo/
```

`make add-account` writes a ninth account file, bootstraps only that account, rolls out only that account and checks it for drift. Delete the generated file in `config/accounts/` afterwards to return to the eight-account demo.

## Scope and assumptions

| # | Assumption | Consequence in this design |
|---|---|---|
| 1 | AWS, with hundreds of accounts and new accounts created regularly across dev, test and prod | Work must scale with the size of a change, not with the number of accounts |
| 2 | One AWS Organization. The management, log archive, security, network and CI/CD accounts already exist | Their IDs are placeholders in `config/global.yaml`. The demo does not create them |
| 3 | One home region (`us-east-1`) for the baseline | Multi-region would add a provider alias per region |
| 4 | Teams do not get admin in prod, and changes reach accounts only through the pipeline | Human access is read-only or operator in prod, and the pipeline roles are the only writers |
| 5 | New accounts must be usable with no manual per-account step | A StackSet places the Terraform execution role in every account at creation |
| 6 | Simulated environments are acceptable (case study guideline) | Moto stands in for AWS. Its limits are listed under [What the demo does and does not prove](#what-the-demo-does-and-does-not-prove) |
| 7 | The demo is hand-built so each step is visible | In production, AWS Control Tower and Account Factory for Terraform (AFT) would replace the vending and bootstrap parts (see [Production recommendation](#production-recommendation-and-next-steps)) |

The demo builds account vending, bootstrap and the baseline by hand so a reviewer can follow every step. In production this part would not be built. AWS Control Tower would provide the foundation and AFT would vend accounts, with `modules/baseline` kept as the AFT global customization. Control Tower handles account lifecycle, mandatory controls and the audit and log archive accounts. AFT would replace `scripts/bootstrap.sh` and the account files with its account-request repository. The Control Tower documentation lists limits, such as five concurrent account operations, which is another reason to let the AWS service queue that work.

## Architecture

![Resources and trust chain](architecture-v2.png)

![Command flow from PR to drift check, with workflow and script names](command-flow-v2.png)

![Rings, circuit breaker, prod approval and nightly drift](flow-v2.png)

Interactive versions: [`docs/architecture.html`](architecture.html) and [`docs/command-flow.html`](command-flow.html).

Organisation layout, as created by `stacks/org` from `config/org.yaml`:

![OUs, SCPs and who applies what](ou-structure-v2.png)

| OU | Accounts | SCPs attached directly | Applied by |
|---|---|---|---|
| Root | management account (SCPs do not apply to it) | `baseline-guardrails`, `region-restriction` | `org.yml` |
| Security | log archive, security tooling | inherits root | `org.yml` |
| Infrastructure | network (Transit Gateway), CI/CD | inherits root | `org.yml` |
| Workloads / Dev | `nsa-booking-dev`, `nsa-loyalty-dev`, `nsa-platform-canary` | inherits root | `org.yml` places them, `rollout.yml` applies the baseline |
| Workloads / Test | `nsa-booking-test`, `nsa-loyalty-test` | `deny-iam-users` | same |
| Workloads / Prod | `nsa-booking-prod`, `nsa-loyalty-prod`, `nsa-crewops-prod` | `deny-iam-users`, `prod-data-protection` | same |
| Suspended | none | `deny-all` | `org.yml` |

The Security and Infrastructure accounts are assumed to exist (their IDs are placeholders in `config/global.yaml`). Interactive version: [`docs/ou-layout.html`](ou-layout.html).

| Requirement | How it is met |
|---|---|
| Centralised management | `stacks/org` owns OUs, SCPs, account creation and Identity Center. SCPs attach to OUs, so a new account inherits its guardrails when it is placed |
| Environment-specific permissions | `config/envs/<env>.yaml` maps IdP groups to permission sets and sets the `WorkloadDeployer` role. Developers get PowerUser in dev and ReadOnly in prod. Test and prod add a permissions boundary |
| Shared services | Accounts reference the central flow log bucket and Transit Gateway from `config/global.yaml`. The network and log archive accounts own them |
| Standardised infrastructure | `modules/baseline` creates the same account settings, VPC, flow logs and roles everywhere |

`modules/baseline` creates: account alias, password policy, default EBS encryption, S3 account public access block, a VPC with private subnets per availability zone, the default security group, VPC flow logs to the central bucket, the `PlatformPermissionsBoundary` policy, a `PlatformSecurityAudit` role and a `WorkloadDeployer` role.

The Transit Gateway attachment, AWS Budgets and EC2 instance metadata defaults are not in the module because moto does not support them (see [limits](#what-the-demo-does-and-does-not-prove)). They would be added when running against real AWS.

## Configuration model

```
global.yaml  ->  envs/<env>.yaml  ->  accounts/<name>.yaml
```

Later layers win. `stacks/baseline` takes one input, `-var account=<name>`, and merges the three files with `yamldecode`.

| Layer | File | Holds |
|---|---|---|
| Organisation | `config/global.yaml` | core account IDs, shared service references, tags, baseline defaults and the `locked` list |
| Environment | `config/envs/<env>.yaml` | AZ count, deployer role policies, boundary on or off, the IdP group to permission set map |
| Account | `config/accounts/<name>.yaml` | name, account ID, environment, owner, cost centre, `vpc_cidr`, optional `ring: canary`, tags |

Keys listed under `locked` in `global.yaml` (`ebs_default_encryption`, `s3_block_public_access`, `vpc_flow_logs`) cannot be changed below the organisation level. A precondition fails the plan before any API call:

```
nsa-booking-dev overrides locked guardrails: ebs_default_encryption
```

One file per account keeps merge conflicts rare at hundreds of accounts, allows `CODEOWNERS` per team, and makes the question "which accounts does this change touch" a simple one.

## Managing many accounts and environments in Terraform

**One root stack, one state per account.** The same code runs once per account with its own state key, `baseline/<env>/<account_id>.tfstate`, in S3 with native locking (`use_lockfile`, since DynamoDB locking is deprecated). Separate states give a small blast radius, short plans and independent retries. Alternatives considered and rejected:

| Alternative | Why it was rejected |
|---|---|
| One state for all accounts | Slow plans, lock contention, and one failure blocks every account |
| A folder or workspace per account | Copy and paste at scale, and workspaces hide which account is selected |
| Terragrunt | Fine for fan-out, but the ring and circuit breaker policy is the important part and it is under 50 lines of shell here |

### State layout

State is one S3 object per account, plus one for the organisation. These are the objects the demo produces in moto, listed from `s3://nsa-tfstate`:

| State | Bucket and key | Holds | Written by |
|---|---|---|---|
| Account baseline | `nsa-tfstate`, `baseline/<env>/<account_id>.tfstate` | the resources the baseline creates in that account: 15 in dev and test, 16 in prod, which has a third availability zone (about 23 to 26 KB) | `rollout.yml`, or `scripts/apply.sh` |
| Organisation | `nsa-org-tfstate`, `org/terraform.tfstate` | OUs, SCPs, attachments, accounts and Identity Center assignments | `org.yml` |

- **Key is the environment and the account ID, not the name.** Renaming an account file does not move its state. In the demo, `baseline/prod/200000000013.tfstate` is `nsa-booking-prod`. The canary account has `environment: dev`, so its state sits under `baseline/dev/`.
- **Locking** uses Terraform's native S3 lockfile (`use_lockfile`), which writes a `.tflock` object next to the state while a run is active. No DynamoDB table is needed.
- **The local `.demo/work/<account>/` folders** hold Terraform's working directory and plugins only. They are a cache and can be deleted.
- **Moto keeps state in memory**, so `make down` discards it. Nothing in the demo is persisted.
- **In production** the baseline bucket would sit in the CI/CD account with versioning, encryption and one bucket per environment, so prod state is readable only by the prod apply role. The demo's single shared bucket is the gap named above.

`make demo` prints the state key and the number of resources in state after every apply, and lists the bucket after the rollout.

**Rings.** An account's ring is its environment, except that one account can set `ring: canary`. A rollout goes canary, dev, test, prod. A ring stops the rollout when more than 10% of its accounts fail. Prod tolerates none. The check runs inside each job, so when a ring is split into shards each shard applies its own threshold and failures are not added up across the ring. The limit rounds down, so a ring of fewer than 10 accounts stops on a single failure.

**Environment state buckets.** In real AWS, use one state bucket per environment (AWS guidance is to separate backends per environment) so prod state is reachable only by the prod apply role. The demo uses a single bucket, `nsa-tfstate`, and scopes each apply role to its own prefix instead: `LandingZoneApply-prod` can read, write and delete only `baseline/prod/*`, and can list the bucket only under that prefix. A job running as the dev apply role can neither assume a prod account role nor touch prod state. What a shared bucket still lacks is a separate encryption key and bucket policy per environment, which one bucket per environment would give.

**Provider credentials.** Each run configures the AWS provider with `allowed_account_ids` and an `assume_role` into the account's execution role, so a wrongly selected account fails instead of changing the wrong account.

## CI/CD and credentials

Authentication is GitHub OIDC. There are no stored AWS keys.

```
GitHub job --OIDC--> role in the CI/CD account --assume-role--> PlatformTerraformExecution (member account)
```

- `bootstrap/pipeline` creates the OIDC provider and the roles in the CI/CD account: `LandingZonePlan`, trusted for `pull_request` events and for `main` (the nightly drift run), and `LandingZoneApply-<env>`, trusted only for the matching GitHub environment on `main` and allowed to use only `baseline/<env>/*` in the state bucket. AWS requires the trust policy to restrict the `sub` claim, and recommends also restricting `ref` when `sub` names an environment.
- Each member account has `PlatformTerraformExecution` (administrator, assumable only by the matching apply role) and `PlatformTerraformPlan` (read-only, assumable only by `LandingZonePlan`). Pull request and drift plans use the read-only role. The apply role for dev cannot reach prod accounts because the prod account's role trusts only `LandingZoneApply-prod`.
- The prod ring runs in a GitHub environment named `prod` with a required reviewer, which is the approval gate. `ring.yml` already names it. The environment and its reviewer are repository settings and are not created by the code in this repository.
- Role chaining limits the chained session to one hour, so a job covers a shard of about 25 accounts and not a whole ring.

Workflows:

| File | Trigger | Purpose |
|---|---|---|
| `ci.yml` | push, pull request | `terraform test`, then the full demo against a moto server installed with pip, including a tamper and repair check and the add-account path |
| `pr-plan.yml` | pull request | for the accounts the change affects (`scripts/affected.sh`), applies the base branch to moto and plans the pull request on top, so the job summary shows the real difference. No AWS account is needed (`scripts/pr-plan.sh`) |
| `rollout.yml` | merge to `main`, nightly schedule, manual | on merge, canary then dev then test then prod through `ring.yml`. On the schedule, drift plans for all accounts, with an issue opened for prod drift. A manual run takes a `ring` (`all`, `canary`, `dev`, `test` or `prod`) and an `accounts` list to limit the rollout |
| `ring.yml` | called by `rollout.yml` | applies one ring, one matrix job per shard, using the apply role for that environment |
| `org-plan.yml` | pull request touching org config or `policies/**` | plans `stacks/org` against moto and posts the plan to the job summary (`scripts/org-plan.sh`). Against a real organisation it would use the plan-only `LandingZoneOrgPlan` role |
| `org.yml` | merge to `main` touching org config, manual | applies `stacks/org` from the management account through its own OIDC role |

## Management account and new accounts

**Management account.** It holds only Organizations, SCPs and Identity Center, and nothing else runs in it. It is managed by its own stack and pipeline, separate from member accounts:

- `bootstrap/management` is applied once by hand with administrator credentials. It creates the OIDC provider, the `LandingZoneOrg` role (trusted only for the `management` GitHub environment on `main`), the read-only `LandingZoneOrgPlan` role (trusted only for `pull_request`, with no write access to Organizations or state) and a versioned state bucket. This is the one deliberate manual step, because nothing exists yet to automate it.
- `.github/workflows/org.yml` then applies `stacks/org` on every merge that changes org config, accounts or SCPs, with its own state and a concurrency group so two runs never overlap.
- The baseline is not applied to the management account, member roles never reach it, and StackSets do not deploy to it. SCPs also do not apply to it, which is why nothing else runs there.

**What happens when an account is added.**

| Step | Who does it | What it produces |
|---|---|---|
| 1. Add `config/accounts/<name>.yaml` and open a PR | engineer (`scripts/new-account.sh` writes the file) | the account's name, ID, environment, owner and `vpc_cidr` |
| 2. PR checks | `ci.yml`, `pr-plan.yml` | org tests and a read-only plan for the new account |
| 3. Merge | reviewer | starts `org.yml` and `rollout.yml` |
| 4. Org stack | `org.yml` | the account in its environment OU, so it inherits that OU's SCPs, and its Identity Center assignments for that environment |
| 5. Bootstrap | service-managed StackSet (auto-deployment per OU) | `PlatformTerraformExecution` and `PlatformTerraformPlan` in the account, with no manual step |
| 6. Baseline | `rollout.yml` | the account's own state file and the full baseline, from the same module as every other account |
| 7. Drift | nightly job | the account is included from the next run |

An account created through AWS (Organizations, or Control Tower and AFT in production) arrives with its file already merged. A new account may take some time to receive its StackSet role, so the first rollout can fail for that account until the role exists. This follows from how StackSet auto-deployment works and was not tested here.

The demo also takes a shortcut. `scripts/new-account.sh` writes the account ID into the file, which works because moto accounts already exist. In a real organisation the ID is known only after the account is created, and `org.yml` and `rollout.yml` start independently on the same merge, so nothing makes the baseline wait for the account and its roles. The production sequence is: create the account, record its real ID, wait for the bootstrap role, then apply the baseline. Account Factory for Terraform does this, because its account request creates the account and then runs the customizations. The demo does not reproduce it.

Locally:

```
make add-account NAME=nsa-crewops-dev ENVIRONMENT=dev ID=200000000041
```

`scripts/new-account.sh` rejects a name that does not match `nsa-<app>-<env>`, an account ID that is not 12 digits and an ID that is already in use, and it assigns the next free `/20` in the environment's `/16`. The make target then runs the org tests, bootstraps only that account, rolls out only that account and checks it for drift. `ci.yml` runs the same command after the main demo.

The demo does not run steps 4 and 5 for real. `stacks/org` is covered by `terraform test` with a mocked provider, including a check that every account file gets an OU and access. `scripts/bootstrap.sh` deploys the same CloudFormation template that the StackSet would, because moto supports the StackSet API but does not auto-deploy to new accounts.

## Guardrails and bootstraps

**How SCPs are applied.** Each policy is a template in `policies/scp/`. `stacks/org` renders it with `templatefile` (allowed regions and the exempt execution role), creates it in Organizations and attaches it to the targets listed in `config/org.yaml` under `scp_attachments`. A target is `root` or an OU, never a single account, so a new account inherits whatever its OU carries the moment it is placed. Most statements exempt `PlatformTerraformExecution`, so the pipeline can still change what the SCPs protect. `DenyLeavingOrganization`, `DenyRootUser` and `RequireImdsV2` have no exemption, and nothing, including the pipeline, may do what they deny. Each rendered policy is well under the 10,240 character limit for SCPs (the largest is about 1,600).

| SCP | Attached to | What it denies | Why |
|---|---|---|---|
| `baseline-guardrails` | root | leaving the organisation; any action by the account root user; stopping or deleting CloudTrail, Config, GuardDuty, Security Hub and Access Analyzer; turning off EBS default encryption, flow logs, the S3 account public access block or the password policy; changing or deleting `PlatformTerraformExecution` and roles under `/platform/` | the controls the baseline creates cannot be undone outside the pipeline, which keeps drift rare |
| `region-restriction` | root | any action outside `us-east-1` and `us-west-2`, except global services (IAM, STS, Organizations, Route 53, CloudFront and similar) | smaller attack surface and cost control |
| `deny-iam-users` | Test, Prod | creating IAM users, access keys and console login profiles | no long-lived credentials where it matters, with access through Identity Center |
| `prod-data-protection` | Prod | scheduling KMS key deletion, disabling keys, deleting backup vaults and recovery points; launching instances without IMDSv2; creating roles without the platform permissions boundary | data recovery paths and the credential theft path stay closed in prod |
| `deny-all` | Suspended | every action | quarantine for a compromised or closed account |

**Layers that work together.**

| Layer | Where | Type | Effect |
|---|---|---|---|
| SCPs | OUs, from `stacks/org` | preventive | set the maximum permissions for every account in the OU |
| Permissions boundary `PlatformPermissionsBoundary` | `modules/baseline`, used by the deployer role in test and prod | preventive | the deployer role cannot touch `/platform/` roles and policies, create IAM users or call Organizations |
| Identity Center permission sets | `config/envs/<env>.yaml`, applied by `stacks/org` | preventive | developers get PowerUser in dev and test and ReadOnly in prod, and SRE gets Operator in prod |
| Locked keys | `config/global.yaml` | preventive, at plan time | an account or environment file that overrides EBS encryption, the S3 public access block or flow logs fails the plan |
| Ring circuit breaker | `scripts/rollout.sh` | preventive, at deploy time | a bad change stops at the first ring that fails |
| Drift plan | nightly `drift.sh` | detective | finds anything that got past the preventive layers |

**Bootstraps.** Each one exists because something has to exist before Terraform can run.

| Bootstrap | Applied by | Creates | Why it is separate |
|---|---|---|---|
| `bootstrap/management` | once, by hand, in the management account | OIDC provider, `LandingZoneOrg` and `LandingZoneOrgPlan` roles, versioned org state bucket | nothing exists yet to automate it |
| `bootstrap/pipeline` | once, in the CI/CD account | OIDC provider, the versioned baseline state bucket, `LandingZonePlan` (read-only state, assumes only `PlatformTerraformPlan`) and `LandingZoneApply-<env>` roles | the pipeline needs an identity before it can run |
| `bootstrap/account-role` | a service-managed StackSet, auto-deployed per OU | `PlatformTerraformExecution` (administrator) and `PlatformTerraformPlan` (read-only) in every member account | Terraform cannot create the role it needs to log in with, and the StackSet removes any per-account step for new accounts |
| `scripts/seed.sh` | the demo only | the state bucket and the shared log bucket in moto | stands in for the shared services accounts |

Moto does not evaluate IAM or SCP policies. The demo therefore shows that the SCPs, the permissions boundary and the trust policies are created and attached (`terraform test` on `stacks/org`), not what they deny. `ec2:ModifyInstanceMetadataDefaults` is denied by `baseline-guardrails`, but the module does not set instance metadata defaults itself because moto cannot apply them.

## Org-wide change, drift, failures and scale

**Org-wide change.** Change a value in `config/global.yaml` and open a pull request. `pr-plan` plans every account. After merge, `rollout` applies ring by ring. Nobody edits an account. Locally:

```
sed -i '' 's/password_min_length: 14/password_min_length: 16/' config/global.yaml
scripts/drift.sh      # all 8 accounts show DRIFT (pending change)
scripts/rollout.sh    # applies canary, dev, test, prod
scripts/drift.sh      # all clean
```

**Affected accounts only.** A pull request plans only the accounts it can change, so the cost of a review follows the size of the change and not the size of the estate. `scripts/affected.sh` maps the changed files to accounts:

| Changed file | Accounts planned |
|---|---|
| `config/accounts/<name>.yaml` | that account |
| `config/envs/<env>.yaml` | every account in that environment (the canary account counts as dev, by its environment) |
| `config/global.yaml`, `modules/**`, `stacks/baseline/**`, `scripts/lib.sh` | every account |
| anything else, such as `README.md`, `config/org.yaml` or workflows | none |

`scripts/pr-plan.sh` runs it against the pull request's base branch, bootstraps those accounts in moto, applies the base branch's config to them from a git worktree, then plans the pull request on top. Moto stands in for the accounts, so the plan shows only what this pull request changes. It does nothing when the list is empty. The same list can be passed to a rollout: `ACCOUNTS="$(scripts/affected.sh)" scripts/rollout.sh`. `scripts/test-affected.sh` checks the mapping and runs in `make test`.

Verified locally: after changing `az_count` in `config/envs/test.yaml`, `affected.sh` returned the two test accounts, the full drift check showed exactly those two as `DRIFT`, rolling out only those two left all 8 clean, and the other 6 accounts were never planned or applied. The git diff path was checked in a scratch repository. The workflow has not run on GitHub. The mapping is a path rule, so a change to `config/org.yaml` is planned by `org.yml` and not here.

**Rolling out to some accounts only.** The case study asks for changes to reach the whole estate, but a safe change reaches it in stages, so the design supports both. Three mechanisms narrow a rollout:

- **Rings.** `scripts/rollout.sh canary` applies only the canary account and `scripts/rollout.sh dev` only the dev ring. In the workflows, a merge runs the rings in order and a failed ring stops the rest, so prod only gets a change that already passed canary, dev and test.
- **Account list.** `ACCOUNTS="nsa-booking-dev nsa-loyalty-dev" scripts/rollout.sh` applies to exactly those accounts, which is how `make add-account` rolls out a single new account.
- **Configuration layer.** A value placed in `config/envs/dev.yaml` or `config/accounts/<name>.yaml` changes only that environment or account. Only a value in `config/global.yaml` reaches everyone. This follows from the layering and was not run as a separate demo.

Accounts that have not received a change show as `DRIFT` (pending change) on the drift check until their ring runs. Verified locally: after changing `password_min_length` in `config/global.yaml` and running `scripts/rollout.sh canary`, the canary was clean and the other 7 accounts still showed `DRIFT`. After `scripts/rollout.sh dev`, the 2 dev accounts were clean too and the 5 test and prod accounts still showed `DRIFT`.

From GitHub, run `rollout` manually and set `ring` to one ring, `accounts` to a space separated list, or both. For example, `ring: dev` with `accounts: nsa-booking-dev` applies that one account. The input is checked first, so a misspelt account name fails the run before any apply, and a prod ring still waits on the `prod` environment reviewers. The filter is tested locally (`scripts/matrix.sh`) and the workflow passes `actionlint`, but it has not been run on GitHub.

**Drift.** A nightly `terraform plan -detailed-exitcode` per account, using the read-only plan role. Exit code 2 means drift. `scripts/tamper.sh` turns EBS default encryption off in an account to demonstrate it, and re-applying repairs it. Non-prod drift would be re-applied automatically. Prod drift opens an issue for the owner. SCPs that only the pipeline role may bypass are the preventive layer and make drift rare. Auto-repair of non-prod is a recommendation and is not implemented in the workflows.

**Failures.** Throttling is retried with backoff, up to three attempts per account. A failed account does not touch other accounts' state. A ring that exceeds its failure threshold stops and later rings never start, which confines a bad change to the canary and dev rings. The threshold is evaluated per job and after that job's batch of accounts has finished, so a ring split into several shards does not yet have one ring-wide count. Recovery is fix forward or `git revert`, both of which go through the same rings.

**Scale.** Work grows with the size of a change, not with the number of accounts. Rollout runs 4 accounts at once per job and `scripts/matrix.sh` splits a ring into shards of 25. GitHub caps a matrix at 256 jobs and concurrent jobs at 20 to 500 depending on plan, so shards, not one job per account, are the unit of work. This is reasoning, not a measurement: the demo applies 8 accounts in about a minute against moto, but real AWS will be slower, so budget minutes per account and size shards to stay under the one hour role session.

## Demo script

[`demo.md`](demo.md) walks through all 13 demo steps and what each one does. `make demo` runs `scripts/demo.sh`, which prints a heading for each step, then every command it runs with its output and exit code. It covers the unit tests, rollout, a locked-guardrail override that fails, an organisation-wide change, a canary-first rollout, drift repair and a new account, and it fails the moment a result is not what that step expects. `DEMO_PAUSE=1 make demo` waits for Enter before each step, which suits a live presentation, and `SKIP_TESTS=1` skips `terraform test`. `ci.yml` runs the same script on every pull request, so the GitHub log reads the same as the local terminal, with one collapsible group per step. The script restores `config/global.yaml`, removes the account it adds, and leaves moto running until `make down`.

The steps below are the thirteen steps of `scripts/demo.sh` grouped by what each shows. [`demo.md`](demo.md) has the individual commands.

| Group | Commands | Point out |
|---|---|---|
| Environment-specific configuration (run by hand, not in the script) | `diff config/envs/dev.yaml config/envs/prod.yaml` | dev and prod differ only in configuration: 2 against 3 availability zones, the password age (90 against 60 days) and the permissions boundary (off against on) |
| Setup | `make test`, then moto, seed and `scripts/bootstrap.sh` | the same module is unit tested per environment, the locked-guardrail rule has a test, and the Terraform roles exist in every account |
| Roll out and check | `scripts/rollout.sh`, then `scripts/drift.sh` | 8 accounts applied ring by ring, one state each, and all clean |
| Locked guardrail | append `ebs_default_encryption: false` to an account file, `scripts/plan.sh nsa-booking-dev` | the plan fails with `overrides locked guardrails: ebs_default_encryption`, and the account file is restored |
| One organisation-wide change | edit `config/global.yaml`, `scripts/affected.sh`, `scripts/drift.sh` | one file edited, all 8 accounts named, the plan shows `14 -> 16`, and every account shows pending |
| Canary first | `scripts/rollout.sh canary`, then `scripts/drift.sh` | only the canary account has the change and the other 7 still show pending |
| Finish the rollout | `scripts/rollout.sh`, then `scripts/drift.sh` | the change converges ring by ring and all accounts are clean |
| Drift | `scripts/tamper.sh nsa-booking-prod`, `scripts/drift.sh`, `scripts/apply.sh nsa-booking-prod` | out-of-band drift is detected and repaired |
| New account | `make add-account NAME=nsa-crewops-dev ENVIRONMENT=dev ID=200000000041` | one file, rolled out alone, and 9 accounts clean at the end |

The full script takes about 4.5 minutes of machine time, which leaves no room to explain it in a five minute slot. For the live slot, run setup, the first rollout and the tests beforehand, then show the environment diff, the global change with its plan, the canary rollout and drift check, and the finished rollout. Describe the drift repair and the new account without running them.

## What the demo does and does not prove

Moto is used for:

| Service | Used for |
|---|---|
| STS | assume-role into separate accounts (the 12 digit ID in the role ARN selects the account) |
| IAM | roles, policies, password policy, account alias, OIDC provider, managed policies (`MOTO_IAM_LOAD_MANAGED_POLICIES`) |
| EC2 | VPC, subnets, default security group, flow logs, default EBS encryption |
| S3 and S3 Control | Terraform state with native locking, public access block, the shared flow log bucket |
| CloudFormation | the execution role template deployed by `scripts/bootstrap.sh` |
| CloudFormation StackSets and Organizations | `bootstrap/account-role/stacksets.sh` was run once against moto to confirm the API calls succeed. It is not part of `make demo` |

It does **not** prove:

- IAM and SCP enforcement. Moto does not evaluate policies, so the trust policies, SCPs and permissions boundary are shown as code but not tested for what they deny.
- GitHub OIDC. There is no real token, so the pipeline roles are validated (`terraform validate`) but not exercised. The workflows use dummy credentials in the demo and `configure-aws-credentials` against real AWS.
- The GitHub deployment workflows. `ci.yml`, `pr-plan.yml` and `org-plan.yml` run against moto and have passed on GitHub. `rollout.yml`, `ring.yml` and `org.yml` deploy to real AWS. On merge they ran and failed at `configure-aws-credentials`, because no AWS account or OIDC role exists behind the role ARNs. The canary job did select the dev apply role, but nothing past authentication ran. The later rings were skipped because the canary job failed, which is job dependency and not the account failure threshold. The `include: []` skip logic and the apply path are therefore untested.
- StackSet auto-deployment to a new account.
- Staged rollout of SCP changes. A pull request shows the plan, but SCPs apply to an OU in one step (see [Org and SCP changes](#org-and-scp-changes)).
- `stacks/org` against a real organisation. It is checked with `terraform test` using a mocked provider and not applied. `bootstrap/management` and `bootstrap/pipeline` are only validated.
- Real timing and throttling.
- Resources left out of the module because of moto limits: `aws_ec2_instance_metadata_defaults` (moto returns a 500 and the provider retries without end), `aws_budgets_budget` (moto lacks `ListTagsForResource`, so apply hangs) and the Transit Gateway attachment (not yet tested).

## Repository layout

```
config/            global.yaml, org.yaml, envs/, accounts/
modules/baseline/  the reusable account baseline
stacks/baseline/   root module applied once per account
stacks/org/        OUs, SCPs, account creation, Identity Center
policies/scp/      SCP templates
bootstrap/         management/ (org pipeline role), pipeline/ (OIDC, roles) and account-role/ (StackSet template)
scripts/           moto, seed, new-account, bootstrap, apply, plan, rollout, drift, tamper, matrix
.github/workflows/ ci, pr-plan, org-plan, rollout, ring, org
docs/              architecture, command-flow and OU layout diagrams, and the production guide
```

## Production recommendation and next steps

[Taking this to production with Control Tower and AFT](production-with-control-tower-and-aft.md) explains why the demo is hand-built, how each part maps onto AFT, the snippets and the limits. A summary follows.

For production, use AWS Control Tower for the foundation and Account Factory for Terraform (AFT) for account vending, and keep `modules/baseline` as the AFT global customization. This gives AWS-managed account lifecycle, mandatory controls and the log archive and audit accounts, and leaves this repository to own the baseline and the configuration model.

### Starting points for production

These were read for this design and are the templates to start from:

| Source | What it gives |
|---|---|
| [Deploy AFT](https://docs.aws.amazon.com/controltower/latest/userguide/aft-getting-started.html) (AWS documentation) | prerequisites: a Control Tower landing zone, a dedicated AFT management account (in its own OU), Terraform 1.6.1 or later and a VCS provider. The deploy can take about 30 minutes, so use credentials with at least a 60 minute session. AFT does not manage its own Terraform state backend |
| [AFT tutorial](https://developer.hashicorp.com/terraform/tutorials/aws/aws-control-tower-aft) (HashiCorp) | the four repositories and how an account request becomes an account |
| [`aws-ia/terraform-aws-control_tower_account_factory`](https://github.com/aws-ia/terraform-aws-control_tower_account_factory) | the AFT module itself. It supports GitHub, GitLab, Bitbucket and CodeCommit and OSS Terraform, Terraform Cloud and Enterprise |
| [`aws-ia/terraform-aws-iam-identity-center`](https://github.com/aws-ia/terraform-aws-iam-identity-center) | a module for permission sets, groups and account assignments that can reference users and groups from an external identity provider. It could replace the `aws_ssoadmin_*` resources in `stacks/org` |

**How this repository maps onto AFT.** AFT uses four repositories, and each has a counterpart here:

| AFT repository | Counterpart in this repository |
|---|---|
| Account request | `config/accounts/*.yaml` and `scripts/new-account.sh`. AFT creates the account first, so the real account ID is known before anything is applied, which the demo cannot reproduce |
| Global customizations | `modules/baseline`, applied to every account |
| Account customizations | the environment layer in `config/envs/` and per-account overrides |
| Provisioning customizations | the bootstrap role, although Control Tower already creates its own execution role in each account |

**Trade-offs to decide before adopting AFT.**

- AFT runs customizations in its own CodeBuild pipelines. The ring order, `affected.sh` and the drift plan in this repository would have to be rebuilt around AFT's customization triggers, or kept as a separate pipeline for changes while AFT handles account vending only.
- Customization runs are throttled (`maximum_concurrent_customizations`, default 5). Accounts moved directly in Organizations, and existing accounts enrolled through Auto Enroll, do not trigger customizations and must be re-run with the `aft-invoke-customizations` Step Function.
- Control Tower adds its own baseline to every enrolled account, including AWS Config, which must not already be set up in an existing account.
- A staging OU for new SCPs is the way to close the SCP rollout gap described under [Org and SCP changes](#org-and-scp-changes).

Further work: staged rollout and policy checks for SCP changes (below), importing existing accounts (below), IPAM for VPC CIDRs, budgets and instance metadata defaults against real AWS, OPA checks on account files, SCP tests with the IAM policy simulator, a decommissioning flow through the Suspended OU, one state bucket per environment, and rollout metrics.

### Org and SCP changes

Baseline changes get a pull request plan and a ring rollout. Org changes get less. `org-plan.yml` posts a read-only plan of `stacks/org` on a pull request, so a reviewer sees which policies, attachments and assignments change. After merge, `org.yml` applies them in one step. There is no ring, and an SCP changes what every account in its OU may do as soon as it is applied.

What the pipeline cannot see is what a policy denies. `terraform test` on `stacks/org` checks structure, such as which OU carries which SCP, and moto does not evaluate SCPs. A statement that locks out a role or a service would plan and apply cleanly and show up as an access denied error in the next baseline rollout. Every statement except `RequireImdsV2` exempts `PlatformTerraformExecution`, which keeps the pipeline able to repair things and does nothing for running workloads.

Planned improvements, none built:

- Attach a changed SCP to a canary OU or a single dev account first, then Dev, Test and Prod. Attachments are per OU in `config/org.yaml`, so the structure already allows it.
- Check policies with the IAM policy simulator or Access Analyzer policy validation against real AWS.
- Require reviewers on the `management` GitHub environment, and set `CODEOWNERS` on `policies/` and `config/org.yaml`. This is repository configuration and is not in the code.
- In production, Control Tower mandatory controls are applied and versioned by AWS. Custom SCPs would still need the steps above.

`org-plan.yml` plans `stacks/org` against moto (53 resources to add on an empty organisation), so it runs without an AWS account. The apply of `stacks/org` to moto hangs, so only the plan runs there. `LandingZoneOrgPlan` is the role a real organisation would use. It has been validated (`terraform validate`) and not run.

### Importing existing accounts

The demo covers accounts created through this repository. NorthStar already has accounts that it did not create here, so the design needs a path for them. It is not built, and what follows is the intended approach, checked against the AWS documentation and not tested.

Organisation-level governance needs no import. SCPs are attached to OUs, and an account inherits them from the OU it sits in. An account that is moved into the Dev, Test or Prod OU is governed by that OU's SCPs from that moment, and later SCP changes reach it with no per-account step. With Control Tower, an existing account in the same organisation is enrolled into a registered OU. Enrollment deploys the Control Tower baseline stack sets, applies the OU's mandatory controls and turns on AWS Config. Registering a whole OU enrolls its accounts together, up to 1,000.

Two cautions come from that. Moving an account under an OU's SCPs can break workloads that rely on something those SCPs deny, so review the effect before the move, and the Control Tower documentation advises applying the OU's SCPs first. Enrollment also requires that the account has no existing AWS Config recorder or delivery channel, and it leaves any existing VPC alone.

Putting the account under code is a separate step, and it has three parts:

| Step | What to do |
|---|---|
| 1. Describe the account | add `config/accounts/<name>.yaml` through `scripts/new-account.sh`, using the account's real ID and its existing `vpc_cidr` so it does not overlap another account |
| 2. Import it into the org stack | uncomment the `import` block in `stacks/org/main.tf` and set `import: true` in the account file, so `stacks/org` takes over the account without creating it. The block is a commented reference and has not been run. A test with the mocked provider could not exercise it, because the mock cannot import and the AWS provider rejected the override. The resource already has `prevent_destroy`. In production, register the account in the `aft-account-request` repository instead. AFT can manage an account it did not provision if the account is enrolled in Control Tower and is part of the same organisation |
| 3. Baseline it without surprises | the pull request plan for the new file is the review step, and it shows what already exists. A resource that exists and conflicts, such as a VPC or flow log, is imported into the account's state, or the config is changed to match, before the first apply. Then run `rollout` manually with `accounts` set to that account, so the first apply touches only that account |

A new account arrives with nothing in it, and an existing one does not, so the first plan is the review step. Account-wide settings such as the password policy and the EBS default are changed in place, and that change is the point of the baseline. Applying with the `accounts` input keeps the first apply to one account until the plan is understood. The `ring` input filters by an account's own ring, so leave it as `all` or set it to that account's environment.

## Case study requirements and where they are answered

| The case study asks for | Where it is answered | Shown in the demo |
|---|---|---|
| Centralised management | OUs, SCPs, account creation and Identity Center in `stacks/org`, applied from the management account by `org.yml` | `terraform test` on `stacks/org` (mocked provider) |
| Environment-specific permissions | `config/envs/<env>.yaml` access map and deployer role, environment SCPs (`deny-iam-users`, `prod-data-protection`), permissions boundary in test and prod, and role trust per environment | `make test` (developers are read-only in prod) |
| Shared services | central flow log bucket and Transit Gateway referenced from `config/global.yaml` | flow logs written to the shared bucket in every account (Transit Gateway not attached) |
| Standardised infrastructure | one reusable `modules/baseline`, applied by one root stack | `make demo` applies the same module to 8 accounts |
| Reusable Terraform | `modules/baseline` and `stacks/baseline`, with config in YAML | `make demo` |
| CI/CD for existing and new accounts | `pr-plan.yml`, `rollout.yml`, `ring.yml`, GitHub OIDC, StackSet bootstrap | `make demo` and `make add-account`. `ci.yml`, `pr-plan.yml` and `org-plan.yml` run on moto and have passed on GitHub. `rollout.yml`, `ring.yml` and `org.yml` need a real AWS account and failed at the credentials step |
| Org-wide change without per-account edits | one change in `config/global.yaml`, rolled out ring by ring | password length change: 8 accounts drift, rollout converges, 8 clean |
| PR plans scale with the change, not the estate | `scripts/affected.sh` maps changed files to accounts and `pr-plan.yml` plans only those | edit `config/envs/test.yaml`: 2 of 8 accounts named, only they drift, the others are untouched |
| Change reaches only some accounts first | rings, `ACCOUNTS` list and the config layers | `scripts/rollout.sh canary`: canary clean, other 7 still `DRIFT`. `rollout.yml` takes `ring` and `accounts` inputs (not run on GitHub) |
| Configuration drift | nightly `plan -detailed-exitcode`, prod drift opens an issue, SCPs prevent most of it | `scripts/tamper.sh`, then `scripts/drift.sh` detects it and `scripts/apply.sh` repairs it |
| Deployment failures | retry on throttling, per-account state, ring circuit breaker, prod tolerates none | an invalid CIDR in one account stops the ring and skips later rings |
| Changes across hundreds of accounts | rings, shards of 25, parallel jobs, one state per account | reasoning only: 8 accounts locally, not measured at scale |
| New accounts | StackSet bootstrap, one account file | `make add-account` |
| Interview deliverables: source code, README, presentation | this repository, this README and [`demo.md`](demo.md). The presentation is submitted as a separate file and is not in the repository | not applicable |

## AI usage

AI tools used in this submission.

| Area | Tool | What it did |
|---|---|---|
| Architecture and command-flow diagrams | Archify and `diagram-design` skills | Generated the interactive `docs/architecture.html` and `docs/command-flow.html` (Archify) and the `*-v2` diagrams (`diagram-design`) from a description of the resources, commands and slides |
| README structure and wording | `write-technical-documentation` and `review-technical-documentation` skills | Used to structure and review this document |
