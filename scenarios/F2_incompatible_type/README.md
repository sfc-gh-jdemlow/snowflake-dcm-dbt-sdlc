# F2: incompatible column type change in the DCM contract

**Owner:** DCM. **Caught by:** DCM plan (Snowflake `CREATE OR ALTER` rules). **Never deployed.**

## What it changes

`change.patch` changes `RAW.TICKET_SALES.PURCHASE_AMOUNT` from `NUMBER(12,2)` to `VARCHAR(20)`.
dbt sums this column, so a text type would break every revenue number downstream.

## What happens

The plan fails before anything is deployed:

```text
002108: Error during DCM PLAN of DCM Project ..._DEV:
Execution failed ... in file sources/definitions/02_landing.sql on line 44 at position 0:
SQL compilation error: cannot change column PURCHASE_AMOUNT from type NUMBER(12,2) to VARCHAR(20)
```

`DEFINE TABLE` runs as `CREATE OR ALTER TABLE`, which can widen compatible types
(`NUMBER(12,2)` to `NUMBER(15,2)`, `VARCHAR(20)` to `VARCHAR(50)`) but not change a type's kind.
Because the plan already refuses, no deploy attempt is needed to show the failure.

## Run it

```bash
S=F2 make scenario-run      # expects "cannot change column" from snow dcm plan
S=F2 make scenario-revert   # restores the definition, expects "No changes detected"
```

## The safe way to change a type

Add a new column with the new type (for example `PURCHASE_AMOUNT_TEXT`) at the end, backfill it
outside DCM, move dbt to it, then remove the old column in a later reviewed release, the same
expand, adopt, contract sequence F1 describes.

Evidence: `evidence/T6_F2_incompatible_type_plan_type_change.txt`.
