# SDLC: how a change reaches PROD

This document covers branching, environments, gates, approvals, rollback, drift, and break-glass for the DCM + dbt project. The one-page version is in the [README](../README.md).

## Principles

1. **One way to PROD.** Every change goes through a pull request to `main`. A service user deploys main. Nobody deploys PROD from a laptop.
2. **Plans are the review artifact.** Each pull request gets a DCM plan of PROD, run with a role that can plan but not deploy. Reviewers approve what Snowflake will do, not only the diff.
3. **DCM before dbt.** The RAW contract changes first (expand). dbt adopts it in a later pull request. A removal comes last, explicitly allowed (contract).
4. **One implementation.** Workflows call the same `scripts/demo.sh` steps and `sql/validation/` checks that developers run locally.
5. **Least privilege.**
   - Each environment's DCM project has its own owner role. Only service users hold the CI and PROD ones.
   - The PROD pipeline user cannot read PII in clear text.
   - CI reads only the PROD layers it defers to.
6. **No stored secrets.** GitHub OIDC tokens are exchanged through Snowflake workload identity federation. GitHub holds no password, key, or token.

## Branches and merges

- `main` is always what PROD should look like. Feature branches are short-lived. Squash-merge, so one pull request is one PROD deployment.
- **One tool per pull request when the contract changes.** Put the DCM change (`dcm/`) and the dbt change that depends on it (`dbt/`) in separate pull requests, and merge DCM first. This keeps each PROD deploy small, and every intermediate state works.
- **Labels:**
  - `allow-destructive`: the plan guard reads `dcm/guard_allow.txt`, for a reviewed contract release.
  - `dbt-full-refresh`: CI and the PROD deploy of the merged pull request build with `--full-refresh`.
  - `drift`: set by the nightly check.

## Environments

| | DEV | CI | PROD | PROD_PLAN |
| --- | --- | --- | --- | --- |
| Purpose | Interactive development | Integration test for every PR | Production | Nightly drift detection |
| GitHub Environment | n/a | `CI` (any branch) | `PROD` (`main`, required reviewer) | `PROD_PLAN` (`main`, no reviewer) |
| Deployed / run by | Developers (`scripts/demo.sh`, `CONFIRM=yes`) | `pr.yml` (`SVC_<prefix>_CI`) | `deploy.yml`, `load.yml` (`SVC_<prefix>_PROD`) | `drift.yml` (`SVC_<prefix>_PLANNER`) |
| Owner / active role | `_DCM_DEPLOYER_DEV` (developers, SYSADMIN) | `_DCM_DEPLOYER_CI` (+ `_DCM_PLANNER_PROD`) | `_DCM_DEPLOYER_PROD` (PROD user only) | `_DCM_PLANNER_PROD` (PLAN only) |
| Functional roles granted to | the developer (`DEMO_USERS` or current user) | CI user, including `STEWARD` and `PII_READER` (synthetic data) | PROD user, including `STEWARD`, **without** `PII_READER` | none |
| Data | batches loaded by hand | `data/ci_batches.txt`, reloaded every run | `load.yml` | read-only plan |
| `RUN_DBT_BUILD` task | SUSPENDED | SUSPENDED | STARTED, `WRITEBACK = FALSE` | n/a |
| Retention | 1 day | 1 day | 7 days | n/a |

All environments live in one account here. Snowflake recommends a separate account for production. With multiple accounts, set a distinct `account_identifier` per target in `dcm/manifest.yml` (or inject per-environment variables), and run bootstrap + CI identities per account.

## The gates

| Gate | Where | Checks | Stops |
| --- | --- | --- | --- |
| pre-commit | laptop | guard unit tests, leak scan, YAML, shellcheck, actionlint, private keys, gitleaks (staged) | broken scripts or workflows, committed secrets or internal identifiers |
| `static` | `pr.yml` (runs on forks too) | the same hooks, leak scan, gitleaks on full history, fixture checksums | the same, for everyone |
| `prod-plan` | `pr.yml` (`env: CI`, same-repo PRs) | `snow dcm plan --target PROD` as `_DCM_PLANNER_PROD`, then the plan guard; plan posted on the PR | definitions PROD cannot accept (F1 in-place rename, F2 type change); destructive changes (F1 drop + add) |
| `ci-env` | `pr.yml` (`env: CI`, same-repo PRs) | CI: plan -> guard -> deploy + `post_deploy` -> load fixtures -> `dcm test` -> `dbt deploy` -> Slim CI -> validation SQL | dbt code that does not fit the contract (F3); bad data (F4); incremental schema drift (F5); broken grants, masking, or row access policies |
| `deploy` | `deploy.yml` (`env: PROD`, reviewer-gated) | the same sequence on PROD, from main | anything that only fails on PROD (fails the run; see Rollback) |
| `drift` | `drift.yml` (`env: PROD_PLAN`, nightly) | `snow dcm plan` of main against PROD, PLAN-only role | manual changes to PROD objects that DCM manages |

