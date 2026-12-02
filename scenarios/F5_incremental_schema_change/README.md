# F5: an upstream column reaches an incremental model

**Break.** DCM adds `PROMO_CODE` to the end of `RAW.TICKET_SALES` (following the same pattern previously used for `DISCOUNT_AMOUNT`). That is an expand, and the plan guard allows it. dbt then selects the column in `stg_ticket_sales` and `fct_ticket_sales`. `fct_ticket_sales` is incremental with `on_schema_change: fail`.

**Expected gate.** In the pipeline the change is two pull requests, following expand -> adopt:

| PR | Change | Expected checks |
| --- | --- | --- |
| F5a (expand) | `change_dcm.patch`, DCM only | prod-plan: one ALTER TABLE (column added); ci-env green (full dbt build, nothing reads the column yet) |
| F5b (adopt) | `change_dbt.patch`, dbt only | ci-env **red** at the dbt build: the incremental model's target table lacks the new column, and `on_schema_change: fail` stops the run |

**Fix.** Add the `dbt-full-refresh` label to F5b. CI then runs the build with `--full-refresh`, and the PROD deploy of the merged PR does the same. An incremental model rebuilt from scratch reads all of RAW again, which matters for large tables. In a real project, select only the affected models and schedule the rebuild.

**Locally (DEV).** Run `CONFIRM=yes S=F5 scripts/demo.sh scenario-apply`, then `scenario-run`, then `scenario-revert`. The DCM column stays after revert, because removing a column is a contract change that the guard blocks.

Evidence: the F5a and F5b pull request checks and run links in `docs/RESULTS.md`.
