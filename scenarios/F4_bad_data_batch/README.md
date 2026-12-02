# F4: bad data batch

**Change:** `data/bad/customers.csv` is loaded into `RAW.CUSTOMERS`. It has one duplicate `CUSTOMER_ID` and one `LOYALTY_TIER = DIAMOND`. This is a data load only, with no DCM or dbt deploy.

**Run (measured on DEV, 2026-11-24):**

| Stage | Result |
|---|---|
| `snow dcm test` at the source | 4 passed, 2 failed. `CUSTOMER_ID_UNIQUE` (DUPLICATE_COUNT = 1) and `LOYALTY_TIER_ACCEPTED_VALUES` (INVALID_LOYALTY_TIER_COUNT = 1) |
| dbt 2.0.0 `build` | exit 1. 2 errors, 16 skipped, 26 success (44 total) |
| dbt 1.12.3 `build` (one-run override) | exit 1. `PASS=25 WARN=0 ERROR=2 SKIP=17 TOTAL=44` |

Both dbt runtimes fail on the same two tests: the unique test on `customer_id` and the accepted-values test on `loyalty_tier`. Failing rows are stored in `DBT_TEST_AUDIT` (`store_failures`).

**Who catches it:** DCM at the source (`dcm test`, before dbt runs), and dbt tests downstream. The source check is cheaper and earlier.

**Recovery (measured):** `scenario.sh revert` reloads `batch_2` (the clean batch) through `load_batch.sql`. Then `dcm test` passes and `dbt build` on v2 finishes with all tests green.

Evidence: `evidence/T6_F4_*`.
