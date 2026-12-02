# Responsibility matrix: DCM, dbt, and the loader

The split this project uses, and why. Each object has exactly one owner, and that owner's pull requests are the only way it changes.

| Concern | Owner | Defined in | Changes reach PROD through | Why this owner |
| --- | --- | --- | --- | --- |
| Admin database, DCM project objects, deployer and planner roles, service users, network and authentication policies | Platform / security (neither tool) | `setup/00_bootstrap.sql`, `setup/01_ci_identities.sql` | ACCOUNTADMIN, once per account | A DCM project cannot define its own container or the roles that own it |
| Environment database, schemas (managed access), warehouse | DCM | `dcm/sources/definitions/01_infrastructure.sql` | PR → `deploy.yml` | Long-lived platform objects; same shape in every environment |
| **RAW contract**: file format, landing stage, landing tables and their columns | DCM | `02_landing.sql` | PR (expand / contract) → `deploy.yml` | The interface between ingestion and dbt. A column change here is a contract change |
| PII tag, masking policy, row access policy, and their attachments | DCM (governance) | `03_governance.sql`, `dcm/post_deploy/01_tag_masking.sql` | PR (CODEOWNERS: governance) | Protection is attached once, at the source, and inherited by every reader, dbt included; tag-based masking runs in post-deploy |
| Database roles, functional roles (`STEWARD`, `ANALYST`, `PII_READER`, etc.), every grant, including inherited grants on what dbt builds | DCM (governance) | `04_access.sql`, `access_macros.sql` | PR (CODEOWNERS: governance) | Managed-access schemas make DCM the only grant authority, even for dbt-owned tables; inherited grants cover current + future objects |
| Data expectations on RAW (DMFs) | DCM | `05_expectations.sql` | PR; checked by `snow dcm test` after each load | Catches a bad batch before dbt reads it (F4) |
| Scheduled dbt + DT pipeline: 5-task root DAG, warehouse, on/off state | DCM | `06_orchestration.sql` | PR | Environment configuration (`STARTED` only in PROD). The deployer role owns the tasks and holds `TRANSFORMER` so dbt runs with `TRANSFORMER`'s privileges while PLAN-only PR checks pass DCM's owner-lockout check |
| `SERVE` consumers & mart governance attachments (Dynamic Table, View, Semantic View, Streamlit, `DATA_DOMAIN` tags, downstream RAP) | DCM | `07_serve_and_attachments.sql`, `dcm/streamlit/revenue_app/` | PR → `deploy.yml` | Consumes dbt marts cleanly; post-dbt DCM `PLAN` in CI catches any dbt column rename that breaks a consumer or attachment |
| Loading batches into RAW | Loader (neither tool) | `sql/load/load_batch.sql`, `load.yml` | manual workflow here | Stand-in for Snowpipe, Openflow, or an ELT tool; DCM says *where* data lands, dbt says *what happens next* |
| dbt project object: versions, pinned runtime, default target | dbt | `snow dbt deploy` (no `--force`) | PR → `deploy.yml` | Deployed artifact of the dbt code; owned by TRANSFORMER |
| Staging views, marts, reports, seed | dbt | `dbt/models/`, `dbt/seeds/` | PR → `deploy.yml` | Built into the DCM-owned STAGING, MARTS, REPORTING schemas; dbt never creates a schema |
| dbt tests, unit tests, model contracts, `store_failures` | dbt | `dbt/` | PR (Slim CI in `ci-env`) | Quality of the transformed layers |
| Documentation | dbt | model YAML, `overview.md` | PR | Snowsight project page (both runtimes); classic static site from dbt v1 |

## The RAW contract boundary

```
 loader ──COPY INTO──►  RAW (DCM)  ──source()──►  STAGING / MARTS / REPORTING (dbt objects, DCM schemas)  ──►  ANALYST
                        columns, masking, row access,           models, tests, contracts
                        tags, expectations, grants              (grants: DCM inherited grants)
```

- **DCM owns the shape and the protection of RAW.** That covers columns, types, masking, tags, expectations, and who may read and write.
- **dbt owns everything that reads RAW.** dbt cannot change RAW, create schemas, or grant on what it builds (managed access). Validation checks all three (`sql/validation/02_ownership_checks.sql`).
- **The loader writes only rows.** `MATCH_BY_COLUMN_NAME` maps file headers to RAW columns. A file column the contract does not have yet is not loaded, so a source can start sending a column before DCM adds it.

## A new column in a source: three options

| Option | How | Good for | Cost |
| --- | --- | --- | --- |
| **1. DCM expand, then dbt adopt** (used here) | PR A adds the column to `02_landing.sql`: at the end, nullable, with masking, tag, or expectation if needed. PR B uses it in dbt | Reviewed contract; PII protected from the first row; full traceability | Two small pull requests per source change |
| **2. Schema evolution on the RAW table** | `ENABLE_SCHEMA_EVOLUTION = TRUE` in the `DEFINE TABLE`; the loader adds columns as they appear | Sources that change often; ingestion never breaks on a new column | DCM docs: evolution outside DCM shows up as drift in the next plan until the definition is updated. New columns, possibly PII, land unmasked until a pull request adds them |
| **3. VARIANT landing** | RAW stores each record in a `VARIANT` column; dbt extracts fields | Semi-structured, fast-changing feeds | Weaker contract: types and masking per field move into dbt, and the RAW table no longer documents the source |

Option 1 is the default for curated sources. Option 2 pairs well with the nightly drift check, which turns a silently added column into a visible issue. Option 3 suits raw event data, where dbt is the contract.

## Change types and their order

| Type | Tool | Example | Guard | Notes |
| --- | --- | --- | --- | --- |
| Expand | DCM | add `LOYALTY_TIER` to RAW.CUSTOMERS (PR2) | passes (ADD) | nullable, at the end; nothing reads it yet |
| Adopt | dbt | `dim_customers` and a new report use it (PR3) | n/a | Slim CI builds the changed models and their children |
| Contract | DCM | remove `CUSTOMER_SEGMENT` after dbt moved off it | **blocks** unless `guard_allow.txt` + `allow-destructive` | the only step that can lose data |
| Rename | DCM + dbt | `CUSTOMER_SEGMENT` → `SEGMENT` | in place: DCM rejects it; drop + add: the guard blocks it (F1) | do expand (add `SEGMENT`) → adopt → contract (remove the old one) |
| Type change | DCM | `NUMBER` → `VARCHAR` | DCM rejects it at plan (F2) | compatible widening (larger NUMBER or VARCHAR) is fine; otherwise add a new column |