The checks to require on `main` are `static`, `prod-plan`, and `ci-env`.

## The plan guard

DCM's plan shows a column removal as an ALTER of the table. The official deploy action's drop detection only blocks top-level DROPs of databases, schemas, tables, and stages. The same goes for a "rename" written as remove + add, or detaching a masking or row access policy. So `scripts/dcm_plan_guard.py` reads `plan_result.json` and blocks four kinds of change:

- a DROP of a data-bearing object (`DROP:<DOMAIN>:<fqn>`);
- a removed column (`COLUMN:<db.schema.table.col>`);
- a removed masking policy (`UNMASK:<db.schema.table.col>`);
- a removed row access policy (`UNROW:<db.schema.table>`).

It reports revoked grants and type changes without blocking them; a revoked `ON FUTURE` grant paired with a matching added `INHERITED ON ALL` grant on the same container and privilege is reported as `GRANT_REPLACED`. It runs on every plan: DEV (`demo.sh`), CI, PROD (PR plan and deploy), and drift.

To ship an intentional removal (a **contract** release):

1. Add the pattern to `dcm/guard_allow.txt`, for example `COLUMN:*.RAW.CUSTOMERS.CUSTOMER_SEGMENT` or `UNROW:*.RAW.CUSTOMERS`. CODEOWNERS routes the file to governance.
2. Label the pull request `allow-destructive`. The workflows pass `--allow-file dcm/guard_allow.txt` and bind `allow-drops` to that label for that pull request and its PROD deploy.
3. Once the release is in PROD, remove the entry in a follow-up pull request.

## Governance as code and post-deploy

- **Inherited grants (`04_access.sql`, `access_macros.sql`).** `MARTS_READ` and `CI_DEFER_READ` use `GRANT INHERITED SELECT ON ALL TABLES/VIEWS IN SCHEMA` instead of deprecated `ON FUTURE` grants. Issuing inherited grants requires `ALTER ACCOUNT SET FEATURE_RBAC_INHERITED_GRANTS = 'ENABLED'` and `MANAGE GRANTS ON ACCOUNT` on each deployer role (`setup/00_bootstrap.sql`). Because `MANAGE GRANTS ON ACCOUNT` is broad, `_DCM_DEPLOYER_PROD` is never granted to a human or `SYSADMIN` and is gated behind the `PROD` GitHub Environment required reviewer.
- **Masking, row access, and tags (`03_governance.sql`).** DCM defines and attaches `PII_STRING_MASK`, `CUSTOMER_REGION_FILTER` (so `STEWARD` sees only assigned states while `LOADER`, `TRANSFORMER`, `PII_READER`, and the deployer see all rows), and `PII_TYPE`.
- **Tag-based masking (`dcm/post_deploy/01_tag_masking.sql`).** `ALTER TAG ... SET MASKING POLICY ... FORCE` is not yet a native DCM attachment, so it runs via `post-scripts-path: "post_deploy"` in `dcm/deploy` (and in `scripts/demo.sh dcm-deploy` locally). `scripts/demo.sh purge` and `teardown` unset it before running `snow dcm purge`.

## Slim CI for dbt

The CI build compares the pull request with PROD's last successful dbt run:

```
snow dbt execute --import "SYSTEM$DBT_GET_LAST_SUCCESSFUL_RUN_TARGET('<prefix>_PROD.DBT_PROJECTS.<prefix>') as state" \
  <prefix> build --state ./imports/state --defer --select \
  state:modified.body+ state:modified.configs+ state:modified.contract+ \
  state:modified.macros+ state:modified.persisted_descriptions+ state:new+
```

Plain `state:modified+` includes the `relation` sub-selector; because CI and PROD live in different databases, every source relation differs and `state:modified+` selects the entire graph. Listing the sub-selectors explicitly excludes `relation` while keeping code, config, contract, macro, description, and new-node detection (`scripts/demo.sh dbt-ci`).

