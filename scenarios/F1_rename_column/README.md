# F1: rename a column in the DCM contract

**Owner:** DCM. **Caught by:** DCM plan (in-place rename) and the plan guard (drop and add).
**Never deployed.**

## What it changes

`RAW.CUSTOMERS.CUSTOMER_SEGMENT` becomes `SEGMENT`, which dbt's `stg_customers` and the
`accepted_values` source test still reference. Two ways to write that in `02_landing.sql`:

| Variant | Patch | What DCM does |
|---|---|---|
| Rename the column where it stands | `change.patch` | Plan **fails**: `Unsupported feature 'CREATE OR ALTER TABLE column add before end of column list'` |
| Remove it and append `SEGMENT` at the end | `change_drop_add.patch` | Plan **succeeds**: `added SEGMENT`, `removed CUSTOMER_SEGMENT`, reported as "0 to drop" |

The second variant is the dangerous one: DCM would deploy it, every segment value would be lost,
and dbt would break on the next run. `scripts/dcm_plan_guard.py` blocks it:

```text
[BLOCK] DROP_COLUMN: column CUSTOMER_SEGMENT removed from DBT_PROJECT_EXAMPLE_DEV.RAW.CUSTOMERS (data in it is lost)
dcm_plan_guard: BLOCKED (1 destructive change(s)).
```

## Run it

```bash
S=F1 make scenario-run      # plans both variants, expects both failures, saves evidence
S=F1 make scenario-revert   # restores the definition, expects "No changes detected"
```

## The safe way to rename

Expand, adopt, contract, as Steps 3 and 4 do for `LOYALTY_TIER`:

1. DCM release A adds `SEGMENT` at the end (nullable); the loader writes both columns.
2. dbt switches to `SEGMENT`; both runtimes build green.
3. DCM release B removes `CUSTOMER_SEGMENT` after review, explicitly allowed:
   `GUARD_ALLOW='COLUMN:*.RAW.CUSTOMERS.CUSTOMER_SEGMENT' CONFIRM=yes scripts/demo.sh dcm-deploy r-contract-segment`.

Evidence: `evidence/T6_F1_rename_column_plan_inplace_rename.txt`,
`evidence/T6_F1_rename_column_plan_drop_add_rename.txt`, guard fixture
`scripts/tests/fixtures/plan_f1_rename_drop_add.json`.
