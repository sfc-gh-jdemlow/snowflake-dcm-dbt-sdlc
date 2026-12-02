# Runtime matrix: dbt v2 and dbt v1 on the same project

dbt v2 is what the Snowflake docs call dbt Fusion; this document uses dbt v1 / dbt v2.

The dbt project object `DBT_PROJECT_EXAMPLE_<ENV>.DBT_PROJECTS.DBT_PROJECT_EXAMPLE` is pinned to
**dbt v2 `2.0.0`**. Every dbt v1 result below comes from the **same object and the same files**,
run once with `snow dbt execute --dbt-version 1.12.3 --no-writeback` (SQL:
`EXECUTE DBT PROJECT … DBT_VERSION = '1.12.3' WRITEBACK = FALSE`), which changes neither the pin
nor the live version's artifacts.

Durations are end to end for `EXECUTE DBT PROJECT` (from `DBT_PROJECT_EXECUTION_HISTORY`), so they
include runtime startup; this project is tiny, so durations say nothing about performance at scale.

## Project health (full reference architecture)

| Check | dbt v2 2.0.0 (pinned) | dbt v1 1.12.3 (one-run override) |
|---|---|---|
| Deploy-time compile (`AUTO_COMPILE`) | Passed; object pinned to `2.0.0` | n/a (deploy compiles with the pinned runtime) |
| Full `build` (views, seed, incremental merge marts, `dynamic_table`, contracted reporting tables, unit tests, data tests) | Passed cleanly in 29.9 s (0 warnings) | `PASS=49 WARN=0 ERROR=0` |
| `dbt/selectors.yml` (`incremental_models`, `dynamic_tables`, `reporting_tables`) | Enforces strict single-key `definition:` schema (`indirect_selection` inside each `union` item) | Accepts the same syntax cleanly |
| `dbt/env.yml` SQL-in-YAML (`DBT_PREFIX`, `DBT_CALLING_WH`, `DBT_RUN_DATE`) | Resolved cleanly before run | Resolved cleanly before run |
| Unit tests (source input, seed input, `is_incremental` override) | Passed before each model | Passed before each model |
| Enforced model contracts (`REPORTING.rpt_*`, `+transient: false`, `+copy_grants`, `+copy_tags`) | Enforced and built | Enforced and built |
| `persist_docs` and `store_failures` | Worked (39 `DBT_TEST_AUDIT` tables, 0 failing rows) | Worked |
| `docs generate` | Failed in Snowflake without external access (`Failed to load duckdb driver`) | `docs generate --static` succeeds (`static_index.html` in run archive) |
| Snowsight dbt project details page (DAG, descriptions, `__overview__`) | Available; reflects deployed live version | Same object |

What this means for the demo:

- The same files pass on both runtimes with zero warnings because they use only syntax both
  accept: `+` config prefixes, `data_tests:` with `arguments:`, `meta`, `freshness`, and
  `loaded_at_field` under `config:`, strict `selectors.yml` items, and no external packages.
- Documentation comes from the Snowsight project page on both runtimes; the classic static site
  is produced with the dbt v1 override (`scripts/demo.sh dbt-docs`).

## Failure scenarios (F3 and F4)

| Scenario | Check | dbt v2 2.0.0 (pinned) | dbt v1 1.12.3 (one-run override) |
|---|---|---|---|
| F3 dbt ahead of DCM | `compile --select stg_customers+` | exit 0 (missing column not caught at compile) | exit 0 |
| F3 | `build --select stg_customers+` | exit 1: fails at build | exit 1 |
| F3 recovery | `dbt retry` after redeploy | Fails: redeploy clears live `run_results.json` | n/a |
| F3 recovery | `SYSTEM$DBT_GET_LAST_FAILED_RUN_TARGET` + `1+result:fail+ result:error+ result:skipped` | Reruns errored + skipped nodes cleanly (`scripts/demo.sh dbt-recover`) | n/a |
| F4 bad data batch | `snow dcm test` at the source | Caught before dbt runs (`CUSTOMER_ID_UNIQUE` + `LOYALTY_TIER_ACCEPTED_VALUES` fail) | n/a |
| F4 | `build` | Fails on the same two data tests downstream | Fails on the same two data tests downstream |