- **Privileges.**
  - The function needs MONITOR on the PROD dbt project object.
  - `--defer` reads PROD relations, so the CI dbt role needs SELECT on PROD `STAGING` and `MARTS`. It gets no RAW access and no PII.
  - A dbt run only gets privileges that both the caller and the profile role hold. That is why the grants go to the CI TRANSFORMER, which is both.
- **No cross-project dependency.**
  - PROD's DCM project grants `PROD.CI_DEFER_READ` to `<prefix>_CI_DEFER`, a role created by the bootstrap.
  - CI's DCM project grants that role to its TRANSFORMER.
  - Neither project references an object the other manages, so either can be planned or purged alone.
- **When it falls back to a full build:**
  - When PROD has no successful run in the last 14 days, for example before the first merge.
  - When the pull request changes `dcm/`. A contract change can break models whose code did not change, and `state:modified+` would skip them.
- **Incremental models** use `on_schema_change: fail`. When an upstream column reaches one (F5), the build fails until the pull request carries `dbt-full-refresh`. A full refresh rereads all of RAW, so on real data select only the affected models.

## Approvals and who can deploy

| Control | Enforced by | Notes |
| --- | --- | --- |
| Only the PROD service user can deploy PROD | Snowflake: `_DCM_DEPLOYER_PROD` is granted only to `SVC_<prefix>_PROD`, and validation fails if anyone else holds it | `deployer_role_held_only_by_its_service_user` in `sql/validation/02_ownership_checks.sql` |
| Only reviewer-approved `PROD` environment jobs can act as `SVC_<prefix>_PROD` | Snowflake + GitHub: `SVC_<prefix>_PROD` trusts only OIDC subject `<repo>:environment:PROD`; GitHub `PROD` environment restricts deployments to `main` and requires a reviewer | A pull request, another branch, or an unapproved run cannot mint this subject |
| Nightly drift cannot deploy and needs no reviewer | Snowflake + GitHub: `SVC_<prefix>_PLANNER` trusts `<repo>:environment:PROD_PLAN` and holds only `_DCM_PLANNER_PROD` (`PLAN`, no deploy) | Keeps unattended drift checks separated from the reviewer-gated `PROD` environment |
| GitHub-hosted runners only, OIDC only | Snowflake: user-level network policy (`GITHUBACTIONS_GLOBAL` rule) and authentication policy (`WORKLOAD_IDENTITY`, GitHub issuer) | Account-level policies are unchanged |
| Changes to `main` go through a reviewed pull request | GitHub branch ruleset on `main`: PR required, `static` + `prod-plan` + `ci-env` required, CODEOWNERS review, no force push | Available on public repositories and on paid plans for private repositories |

### GitHub Environments and private-repo fallback

On a **public repository** (and on GitHub Enterprise for private repositories), GitHub Environments with required reviewers, branch rulesets, and CODEOWNERS are all enforced directly:

- `CI` — no branch restriction; maps to `SVC_<prefix>_CI` (`<repo>:environment:CI`).
- `PROD` — `main` branch only + required reviewers; maps to `SVC_<prefix>_PROD` (`<repo>:environment:PROD`).
- `PROD_PLAN` — `main` branch only, no reviewer gate; maps to `SVC_<prefix>_PLANNER` (`<repo>:environment:PROD_PLAN`).

If you adapt this demo to a **private repository on GitHub Free** (where Environments with required reviewers, rulesets, and CODEOWNERS are unavailable), omit the `environment:` keys and fall back to `<repo>:pull_request` for `SVC_<prefix>_CI` and `<repo>:ref:refs/heads/main` for `SVC_<prefix>_PROD`.

## Rollback

| What went wrong | Do this |
| --- | --- |
| A DCM change misbehaves in PROD | Revert the pull request. The merge redeploys the previous definitions. Reverting an **expand** removes what it added: the guard blocks a column removal, so either roll forward (leave the unused column) or add `guard_allow.txt` + `allow-destructive` after confirming the data can go |
| Rows were damaged (bad load, bad update) | Time Travel (PROD keeps 7 days): `INSERT OVERWRITE INTO <table> SELECT * FROM <table> AT(OFFSET => -<seconds>)`. Restore rows in place; don't replace or rename a DCM-managed table |
| A table was dropped outside DCM | `UNDROP TABLE` within the retention period, then check that the drift plan is empty |
| A dbt change is wrong | Revert the pull request. The merge redeploys and rebuilds. If an incremental model's logic changed, label the revert `dbt-full-refresh` |
| The PROD dbt build failed after a deploy | Fix forward with a pull request, or re-run **Deploy PROD** (`workflow_dispatch`) after a transient error. To rerun only what failed: `dbt-recover` imports the failed run's artifacts (`SYSTEM$LOCATE_DBT_ARTIFACTS`) and builds `result:error+ result:skipped` |
| The scheduled task should stop | Change `dbt_task_state` for PROD in the manifest, through a pull request. A manual `ALTER TASK … SUSPEND` is undone by the next deploy, because the desired state is STARTED |

