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
| Connections | `connections.yml` | OIDC claims + `CI`, `PROD`, `PROD_PLAN` connection checks pass | pending | |
| Initial PROD deploy | `deploy.yml` (`workflow_dispatch`, `PROD` reviewer) | DCM deploy + `post_deploy` tag masking + dbt deploy/build + `SERVE` + validation pass | pending | |
| F1 | Rename column (`CUSTOMER_SEGMENT` -> `SEGMENT`) | `prod-plan` red (DCM rejects in-place / guard blocks drop + add) | pending | |
| F2 | Incompatible type (`PURCHASE_AMOUNT` -> `VARCHAR(20)`) | `prod-plan` red (plan fails) | pending | |
| F3 | dbt reads missing column (`preferred_channel`) | `ci-env` red at dbt build | pending | |
| F4 | Bad batch in CI fixtures | `ci-env` red at `dcm test` before dbt runs | pending | |
| F5 | `PROMO_CODE` expand -> adopt on incremental fact | F5a green; F5b red (`on_schema_change: fail`), green with `dbt-full-refresh` | pending | |
| F6 | Widen `CUSTOMER_REGION_FILTER` row access policy | `prod-plan`: 1 ALTER; `ci-env` green; `STEWARD` widens 191 -> 302 rows | pending | |
| Drift | Manual `ALTER` on PROD + repair | `drift.yml` (`PROD_PLAN`) red + issue; repaired by `deploy.yml` | pending | |
