# NorthStar Airlines: AWS landing zone automation

A proof of concept for the NorthStar Airlines public cloud case study. One reusable Terraform baseline, driven by layered YAML configuration, is applied to every AWS account in an organisation, with dev, test and prod differing only through configuration. It runs locally and in GitHub Actions against [moto](https://github.com/getmoto/moto), an AWS API emulator, so no AWS account is needed.

| Read | For |
|---|---|
| This README | architecture, how each case study requirement is met, and the limits |
| [`demo.md`](docs/demo.md) | the 12 demo steps and what each one does |
| [`DETAILS.md`](docs/DETAILS.md) | the full reference: configuration model, CI/CD and credentials, guardrails, drift, scale |
| [`docs/production-with-control-tower-and-aft.md`](docs/production-with-control-tower-and-aft.md) | how this design would run on Control Tower and AFT in production |

## Quick start

Prerequisites: Python 3.13, Terraform 1.10 or newer (`.bin/terraform` is used if present) and `curl`.

```
make venv    # once: installs moto[all,server] into .venv
make test    # terraform fmt check, then terraform test for both stacks
make demo    # the whole demo in 12 steps, printing each command and its output (about 4 minutes)
make add-account NAME=nsa-crewops-dev ENVIRONMENT=dev ID=200000000041
make down    # stops moto and removes .demo/
```

## Assumptions

| # | Assumption | Consequence in this design |
|---|---|---|
| 1 | AWS, with hundreds of accounts and new accounts created regularly across dev, test and prod | Work must scale with the size of a change, not with the number of accounts |
| 2 | One AWS Organization. The management, log archive, security, network and CI/CD accounts already exist | Their IDs are placeholders in `config/global.yaml`. The demo does not create them |
| 3 | One home region (`us-east-1`) for the baseline | Multi-region would add a provider alias per region |
| 4 | Teams do not get admin in prod, and changes reach accounts only through the pipeline | Human access is read-only or operator in prod, and the pipeline roles are the only writers |
| 5 | New accounts must be usable with no manual per-account step | A StackSet places the Terraform execution role in every account at creation |
| 6 | Simulated environments are acceptable (case study guideline) | Moto stands in for AWS. Its limits are listed under [What the demo does and does not prove](docs/DETAILS.md#what-the-demo-does-and-does-not-prove) |
| 7 | The demo is hand-built so each step is visible | In production, AWS Control Tower and Account Factory for Terraform (AFT) would replace the vending and bootstrap parts (see [Production recommendation](docs/DETAILS.md#production-recommendation-and-next-steps)) |

## Architecture

Organisation layout, as created by `stacks/org` from `config/org.yaml`:

![OUs, SCPs and who applies what](docs/ou-layout.png)

| OU | Accounts | SCPs attached directly | Applied by |
|---|---|---|---|
| Root | management account (SCPs do not apply to it) | `baseline-guardrails`, `region-restriction` | `org.yml` |
| Security | log archive, security tooling | inherits root | `org.yml` |
| Infrastructure | network (Transit Gateway), CI/CD | inherits root | `org.yml` |
| Workloads / Dev | `nsa-booking-dev`, `nsa-loyalty-dev`, `nsa-platform-canary` | inherits root | `org.yml` places them, `rollout.yml` applies the baseline |
| Workloads / Test | `nsa-booking-test`, `nsa-loyalty-test` | `deny-iam-users` | same |
| Workloads / Prod | `nsa-booking-prod`, `nsa-loyalty-prod`, `nsa-crewops-prod` | `deny-iam-users`, `prod-data-protection` | same |
| Suspended | none | `deny-all` | `org.yml` |

The Security and Infrastructure accounts are assumed to exist (their IDs are placeholders in `config/global.yaml`). Interactive version: [`docs/ou-layout.html`](docs/ou-layout.html).

![Resources and trust chain](docs/architecture.png)

![Command flow from PR to drift check](docs/command-flow.png)

| Requirement | How it is met |
|---|---|
| Centralised management | `stacks/org` owns OUs, SCPs, account creation and Identity Center. SCPs attach to OUs, so a new account inherits its guardrails when it is placed |
| Environment-specific permissions | `config/envs/<env>.yaml` maps IdP groups to permission sets and sets the `WorkloadDeployer` role. Developers get PowerUser in dev and ReadOnly in prod. Test and prod add a permissions boundary |
| Shared services | Accounts reference the central flow log bucket and Transit Gateway from `config/global.yaml`. The network and log archive accounts own them |
| Standardised infrastructure | `modules/baseline` creates the same account settings, VPC, flow logs and roles everywhere |

## Key design decisions

- **Layered configuration.** `global.yaml`, then `envs/<env>.yaml`, then `accounts/<name>.yaml`, with later layers winning. Keys under `locked` (EBS encryption, S3 public access block, VPC flow logs) cannot be overridden below the organisation: a precondition fails the plan.
- **One state per account.** `stacks/baseline` runs once per account (`-var account=<name>`) with its own S3 state, so one failure cannot block or corrupt another account.
- **Rings.** An account's ring is its environment, or `canary`. A rollout goes canary, dev, test, prod, and a ring stops when more than 10% of its accounts fail. Prod tolerates none. The threshold is checked per job.
- **No stored credentials.** GitHub OIDC reaches a role in the CI/CD account, which assumes a role in the member account. Plans use read-only roles. Each environment has its own apply role.
- **Prod approval (design).** Prod applies are meant to wait for an owner through a GitHub environment, with a saved plan as the stronger option. The environment and its reviewers are not created yet.
- **Plans scale with the change.** `scripts/affected.sh` maps changed files to accounts, so a pull request plans only the accounts it can change.
- **New accounts.** One account file, a StackSet that creates the Terraform roles, then the same baseline module. The management account has its own stack and pipeline, and the baseline never runs in it.
- **Drift and failures.** A nightly `terraform plan -detailed-exitcode` per account, retries on throttling, and a failed account never touches another account's state.

See [`DETAILS.md`](docs/DETAILS.md) for the reasoning and the alternatives that were rejected.

## What the demo proves, and what it does not

- **Shown:** reusable Terraform per environment, an organisation-wide change across 8 accounts, a canary-first partial rollout, drift detection and repair, and a new account rolled out alone.
- **Not shown:** IAM and SCP enforcement (moto does not evaluate policies), real GitHub OIDC, StackSet auto-deployment, and `stacks/org` against a real organisation (it is tested with a mocked provider).
- **Workflows:** `ci.yml`, `pr-plan.yml` and `org-plan.yml` run on moto and have passed on GitHub. `rollout.yml`, `ring.yml` and `org.yml` deploy to real AWS and failed at the credentials step, because no AWS account stands behind the role ARNs.
- **Scale figures** (shards of about 25, 4 applies at a time, the 10% threshold) are design choices and have not been measured.

## Production

The demo builds account vending, bootstrap and the baseline by hand so every step is visible. In production, AWS Control Tower and Account Factory for Terraform (AFT) would own that part, and `modules/baseline` would become the AFT global customization. [The production guide](docs/production-with-control-tower-and-aft.md) explains the mapping, the AFT limits and the trade-offs.

## Case study requirements and where they are answered

| The case study asks for | Where it is answered | Shown in the demo |
|---|---|---|
| Centralised management | OUs, SCPs, account creation and Identity Center in `stacks/org`, applied from the management account by `org.yml` | `terraform test` on `stacks/org` (mocked provider) |
| Environment-specific permissions | `config/envs/<env>.yaml` access map and deployer role, environment SCPs (`deny-iam-users`, `prod-data-protection`), permissions boundary in test and prod, and role trust per environment | `make test` (developers are read-only in prod) |
| Shared services | central flow log bucket and Transit Gateway referenced from `config/global.yaml` | flow logs written to the shared bucket in every account (Transit Gateway not attached) |
| Standardised infrastructure | one reusable `modules/baseline`, applied by one root stack | `make demo` applies the same module to 8 accounts |
| Reusable Terraform | `modules/baseline` and `stacks/baseline`, with config in YAML | `make demo` |
| CI/CD for existing and new accounts | `pr-plan.yml`, `rollout.yml`, `ring.yml`, GitHub OIDC, StackSet bootstrap | `make demo` and `make add-account`. The apply workflows need a real AWS account and have not run |
| Org-wide change without per-account edits | one change in `config/global.yaml`, rolled out ring by ring | password length change: 8 accounts drift, rollout converges, 8 clean |
| PR plans scale with the change, not the estate | `scripts/affected.sh` maps changed files to accounts and `pr-plan.yml` plans only those | edit `config/envs/test.yaml`: 2 of 8 accounts named, only they drift, the others are untouched |
| Change reaches only some accounts first | rings, `ACCOUNTS` list and the config layers | `scripts/rollout.sh canary`: canary clean, other 7 still `DRIFT`. `rollout.yml` takes `ring` and `accounts` inputs (not run on GitHub) |
| Configuration drift | nightly `plan -detailed-exitcode`, prod drift opens an issue, SCPs prevent most of it | `scripts/tamper.sh`, then `scripts/drift.sh` detects it and `scripts/apply.sh` repairs it |
| Deployment failures | retry on throttling, per-account state, ring circuit breaker, prod tolerates none | an invalid CIDR in one account stops the ring and skips later rings |
| Changes across hundreds of accounts | rings, shards of 25, parallel jobs, one state per account | reasoning only: 8 accounts locally, not measured at scale |
| New accounts | StackSet bootstrap, one account file | `make add-account` |
| Interview deliverables: source code, README, presentation | this repository, this README, [`demo.md`](docs/demo.md) and [`DETAILS.md`](docs/DETAILS.md). The presentation is submitted as a separate file | not applicable |