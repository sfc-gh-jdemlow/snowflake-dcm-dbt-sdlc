# DCM Projects + dbt Projects on Snowflake: a working SDLC

> **Legal Notice — Demonstration Only (Not a Snowflake Product):** This repository is a demonstration and reference architecture only. It is **not** an official Snowflake product or service, is **not** officially developed, maintained, or supported by Snowflake Inc., and is **not** covered by Snowflake Support or any Snowflake service-level agreement (SLA). It is provided **"AS IS"** without warranty of any kind, express or implied (see [LICENSE](LICENSE) and [NOTICE](NOTICE)). Several Snowflake features demonstrated here are in Preview and may change without notice — use at your own risk.
>
> All data in `data/` is synthetic (RFC 2606 domains, fictional `555-01xx` phone numbers). Running this demo incurs Snowflake compute and storage credits, enables a daily scheduled 5-task DAG (`CHECK_SOURCE_FRESHNESS`) in `PROD`, and runs a nightly `drift.yml` workflow once repository variables are configured. Tear down with `CONFIRM=yes scripts/demo.sh teardown` when finished.

A ski-resort ticketing pipeline showing how two Snowflake-native tools share one software lifecycle:

- **DCM Projects** owns the platform: databases, 8 managed-access schemas, warehouses, the `RAW` landing contract, masking policies, row access policies, tags, data-quality expectations (DMFs), inherited grants, roles, the `SERVE` consumption layer (`DAILY_REVENUE` Dynamic Table, `CUSTOMER_DIRECTORY` View, `TICKET_SALES_ANALYTICS` Semantic View, `REVENUE_APP` Streamlit app), and the 5-task orchestration DAG.
- **dbt Projects on Snowflake** owns the transformations: staging views, identity-preserving incremental merge marts (`dim_customers`, `fct_ticket_sales`), a dbt-managed Dynamic Table (`agg_daily_ticket_sales`), contracted reporting tables (`+transient: false`, `+copy_grants`, `+copy_tags`), unit tests, and data tests. Pinned to dbt v2 (`2.0.0`) and cross-checked on dbt v1 (`1.12.3`).
- **Loading belongs to neither tool.** `COPY INTO` (`sql/load/load_batch.sql`) stands in for Snowpipe, Openflow, or an ELT tool.

See [ARCHITECTURE.md](ARCHITECTURE.md) for all 5 architecture visuals (platform, animated SDLC & role-governance GIFs, 5-task DAG, F1–F6 gate map) plus Mermaid diagrams.

![DCM Projects + dbt Projects on Snowflake End-to-End Architecture](docs/assets/01_architecture.png)

Every change reaches production through a pull request, a dry-run `PLAN` of PROD that cannot deploy, an integration run in CI, code-owner review, and a reviewer-gated `PROD` GitHub Environment deploy executed by a dedicated OIDC service user. No human holds the PROD deployer role, and no credentials are stored in GitHub Secrets.

![Zero-Secret SDLC and CI/CD Promotion Flow](docs/assets/02_sdlc_flow.gif)

### 3-Layer Composable Semantic Views, LOD & Retiring dbt MetricFlow

`dbt/models/semantic/` builds a 3-layer **Composable Semantic View** hierarchy directly inside the **Snowsight dbt Project DAG** (via offline vendored `Snowflake-Labs/dbt_semantic_view` — zero EAI needed on both dbt v2 `2.0.0` and dbt v1 `1.12.3`), while DCM owns the `SERVE` managed-access schema and grants `INHERITED SELECT ON ALL SEMANTIC VIEWS` to `MARTS_READ`. Validated against late-binding breaks by `dbt/tests/assert_semantic_views_reconcile.sql` and `sql/validation/06_semantic_views_checks.sql`. See [`docs/MIGRATING_FROM_METRICFLOW.md`](docs/MIGRATING_FROM_METRICFLOW.md) and [`examples/metricflow_legacy/ski_resort_metricflow.yml`](examples/metricflow_legacy/ski_resort_metricflow.yml) for the side-by-side dbt MetricFlow retirement guide.

![3-Layer Composable Semantic Views, Perspectives and LOD Metrics](docs/assets/06_composable_semantic_views.png)

```
 developer (laptop or Workspaces)        GitHub                                       Snowflake
 ────────────────────────────────        ──────                                       ─────────
 feature branch, scripts/demo.sh  ──────────────────────────────────────────────────► DEV   developers (_DCM_DEPLOYER_DEV)
        │ pull request
        ▼
                                  pr.yml ─ static     tests · lint · secrets · leaks (no Snowflake; runs on forks)
                                         ├ prod-plan  env CI, PLAN-only role ───────► PROD  snow dcm plan (dry run) → PR comment
                                         └ ci-env     env CI, one PR at a time ─────► CI    DCM plan → guard → deploy + post_deploy
                                                                                            → load → dcm test → dbt deploy → Slim CI → validate
        │ CODEOWNERS review + merge to main
        ▼
                                  deploy.yml (env PROD, required reviewer) ─────────► PROD  DCM plan → guard → deploy + post_deploy
                                                                                            → dcm test → dbt deploy → dbt build → validate
                                  drift.yml  (env PROD_PLAN, nightly PLAN only) ────► PROD  any change = drift → GitHub issue
                                  load.yml   (env PROD, manual batch load), connections.yml (OIDC claims + target connection matrix)
```

