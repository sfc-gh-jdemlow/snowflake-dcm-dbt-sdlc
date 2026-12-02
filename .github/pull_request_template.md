## What changes

<!-- One or two sentences. Link the issue or ticket. -->

## Change type

- [ ] **Expand** (DCM): add something to the RAW contract or the platform; nothing reads it yet
- [ ] **Adopt** (dbt): start using what an earlier expand shipped
- [ ] **Contract** (DCM): remove or rename something; needs `dcm/guard_allow.txt` + the `allow-destructive` label
- [ ] Transformation only (dbt), no contract change
- [ ] Governance or access (`03_governance.sql`, `04_access.sql`)
- [ ] Pipeline, scripts, or docs

## Review checklist

- [ ] I read the **DCM plan for PROD** comment: every CREATE / ALTER / DROP is expected
- [ ] DCM changes and dbt changes that depend on them are in **separate** pull requests (DCM merges first)
- [ ] New RAW columns are added at the end of the table and are nullable
- [ ] Incremental models touched by this change: `on_schema_change` is handled (label `dbt-full-refresh` if a rebuild is needed)
- [ ] No credentials, account-specific values, or personal data in code, tests, or fixtures

## Rollback

<!-- How to undo this after it reaches PROD: revert this PR (DCM redeploys the previous
definitions), plus anything a revert does not undo (dropped data: Time Travel; incremental
models: --full-refresh). See docs/SDLC.md#rollback. -->
