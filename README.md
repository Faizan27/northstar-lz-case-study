# NorthStar Airlines: AWS landing zone automation

A proof of concept for the NorthStar Airlines public cloud case study. AWS Organizations owns the OUs, SCPs and Identity Center. GitHub Actions applies one reusable Terraform baseline to every workload account listed in `config/accounts/`, through per-environment roles, and dev, test and prod differ only through configuration. It runs locally and in GitHub Actions against [moto](https://github.com/getmoto/moto), an AWS API emulator, so no AWS account is needed.

| Read | For |
|---|---|
| This README | architecture, how each case study requirement is met, and the limits |
| [`docs/demo.md`](docs/demo.md) | the 12 demo steps and what each one does |
| [`docs/DETAILS.md`](docs/DETAILS.md) | the full reference: configuration model, CI/CD and credentials, guardrails, drift, scale, AI usage |
| [`docs/production-with-control-tower-and-aft.md`](docs/production-with-control-tower-and-aft.md) | how this design would run on Control Tower and AFT in production |

## Quick start

Prerequisites: Python 3.13, Terraform 1.10 or newer (`.bin/terraform` is used if present), the AWS CLI and `curl`.

```
make venv    # once: installs moto into .venv
make demo    # the whole demo in 12 steps, printing each command and its output (about 4 minutes)
make down    # stops moto and removes .demo/
```

`make test` runs the Terraform tests, and `make add-account` adds a ninth account. Both are described in [`docs/demo.md`](docs/demo.md).

## Assumptions

| # | Assumption | Consequence |
|---|---|---|
| 1 | Hundreds of AWS accounts, with new accounts created regularly across dev, test and prod | Work must scale with the size of a change, not with the number of accounts |
| 2 | One AWS Organization. The management, log archive, security, network and CI/CD accounts already exist | The CI/CD and security account IDs, and the shared bucket and Transit Gateway identifiers in `config/global.yaml`, are placeholders. The demo does not create these accounts |
| 3 | Teams do not get admin in prod, and changes reach accounts only through the pipeline | Human access is read-only or operator in prod, and the pipeline roles are the only writers |
| 4 | New accounts must be usable with no manual per-account step | A StackSet places the Terraform execution role in every account at creation |
| 5 | The demo is hand-built so each step is visible | In production, AWS Control Tower and Account Factory for Terraform (AFT) would own vending and bootstrap (see [Production](#production)) |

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

The Security and Infrastructure accounts are assumed to exist and the demo does not create them. The demo uses the 8 workload accounts above and adds a ninth, `nsa-crewops-dev`, in its last step. Interactive version: [`docs/ou-layout.html`](docs/ou-layout.html).

Resources and the trust chain ([interactive](docs/architecture.html)), then the command flow from pull request to drift check ([interactive](docs/command-flow.html)):

Resources and the trust chain ([interactive](docs/architecture.html)). The command flow from pull request to drift check is in [`docs/DETAILS.md`](docs/DETAILS.md).

![Resources and trust chain](docs/architecture.png)

| Requirement | How it is met |
|---|---|
| Centralised management | `stacks/org` owns OUs, SCPs, account creation and Identity Center. SCPs attach to OUs, so a new account inherits its guardrails when it is placed |
| Environment-specific permissions | `config/envs/<env>.yaml` maps IdP groups to permission sets and sets the `WorkloadDeployer` role. Developers get PowerUser in dev and ReadOnly in prod. Test and prod add a permissions boundary |
| Shared services | Accounts send VPC flow logs to the central log bucket set in `config/global.yaml`. A Transit Gateway ID is configured, but the attachment is not implemented in the demo |
| Standardised infrastructure | `modules/baseline` creates the same account settings, VPC, flow logs and roles everywhere |

## Key design decisions

- **Layered configuration.** `global.yaml`, then `envs/<env>.yaml`, then `accounts/<name>.yaml`, with later layers winning. Keys under `locked` (EBS encryption, S3 public access block, VPC flow logs) cannot be overridden below the organisation: a precondition fails the plan.
- **One state per account.** `stacks/baseline` runs once per account (`-var account=<name>`) with its own S3 state, so one failure cannot block or corrupt another account.
- **Rings.** An account's ring is its environment, or `canary`. A rollout goes canary, dev, test, prod, and a ring stops when more than 10% of its accounts fail. Prod tolerates none. The threshold is checked per job.
- **No stored credentials.** GitHub OIDC reaches a role in the CI/CD account, which assumes a role in the member account. Plans use read-only roles, and each environment has its own apply role, limited to its own state prefix.
- **Prod approval.** The prod ring runs in a GitHub environment named `prod`, so applies wait for a required reviewer. The environment and its reviewer are repository settings and are not created by the code.
- **Plans scale with the change.** `scripts/affected.sh` maps changed files to accounts, so a pull request plans only the accounts it can change.
- **New accounts.** One account file, a StackSet that creates the Terraform roles (the demo deploys the same template with a script), then the same baseline module. The management account has its own stack and pipeline, and the baseline never runs in it.
- **Drift and failures.** A nightly `terraform plan -detailed-exitcode` per account, retries on throttling, and a failed account never touches another account's state.

See [`docs/DETAILS.md`](docs/DETAILS.md) for the reasoning and the alternatives that were rejected.

## What the demo proves, and what it does not

- **Shown:** reusable Terraform per environment, an organisation-wide change across 8 accounts, a canary-first partial rollout, drift detection and repair, and a new account rolled out alone.
- **Not shown:** IAM and SCP enforcement (moto does not evaluate policies), real GitHub OIDC, StackSet auto-deployment, and `stacks/org` against a real organisation (it is tested with a mocked provider). Scale figures (shards of about 25, 4 applies at a time, the 10% threshold) are design choices and have not been measured.
- **Workflows:** `ci.yml`, `pr-plan.yml` and `org-plan.yml` run on moto and have passed on GitHub. `rollout.yml`, `ring.yml` and `org.yml` deploy to real AWS and need an AWS account behind their role ARNs. They failed at the credentials step (see the Actions tab).

## Production

The demo builds account vending, bootstrap and the baseline by hand so every step is visible. In production, AWS Control Tower and Account Factory for Terraform (AFT) would own that part, and `modules/baseline` would become the AFT global customization. [The production guide](docs/production-with-control-tower-and-aft.md) explains the mapping, the AFT limits and the trade-offs.

## Case study requirements and where they are answered

| The case study asks for | Where it is answered | Evidence |
|---|---|---|
| Centralised management | `stacks/org`, applied by `org.yml` | `terraform test` on `stacks/org` (mocked provider) |
| Environment-specific permissions | `config/envs/<env>.yaml`, environment SCPs, boundary in test and prod | `make test`: developers are read-only in prod |
| Shared services | flow log bucket set in `config/global.yaml`. Transit Gateway ID configured, not attached | `make demo`: flow logs go to the shared bucket |
| Standardised infrastructure and reusable Terraform | `modules/baseline` and `stacks/baseline`, with config in YAML | `make demo`: one module, 8 accounts |
| CI/CD for existing and new accounts | `rollout.yml` and `ring.yml` (apply), `pr-plan.yml` (plans), GitHub OIDC, StackSet | `make demo` and `ci.yml` run on moto. The apply workflows need real AWS |
| Org-wide change without per-account edits | one edit in `config/global.yaml`, rolled out ring by ring | demo steps 7 to 9: 8 accounts drift, then 8 clean |
| Change reaches only some accounts first | rings, an `ACCOUNTS` list, and `ring` and `accounts` inputs on `rollout.yml` | demo step 8: canary clean, other 7 still `DRIFT` |
| Configuration drift | nightly `plan -detailed-exitcode`, prod drift opens an issue | demo step 10: tamper, detect, repair |
| Deployment failures | retries on throttling, one state per account, ring threshold, prod tolerates none | logic in `scripts/rollout.sh`, not exercised by `demo.sh` |
| Changes across hundreds of accounts | rings, shards of about 25, `scripts/affected.sh` | reasoning. `affected.sh` was checked by hand on the 8 accounts |
| New accounts | StackSet bootstrap and one account file | demo step 11: `make add-account` |
| Interview deliverables | this repository and README, plus `docs/demo.md` and `docs/DETAILS.md`. The presentation is a separate file | not applicable |
