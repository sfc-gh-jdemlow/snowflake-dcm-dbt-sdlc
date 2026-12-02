# F3: dbt ahead of DCM

**Change:** `dbt/models/staging/stg_customers.sql` selects `preferred_channel`. The DCM contract for `RAW.CUSTOMERS` has no such column, so DCM is not involved. Only the dbt object is redeployed.

**Run (measured on DEV, 2026-11-24):**

| Runtime | `compile --select stg_customers+` | `build --select stg_customers+` |
|---|---|---|
| dbt 2.0.0 (pinned) | exit 0, no error | exit 1: 1 error, 16 skipped |
| dbt 1.12.3 (one-run override) | exit 0 | exit 1 |

The missing column is caught at build, not compile, on both runtimes. Compile does not check columns against the live table.

**Recovery (measured):**

1. `scenario.sh revert` restores the deployed `stg_customers.sql` and redeploys the object.
2. `dbt retry` does not work here. It reports `No failed nodes found in run_results.json`, because redeploying the object clears the live run results.
3. `scripts/demo.sh dbt-recover` imports the failed build's artifacts with `SYSTEM$LOCATE_DBT_ARTIFACTS(<query_id>) AS 'state'` and runs `build --state ./imports/state/target --select result:error+ result:skipped`.
4. Result: 17 of 17 success.

`result:error+` alone reran only the unit test that errored. A unit test has no children, so the 16 skipped models were not included. Adding `result:skipped` fixed it.

**Who catches it:** dbt, at build. DCM is not involved, because the change never reaches DCM.

**Ordering:** `dbt-recover` picks the newest failed dbt v2 build. Run `revert` right after `run`, before any other failing build (for example F4), or the recovery will use the wrong run.

**Fix in practice:** DCM adds the column first (the expand step), then dbt adopts it. See F1 and the schema-change flow.

Evidence: `evidence/T6_F3_*`.
