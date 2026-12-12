# Demo walkthrough

`make demo` runs `scripts/demo.sh`, which prints each step and the main commands it runs, with their output and exit codes. `ci.yml` runs the same script on GitHub. A full local run takes about 4 minutes with the tests, and less with `SKIP_TESTS=1`. Use `DEMO_PAUSE=1 make demo` to wait for Enter between steps.

AWS is simulated by [moto](https://github.com/getmoto/moto), so no AWS account is needed. Each of the 8 account files in `config/accounts/` is treated as a separate AWS account.

| Step | What runs | What is happening |
|---|---|---|
| 1. Environment | `terraform version`, `ls config/accounts`, `ls config/envs`, `diff config/envs/dev.yaml config/envs/prod.yaml` | Shows the starting point: one account file per account and one file per environment, on top of `config/global.yaml`. The diff shows how dev and prod differ: 2 against 3 availability zones, a 60 day password age, the permissions boundary on, and developers read-only in prod. |
| 2. Unit tests | `make test` | Checks formatting and the affected-accounts mapping, then runs `terraform test` on both stacks. These prove that dev and prod resolve differently from the same module and that overriding a locked guardrail fails the plan. |
| 3. Start the simulated AWS | `scripts/moto.sh up`, `scripts/seed.sh` | Starts the moto server and creates the Terraform state bucket and the shared flow log bucket that the accounts will use. |
| 4. Bootstrap | `scripts/bootstrap.sh` | Creates `PlatformTerraformExecution` and `PlatformTerraformPlan` in every account from one CloudFormation template, and prints each account's ID with the two roles it now has. Terraform cannot create the role it logs in with, so this has to exist first. A StackSet does it in a real organisation. |
| 5. Roll out | `scripts/rollout.sh` | Applies the same baseline module to every account, ring by ring: canary, dev, test, prod. For every account the output shows the state object (`s3://nsa-tfstate/baseline/<env>/<account_id>.tfstate`), how many resources are in it (15 in dev and test, 16 in prod) and Terraform's own result line. The first account of each ring also lists every resource in its state. Each account gets its own state file, and a ring stops when failures exceed its threshold (10%, so any failure in a small ring), with prod tolerating none. |
| 6. Drift check | `scripts/drift.sh` | Runs `terraform plan` on every account with the read-only role. Exit code 0 means every account matches the code, so all 8 show `clean`. The step then lists the state bucket, one object per account. |
| 7. Try to override a locked guardrail | append `ebs_default_encryption: false` to `config/accounts/nsa-booking-dev.yaml`, `scripts/plan.sh nsa-booking-dev` | An account file turns off EBS default encryption, which `global.yaml` lists under `locked`. The plan fails before any change with `nsa-booking-dev overrides locked guardrails: ebs_default_encryption`, and the step then restores the account file. The demo also expects the failure, so the run stops if the plan succeeds. |
| 8. One organisation-wide change | edit `config/global.yaml`, `scripts/affected.sh`, `scripts/drift.sh` | Changes the minimum password length from 14 to 16 in one file. No account file is edited. `affected.sh` lists all 8 accounts, the plan for one account shows `14 -> 16`, and the drift check now fails because every account has a pending change. |
| 9. Canary first | `scripts/rollout.sh canary`, `scripts/drift.sh` | Applies the change to the canary account only. The other 7 accounts still show the pending change, which is how a change reaches part of the estate first. |
| 10. Finish the rollout | `scripts/rollout.sh`, `scripts/drift.sh` | Runs the remaining rings, so every account converges and the drift check passes again. |
| 11. Detect and repair drift | `scripts/tamper.sh`, `scripts/drift.sh`, `scripts/apply.sh` | Turns off EBS default encryption by hand in `nsa-booking-prod`, as someone might in the console. The drift check finds it, and re-applying the code repairs it. |
| 12. Add a new account | `make add-account NAME=nsa-crewops-dev ENVIRONMENT=dev ID=200000000041` | Writes one account file with the next free network range and prints it, then bootstraps, applies and drift-checks that account alone, listing every resource in its new state. The other accounts are not touched. |
| 13. Final check | `scripts/drift.sh` | All 9 accounts are clean. The script then restores `config/global.yaml` and removes the account it added. |

Moto keeps running afterwards. Stop it with `make down`.

## A five minute version

The full run takes about 4 minutes of machine time. For a live slot, run the demo once beforehand so the tests and setup are known to pass, then show: the environment diff (step 1), the locked-guardrail failure (step 7), the global change with its `14 -> 16` plan (step 8), the canary rollout and drift check (step 9) and the finished rollout (step 10). Describe the tamper and repair (step 11) and the new account (step 12) without running them.

## What it does not show

Moto does not evaluate IAM or SCP policies, and GitHub OIDC needs a real AWS account. The demo creates the account baseline controls and the IAM roles. The SCPs are rendered and unit tested with a mocked provider, and `stacks/org` is not applied, so what they deny is not tested. The README lists the full set under "What the demo does and does not prove".
