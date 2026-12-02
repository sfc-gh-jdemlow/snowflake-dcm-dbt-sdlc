# Failure scenarios: which gate stops each break

Each scenario is a deliberate break. Two questions for each: which gate stops it, and how early. The local runs (DEV, `scripts/demo.sh scenario-*`) were measured on 2026-11-24. The pipeline runs replay the same breaks as pull requests against CI and PROD, and their links go in `docs/RESULTS.md`.

| ID | Break | First gate that stops it | Local result (DEV, measured) | Pipeline result |
| --- | --- | --- | --- | --- |
| F1 | Rename `CUSTOMER_SEGMENT` to `SEGMENT` in the DCM contract | `prod-plan`: DCM rejects the in-place rename; the plan guard blocks the drop + add version | in place: plan fails (`column add before end of column list`); drop + add: plan succeeds with "0 to drop", guard `BLOCKED (1 destructive)` | pending: PR F1 (`prod-plan` and `ci-env` red, never merged) |
| F2 | `PURCHASE_AMOUNT` from `NUMBER(12,2)` to `VARCHAR(20)` | `prod-plan`: DCM plan fails | plan fails: `cannot change column PURCHASE_AMOUNT from type NUMBER(12,2) to VARCHAR(20)` | pending: PR F2 (red, never merged) |
| F3 | dbt selects `preferred_channel`, which DCM does not define | `ci-env` at dbt build (compile passes) | compile exit 0 on both runtimes; build exit 1 (1 error, 16 skipped); recovered with `result:error+ result:skipped` (17 of 17) | pending: PR F3 (`ci-env` red at the dbt build) |
| F4 | Bad batch: duplicate `CUSTOMER_ID`, tier `DIAMOND` | `ci-env` at `dcm test`, before dbt runs | `dcm test`: 4 passed, 2 failed; dbt build on both runtimes also fails on the same two tests | pending: PR F4 puts `bad` in `data/ci_batches.txt` (`ci-env` red at `dcm test`) |
| F5 | `PROMO_CODE` through DCM (expand), then dbt (adopt), without a full refresh | `ci-env` at the dbt build of the adopt PR (`on_schema_change: fail`) | reproduced in DEV (and previously via `DISCOUNT_AMOUNT`) | pending: PR F5a (green) then F5b (red, then green with `dbt-full-refresh`) |
| F6 | Widen `CUSTOMER_REGION_FILTER` row access policy by one line (`CO, UT` -> `CO, UT, CA, WA`) | None (safe single-ALTER governance change) | single ALTER on `ROW_ACCESS_POLICY`, `verify-roles` shows `STEWARD` widened 191 -> 302 rows with masked PII | pending: PR F6 (`prod-plan`: 1 ALTER, `ci-env` green) |
| Drift | Manual `ALTER` on a PROD object | `drift.yml` (`PROD_PLAN` nightly plan is not empty) | n/a | pending: drift run red + issue, fixed by re-running Deploy PROD |

## F1 and F2: DCM plan-time checks

- **F1.** `CREATE OR ALTER` rejects an in-place column rename (`column add before end of column list`).
  - The drop-and-add version plans without error and reports `0 to drop`, because a removed column is part of an ALTER of the table, not a DROP.
  - The official deploy action's drop detection (top-level DROPs of databases, schemas, tables, stages) would let it through.
  - `scripts/dcm_plan_guard.py` reports the removed column and blocks it.
- **F2.** `dcm plan` rejects the incompatible type change. Nothing reaches deploy.

Details: `scenarios/F1_rename_column/README.md`, `scenarios/F2_incompatible_type/README.md`. Public run links are recorded in `docs/RESULTS.md`.

## F3: dbt ahead of DCM

Compile exits 0 on both runtimes, so the missing column is caught only at build. In the pipeline that is the `ci-env` dbt build, long before PROD.

The recovery needed the state-based rerun (`result:error+ result:skipped`), not `dbt retry`. Redeploying the object clears the live run results that `dbt retry` reads. Details: `scenarios/F3_dbt_ahead_of_dcm/README.md`.

## F4: bad data batch

`dcm test` catches both problems at the source, before dbt runs. dbt catches them again downstream, on both runtimes.

- **In the pipeline:** a pull request that adds the bad batch to `data/ci_batches.txt` turns `ci-env` red at `dcm test`.
- **In PROD:** `load.yml` runs `dcm test` before `dbt build`, so a bad batch stops before the marts.

Details: `scenarios/F4_bad_data_batch/README.md`.

## F5: incremental schema change

The contract change is safe; the plan guard allows an added column. The failure is in dbt: `fct_ticket_sales` is incremental with `on_schema_change: fail`, so it stops when the selected columns no longer match the existing table.

The fix is a reviewed full refresh. The `dbt-full-refresh` label applies it in CI and in the PROD deploy of the merged pull request. Details: `scenarios/F5_incremental_schema_change/README.md`.

## Drift

A manual change to a DCM-managed PROD object makes the nightly plan of `main` non-empty. `drift.yml` opens an issue and fails. Re-running Deploy PROD (`workflow_dispatch`) restores the definitions. Grants added outside DCM are not visible to the plan (see `docs/SDLC.md`, Drift).
