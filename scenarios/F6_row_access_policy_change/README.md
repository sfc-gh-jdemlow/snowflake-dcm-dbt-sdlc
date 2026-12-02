# F6: widen a row access policy in one line

Mirrors the "Change It and Redeploy" walkthrough from the Snowflake DCM governance guide.

**Change.** `dcm/sources/definitions/03_governance.sql` defines `CUSTOMER_REGION_FILTER` on `RAW.CUSTOMERS(HOME_STATE)` so `<prefix>_STEWARD_<env>` sees only Mountain West guests (`CO`, `UT` — 191 of 540 rows in `batch_2`) with masked PII, while pipeline roles (`LOADER`, `TRANSFORMER`, deployer) and `PII_READER` see all 540 rows. `change.patch` widens `STEWARD` in one line to also cover West Coast states (`CA`, `WA` — 302 of 540 rows).

**Expected gate.** `snow dcm plan` reports a **single ALTER** on `ROW_ACCESS_POLICY CUSTOMER_REGION_FILTER` (zero table/column changes, zero drops). The plan guard passes. Because a row access policy is evaluated at query time, no dbt rebuild or data refresh is needed — `verify-roles` immediately shows `STEWARD` seeing `CA`, `CO`, `UT`, `WA` while emails stay masked.

**Locally (DEV).**

```bash
S=F6 scripts/demo.sh scenario-apply
CONFIRM=yes S=F6 scripts/demo.sh scenario-run
CONFIRM=yes S=F6 scripts/demo.sh scenario-revert
```

**In the pipeline.** Open a PR with `change.patch`. `prod-plan` posts a 1-entity ALTER plan; `ci-env` deploys it and runs `verify-roles` / `validate`.