## Drift

`drift.yml` runs every night. It plans `main` against PROD with the PLAN-only role. Any change in that plan means PROD no longer matches the reviewed definitions. The job opens, or comments on, an issue labeled `drift`, and fails.

To resolve it, do one of three things:

- Undo the manual change.
- Bring it into `dcm/` through a pull request.
- Re-run **Deploy PROD** to put the definitions back.

What drift detection cannot see: DCM tracks only the objects and grants it defines. A grant added by hand outside DCM sits alongside DCM's grants and never appears in a plan. Audit those separately, for example with `SNOWFLAKE.ACCOUNT_USAGE.GRANTS_TO_ROLES`.

## The CI environment

CI is one long-lived, shared environment, and pull requests take turns in it (one `concurrency` group). It always holds the DCM state of the last pull request that ran there:

- A pull request rebased on `main` brings CI back to main plus its own change.
- A closed pull request that added DCM objects leaves them behind. The next plan shows their removal, and the guard blocks it if it is destructive.
- To reset CI, purge it as the CI deployer. Like any CI or PROD repair, that needs break-glass. Then rerun the next pull request.

**Next step for larger teams: per-pull-request environments.** Give each pull request its own DCM project and prefix, for example `<prefix>_CI_PR123`, created on open and purged on close. The [DCM docs](https://docs.snowflake.com/en/user-guide/dcm-projects/dcm-projects-cicd) show the same pattern for parallel developer environments: a distinct project object plus a templated name override. Per-developer DEV environments use it too:

```bash
snow dcm create <prefix>_ADMIN.DCM.<prefix>_DEV_JANE --target DEV --if-not-exists
snow dcm deploy <prefix>_ADMIN.DCM.<prefix>_DEV_JANE --target DEV \
  -D "prefix='<prefix>_JANE'" -D "deployer_role='<prefix>_DCM_DEPLOYER_DEV'"
```

## Identities and tokens

- **OIDC subjects.** In repositories created after 2026-07-15, the subject contains the owner and repository IDs: `repo:<owner>@<owner_id>/<repo>@<repo_id>:environment:CI`, `…:environment:PROD`, and `…:environment:PROD_PLAN`. Create the service users after the repository exists. `connections.yml` prints the exact claims each environment receives.
- **Token lifetime.** The setup action mints one OIDC token per job, and the DCM actions reuse it. Long jobs refresh it before each Snowflake step: `scripts/ci/oidc_token.sh`, and `oidc_refresh` in `demo.sh`.
- **Pinned tooling.**
  - Workflows pin every action to a commit SHA, Snowflake CLI 3.34.0, and gitleaks by checksum. Dependabot proposes updates.
  - The official DCM composite actions call their own dependencies by tag (`snowflakedb/snowflake-actions@v3`, `actions/upload-artifact@v5`, `actions/github-script@v8`). Pinning our call to a SHA does not pin those.

## Break-glass

The CI and PROD deployer roles are held only by service users, and a deployed DCM project cannot change owner. So a person can repair or tear down CI or PROD only through a recorded grant by ACCOUNTADMIN (`setup/98_break_glass.sql`):

```sql
GRANT ROLE <prefix>_DCM_DEPLOYER_PROD TO USER <you>;   -- recorded in ACCOUNT_USAGE.GRANTS_TO_USERS
-- repair, then:
REVOKE ROLE <prefix>_DCM_DEPLOYER_PROD FROM USER <you>;
```

While the grant exists, the PROD validation check `deployer_role_held_only_by_its_service_user` fails, so a forgotten revoke is visible on the next deploy.

## Humans reading PROD

No person holds a PROD deployer role. People read PROD through the functional roles. In a team those come from IdP or SCIM groups, outside this repository. In the demo, a one-off `GRANT ROLE <prefix>_ANALYST_PROD TO USER <you>` made outside DCM is enough. DCM leaves grants it does not manage alone.
