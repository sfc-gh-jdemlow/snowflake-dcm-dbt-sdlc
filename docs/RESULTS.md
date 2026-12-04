# Results

Evidence that the DCM + dbt Projects on Snowflake SDLC works end to end across DEV, CI, PROD, and PROD_PLAN.

## Measured DEV verification (full reference architecture)

Measured on Snowflake CLI `3.34.0`, dbt v2 (`2.0.0`, pinned) and dbt v1 (`1.12.3`, one-run compat override):

| Check | Measured result |
| --- | --- |
| Phase 1 DCM deploy (`initial_deployment=true`) | 19 entities (11 CREATE, 8 ALTER, 0 DROP); 4 `ON FUTURE` -> `INHERITED` swaps verified as `GRANT_REPLACED`; `post_deploy/01_tag_masking.sql` applied |
| Fixture load (`batch_1` + `batch_2`) & `snow dcm test` | 540 `RAW.CUSTOMERS`, 8,000 `RAW.TICKET_SALES` (`$5,361,223.00`); `dcm test` **7/7 PASS** (6 `RAW` DMFs + `SERVE.DAILY_REVENUE` `NO_NULL_SEGMENTS`) |
| dbt v2 (`2.0.0`) `build --full-refresh` | Passed in 29.9s (0 warnings): staging views, seed, incremental merge marts (`dim_customers`, `fct_ticket_sales`), `agg_daily_ticket_sales` Dynamic Table, contracted reporting tables |
| dbt v1 (`1.12.3`) compat `build` (same object) | **PASS=49 WARN=0 ERROR=0** |
| Phase 2 DCM deploy (`initial_deployment=false`) | 12 entities (4 CREATE: `SERVE.DAILY_REVENUE`, `SERVE.CUSTOMER_DIRECTORY`, `SERVE.TICKET_SALES_ANALYTICS`, `SERVE.REVENUE_APP`; 8 ALTER: `DATA_DOMAIN` tags + downstream `CUSTOMER_REGION_FILTER` on dbt marts + grants + task refresh) |
| Full validation (`sql/validation/01–05`) | **50/50 PASS** (0 WARN, 0 SKIP, 0 FAIL): 8/8 managed-access schemas, inherited grants on `TABLE`/`VIEW`/`DYNAMIC_TABLE`, `SEMANTIC_VIEW` revenue `$5,361,223.00` matches `RAW` to the penny |
| Role-based access (`verify-roles`, secondary roles OFF) | `PII_READER`: 540/540 clear text · `TRANSFORMER`: 540 masked · `STEWARD`: 191 RAW / 899 SERVE rows (`CO,UT`, masked) · `ANALYST`: 3,792 SERVE rows across 10 states, `RAW` refused |
| Zero-drift re-plan (`scripts/demo.sh dcm-plan`) | `No changes detected` (`0 entities change`) |
| Scenario F6 (1-line RAP widen + revert) | Single `ALTER ROW_ACCESS_POLICY`; `STEWARD` widened 191 -> 302 RAW rows and 899 -> 1,801 SERVE rows (emails masked), then reverted cleanly to 0 drift |

## Public pipeline replay (GitHub Environments: `CI`, `PROD`, `PROD_PLAN`)

| Scenario | Pull request / workflow | Expected | Result | Links |
| --- | --- | --- | --- | --- |
| Connections | `connections.yml` | OIDC claims + `parse-manifest` + `CI`, `PROD` (reviewer-gated), `PROD_PLAN` connection checks pass | **PASS (7/7)** | [run 46957727754](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/actions/runs/46957727754) |
| Initial PROD deploy | `deploy.yml` (`PROD` reviewer) | DCM deploy + `post_deploy` tag masking + dbt deploy/build + `SERVE` + validation pass | **PASS** | [run 47440712168](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/actions/runs/47440712168) |
| Drift check | `drift.yml` (`PROD_PLAN`, unattended) | `snow dcm plan main` vs PROD returns `SUCCESSFUL` with `0 entities change` | **PASS (0 drift)** | [run 47441322404](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/actions/runs/47441322404) |
| F1 | Rename column (`CUSTOMER_SEGMENT` -> `SEGMENT` drop + add) | `prod-plan` & `ci-env` red (`dcm_plan_guard.py` blocks `DROP_COLUMN`) | **Caught (red)** | [PR #3](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/pull/3) · [run 47443133780](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/actions/runs/47443133780) |
| F2 | Incompatible type (`PURCHASE_AMOUNT` -> `VARCHAR(20)`) | `prod-plan` red (DCM `PLAN` rejects type change) | **Caught (red)** | [PR #4](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/pull/4) · [run 47443147681](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/actions/runs/47443147681) |
| F3 | dbt reads missing column (`preferred_channel`) | `prod-plan` green; `ci-env` red at `dbt build` | **Caught (red)** | [PR #7](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/pull/7) · [run 47444007235](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/actions/runs/47444007235) |
| F4 | Bad batch (`data/bad/customers.csv`) in CI fixtures | `prod-plan` green; `ci-env` red at `snow dcm test` before dbt runs | **Caught (red)** | [PR #6](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/pull/6) · [run 47443174140](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/actions/runs/47443174140) |
| F5a | Expand `RAW.TICKET_SALES` with nullable `PROMO_CODE` | `static`, `prod-plan`, and `ci-env` green | **PASS** | [PR #8](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/pull/8) · [run 47444499084](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/actions/runs/47444499084) |
| F5b | Adopt `PROMO_CODE` on incremental `fct_ticket_sales` (`on_schema_change: fail`) | Red without label; green with `dbt-full-refresh` label + post-dbt DCM re-attach | **Red -> Green** | [PR #9](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/pull/9) · [fail 47445522610](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/actions/runs/47445522610) · [pass 47446068401](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/actions/runs/47446068401) |
| F6 | Widen `CUSTOMER_REGION_FILTER` (`CO, UT` -> `CO, UT, CA, WA`) | `prod-plan`: 1 `ALTER ROW_ACCESS_POLICY`; `ci-env` green (`STEWARD` widened, PII still masked) | **PASS** | [PR #2](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/pull/2) · [run 47441961923](https://github.com/sfc-gh-jdemlow/snowflake-dcm-dbt-sdlc/actions/runs/47441961923) |