## Prerequisites and feature status

- **Snowflake account** with `ACCOUNTADMIN` access for one-time bootstrap (`setup/00_bootstrap.sql`, `setup/01_ci_identities.sql`).
- **Snowflake CLI (`snow`) `>= 3.28`** (CI pins `3.34.0`).
- **DCM Projects** (GA); **reusable DCM GitHub Actions** (`snowflakedb/snowflake-actions/dcm/*`) are in **Preview**.
- **Governance & consumer primitives**: `ATTACH MASKING POLICY`, `ATTACH ROW ACCESS POLICY`, column-level `ATTACH TAG`, `DEFINE SEMANTIC VIEW`, and `DEFINE STREAMLIT` (`RUNTIME_NAME = 'SYSTEM$WAREHOUSE_RUNTIME'` via `asset://`) are in **Preview**. Tag-based masking (`ALTER TAG ... SET MASKING POLICY`) runs in `dcm/post_deploy/01_tag_masking.sql` via `post-scripts-path`.
- **Inherited grants**: `setup/00_bootstrap.sql` enables `ALTER ACCOUNT SET FEATURE_RBAC_INHERITED_GRANTS = 'ENABLED'` (one-time, account-wide) and grants `MANAGE GRANTS ON ACCOUNT` to the deployer roles (matching Snowflake's official DCM quickstarts). **Privilege trade-off:** `MANAGE GRANTS ON ACCOUNT` is broad; in `PROD`, `_DCM_DEPLOYER_PROD` is granted exclusively to `SVC_<prefix>_PROD` (never to a human or `SYSADMIN`) and gated behind the `PROD` GitHub Environment required reviewer.
- **dbt Projects on Snowflake**: pinned to `2.0.0` (dbt Fusion) with compatibility runs on `1.12.3`.

## Environments and identities

| | DEV | CI | PROD | PROD_PLAN (drift) |
| --- | --- | --- | --- | --- |
| GitHub Environment | n/a (local) | `CI` (any branch) | `PROD` (`main` only, required reviewer) | `PROD_PLAN` (`main` only, no reviewer) |
| DCM project | `<prefix>_ADMIN.DCM.<prefix>_DEV` | `…_CI` | `…_PROD` | plans `…_PROD` only |
| Owner / active role | `_DCM_DEPLOYER_DEV` | `_DCM_DEPLOYER_CI` (+ `_DCM_PLANNER_PROD`) | `_DCM_DEPLOYER_PROD` | `_DCM_PLANNER_PROD` |
| Service user (OIDC) | developer (`-c`) | `SVC_<prefix>_CI` (`:environment:CI`) | `SVC_<prefix>_PROD` (`:environment:PROD`) | `SVC_<prefix>_PLANNER` (`:environment:PROD_PLAN`) |
| Changed by | `scripts/demo.sh` | `pr.yml` | `deploy.yml`, `load.yml` | `drift.yml` (read-only) |
| Functional roles | all 5 (incl. `STEWARD`, `PII_READER`) | all 5 (synthetic data) | 4 (**no `PII_READER`**) | none |
| Scheduled dbt build | `SUSPENDED` | `SUSPENDED` | `STARTED` (daily 06:00 UTC) | n/a |
| Time Travel | 1 day | 1 day | 7 days | n/a |

- **OIDC only, GitHub runners only:** each service user has a user-level network policy (`SNOWFLAKE.NETWORK_SECURITY.GITHUBACTIONS_GLOBAL`) and authentication policy (`WORKLOAD_IDENTITY` from GitHub Actions only). Account-level policies are untouched.
- **Role-based data verification:** `scripts/demo.sh verify-roles` compares `PII_READER` (clear text, all rows), `TRANSFORMER` (masked PII, all rows), `STEWARD` (masked PII, Mountain West `CO`/`UT` rows via `CUSTOMER_REGION_FILTER`), and `ANALYST` (`MARTS`/`REPORTING` only, no `RAW` access).

## Customize for your account

Before running locally or enabling CI in a fork:

1. **Local config:** copy `config/demo.env.example` to `config/demo.env` (gitignored) and set `SNOW_CONNECTION`, `SNOWFLAKE_ACCOUNT` (`<ORG>-<ACCOUNT>`), and `EXPECTED_ACCOUNT_LOCATOR`. `scripts/demo.sh` renders a working copy of `dcm/manifest.yml` into `build/dcm/` so the committed placeholder stays untouched.
2. **GitHub repository variables** (*Settings -> Secrets and variables -> Actions -> Variables*):
   - `SNOWFLAKE_ACCOUNT` = `<ORG>-<ACCOUNT>` (workflows rewrite `dcm/manifest.yml` in the runner via `scripts/ci/set_account.sh`; unconfigured forks skip Snowflake jobs cleanly).
   - `EXPECTED_ACCOUNT_LOCATOR` = `<YOUR_ACCOUNT_LOCATOR>` (checked by `scripts/preflight.sh`).
3. **GitHub Environments** (*Settings -> Environments*):
   - `CI` — no deployment branch restriction needed.
   - `PROD` — restrict to `main` branch and add **Required reviewers**.
   - `PROD_PLAN` — restrict to `main` branch, no required reviewers (so nightly drift runs unattended).
4. **Branch ruleset on `main`:** require pull requests, require status checks (`static`, `prod-plan`, `ci-env`), require CODEOWNERS review, block force pushes.
5. **`.github/CODEOWNERS`:** replace `@sfc-gh-jdemlow` with your handle or team names.
6. **GitHub labels:** create `allow-destructive`, `dbt-full-refresh`, and `drift`.
7. **Snowflake bootstrap & OIDC identities:**

   ```bash
   CONFIRM=yes scripts/demo.sh bootstrap
   # Trigger .github/workflows/connections.yml once to print the exact OIDC subject prefix
   # (repositories created after 2026-07-15 embed immutable owner/repo IDs in the subject).
   CONFIRM=yes scripts/demo.sh ci-identities 'repo:<owner>@<owner_id>/<repo>@<repo_id>'
   ```

8. **Verify & deploy:** re-run `connections.yml` to verify `CI`, `PROD`, and `PROD_PLAN` OIDC logins, then run `deploy.yml` (`workflow_dispatch`, approve `PROD`) for the initial PROD deploy.

## Contributing a change

1. Branch from `main` and change `dcm/` or `dbt/`, not both. A contract change ships DCM first: **expand -> adopt -> contract**.
2. Test in DEV:

   ```bash
   scripts/demo.sh dcm-plan
   CONFIRM=yes scripts/demo.sh dcm-deploy my-change
   scripts/demo.sh load-fixtures && scripts/demo.sh dcm-test
   scripts/demo.sh dbt-deploy && scripts/demo.sh dbt build
   scripts/demo.sh validate && scripts/demo.sh verify-roles
   ```

3. Run `make check` (`unittest` + `pre-commit run --all-files`, including `leak_scan.sh`), then open a pull request.
4. Review the **DCM plan for PROD** PR comment, wait for `static`, `prod-plan`, and `ci-env`, get CODEOWNERS approval, and squash-merge.
5. Approve the `PROD` GitHub Environment deployment in `deploy.yml`.

## Repository map

| Path | What it is |
| --- | --- |
| `ARCHITECTURE.md` | Full ASCII diagrams: data/governance flow, 5-task DAG, CI/CD promotion, day-1 bootstrap |
| `dcm/` | DCM project: `manifest.yml` (`DEV`, `CI`, `PROD`, `assets`), `sources/definitions/01–07`, `sources/macros/`, `post_deploy/01_tag_masking.sql`, `streamlit/revenue_app/`, `guard_allow.txt` |
| `dbt/` | dbt project: `dbt_projects_profiles.yml`, `env.yml` (SQL-in-YAML), `selectors.yml`, macros, models (views, incremental marts, Dynamic Table, contracted reporting tables), tests, seed |
| `.github/` | workflows (`pr`, `deploy`, `drift`, `load`, `connections`), `CODEOWNERS`, PR template, Dependabot |
| `scripts/` | `demo.sh`, `preflight.sh`, `dcm_plan_guard.py` + unit tests, `sanitize.py`, `ci/` helpers |
| `setup/` | `00_bootstrap.sql`, `01_ci_identities.sql`, `98_break_glass.sql`, `99_teardown_bootstrap.sql` |
| `sql/` | `load/load_batch.sql` and `validation/01–05` (PASS / WARN / SKIP / FAIL) |
| `data/` | deterministic synthetic batches, `generate_data.py`, `CHECKSUMS.sha256`, `ci_batches.txt` |
| `scenarios/` | `F1–F6`: deliberate breaks and 1-line row-access-policy change walkthrough |
| `docs/` | [SDLC](docs/SDLC.md), [responsibility matrix](docs/RESPONSIBILITY_MATRIX.md), [failure scenarios](docs/FAILURE_SCENARIOS.md), [runtime matrix](docs/RUNTIME_MATRIX.md), [results](docs/RESULTS.md) |

Teardown runs `CONFIRM=yes scripts/demo.sh teardown`, which unsets tag-based masking, runs a recorded break-glass grant, purges and drops all three DCM projects, and removes bootstrap objects.

## Legal Notice

This repository is provided solely as a demonstration and educational reference example. It is **not** a product or service developed, offered, or maintained by Snowflake Inc., and it is **not** supported by Snowflake Support or subject to any Snowflake customer agreement or SLA. All code, SQL, workflows, and documentation are licensed under the [Apache License 2.0](LICENSE) and provided **"AS IS"**, without warranty or condition of any kind, either express or implied. See [NOTICE](NOTICE) for full details.
