# Architecture & SDLC Flow

End-to-end view of how **Snowflake DCM Projects** and **dbt Projects on Snowflake** divide ownership, governance, orchestration, and promotion across `DEV`, `CI`, `PROD`, and `PROD_PLAN`.

## 1. Data, Ownership, and Governance Flow (Inside One Environment)

```text
  NEITHER TOOL          DCM (DDL / DCL / Governance)         dbt Projects on Snowflake (DML)                  DCM (Consumers & Governance)
  ────────────          ────────────────────────────         ───────────────────────────────                  ────────────────────────────

  CSV batches           RAW schema (managed access)          STAGING schema (views + seed)
  ───────────           ┌──────────────────────────┐         ┌────────────────────────────┐
  load_batch.sql ──────►│ CUSTOMERS                │────────►│ stg_customers       (view) │──┐
  (LOADER role)         │  • CHANGE_TRACKING=TRUE  │         │ stg_ticket_sales    (view) │──┼─┐
                        │  • PII_STRING_MASK (col) │         │ ticket_types        (seed) │──┘ │
                        │  • PII_TYPE tag (+ tag   │         └────────────────────────────┘    │
                        │    masking post_deploy)  │                                           ▼
                        │  • CUSTOMER_REGION_FILTER│         MARTS schema (identity-preserving)
                        │  • DMF expectations      │         ┌────────────────────────────────────────┐
                        ├──────────────────────────┤         │ dim_customers    (incremental merge)   │──────┬─────────────────────────────┐
                        │ TICKET_SALES             │         │   on_schema_change=append_new_columns  │      │                             │
                        │  • CHANGE_TRACKING=TRUE  │         │   +transient:false, CHANGE_TRACKING    │      │                             │
                        │  • DMF expectations      │         │   DCM: ATTACH TAG DATA_DOMAIN          │      │                             │
                        └──────────────────────────┘         ├────────────────────────────────────────┤      │                             │
                                                             │ fct_ticket_sales (incremental merge)   │──────┼───┐                         │
                                                             │   on_schema_change=fail (F5)           │      │   │                         │
                                                             │   +transient:false, CHANGE_TRACKING    │      │   │                         │
                                                             │   DCM: ATTACH TAG DATA_DOMAIN          │      │   │                         │
                                                             ├────────────────────────────────────────┤      │   │                         │
                                                             │ agg_daily_ticket_sales (dynamic_table) │      │   │                         │
                                                             │   lag=DOWNSTREAM, mode=AUTO            │      │   │                         │
                                                             │   DCM: ATTACH ROW ACCESS POLICY + TAG  │      │   │                         │
                                                             └────────────────────────────────────────┘      │   │                         │
                                                                                │                            │   │                         │
                                                                                ▼                            │   ▼                         ▼
                                                             REPORTING schema (contracted tables)            │  SERVE schema (DCM-managed consumers)
                                                             ┌────────────────────────────────────────┐      │  ┌────────────────────────────────────────┐
                                                             │ rpt_revenue_by_segment_monthly (table) │      │  │ DAILY_REVENUE         (dynamic_table)  │
                                                             │ rpt_revenue_by_loyalty_tier    (table) │      │  │   lag=DOWNSTREAM, DMF null check       │
                                                             │   enforced dbt contracts               │      │  │   ATTACH ROW ACCESS POLICY             │
                                                             │   +transient:false, copy_grants/tags   │      │  ├────────────────────────────────────────┤
                                                             └────────────────────────────────────────┘      ├─►│ CUSTOMER_DIRECTORY    (view)           │
                                                                                │                            │  ├────────────────────────────────────────┤
                                                                                │                            └─►│ TICKET_SALES_ANALYTICS (semantic view) │
                                                                                │                               │   Cortex Analyst + AI_VERIFIED_QUERIES │
                                                                                │                               ├────────────────────────────────────────┤
                                                                                │                               │ REVENUE_APP           (Streamlit)      │
                                                                                │                               │   asset://, SYSTEM$WAREHOUSE_RUNTIME   │
                                                                                │                               └────────────────────────────────────────┘
                                                                                │                                                  │
                                                                                └───────────────────────┬──────────────────────────┘
                                                                                                        ▼
                                                             WHO SEES WHAT (DCM inherited grants on TABLES, VIEWS, DYNAMIC TABLES)
                                                             ┌─────────────────────────────────────────────────────────────────────┐
                                                             │ PII_READER  : RAW clear text, all 540 rows (DEV & CI only, NOT PROD)│
                                                             │ TRANSFORMER : RAW masked PII, all 540 rows; owns dbt objects only   │
                                                             │ STEWARD     : RAW & SERVE masked PII, Mountain West only (CO, UT)   │
                                                             │ ANALYST     : MARTS, REPORTING, SERVE (Semantic View + App), no RAW │
                                                             └─────────────────────────────────────────────────────────────────────┘
```

## 2. Daily Scheduled Orchestration (`06_orchestration.sql` — 5-Task Root DAG)

```text
  [1] CHECK_SOURCE_FRESHNESS          (Root task: SCHEDULE 06:00 UTC; STARTED in PROD, SUSPENDED in DEV/CI)
      EXECUTE DBT PROJECT ... 'source freshness'
                │
                ▼
  [2] RUN_DBT_INCREMENTAL             (AFTER [1]; selector: incremental_models, indirect_selection=cautious)
      EXECUTE DBT PROJECT ... 'build --selector incremental_models'   <-- merges dim_customers + fct_ticket_sales; failing test stops DAG
                │
                ▼
  [3] APPLY_DBT_DYNAMIC_TABLES        (AFTER [2]; selector: dynamic_tables)
      EXECUTE DBT PROJECT ... 'run --selector dynamic_tables'         <-- applies DT definitions (no data moved yet)
                │
                ▼
  [4] REFRESH_DYNAMIC_TABLES          (AFTER [3])
      ALTER DYNAMIC TABLE MARTS.AGG_DAILY_TICKET_SALES, SERVE.DAILY_REVENUE REFRESH
                │
                ▼
  [5] TEST_AND_BUILD_REPORTING        (AFTER [4])
      dbt test --selector dynamic_tables  +  dbt build --selector reporting_tables
```

## 3. SDLC & CI/CD Promotion Flow (GitHub Environments + OIDC, Zero Stored Secrets)

```text
  DEVELOPER (Laptop / Workspaces)
  ───────────────────────────────
  feature branch ──► scripts/demo.sh (DEV, -c connection, _DCM_DEPLOYER_DEV)
       │
       │ open Pull Request to main
       ▼
  ┌────────────────────────────────────────────────────────────────────────────────────────────────┐
  │ .github/workflows/pr.yml                                                                       │
  │                                                                                                │
  │  [static]    (runs on ALL PRs, including forks — no Snowflake)                                 │
  │              guard unit tests · pre-commit (shellcheck, actionlint, yaml) · gitleaks ·         │
  │              leak_scan.sh · data/CHECKSUMS.sha256                                              │
  │       │                                                                                        │
  │       ├──► [prod-plan]  env: CI  (same-repo PRs only; SVC_CI -> _DCM_PLANNER_PROD, PLAN only)  │
  │       │                 snow dcm plan --target PROD -> dcm_plan_guard.py -> PR comment         │
  │       │                 (catches F1 rename / drop+add, F2 bad type, policy removal)            │
  │       │                                                                                        │
  │       └──► [ci-env]     env: CI  (same-repo PRs only; SVC_CI -> _DCM_DEPLOYER_CI, 1 PR at time)│
  │                         1. DCM plan -> guard -> deploy CI + post_deploy/01_tag_masking.sql     │
  │                         2. load-fixtures -> snow dcm test  (catches F4 bad batch before dbt)   │
  │                         3. snow dbt deploy (no --force) -> Slim CI build (--state/--defer PROD)│
  │                            (catches F3 missing column, F5 on_schema_change:fail)               │
  │                         4. Refresh DTs + POST-DBT DCM PLAN                                     │
  │                            (catches dbt column renames that break SERVE consumers/attachments) │
  │                         5. sql/validation/01-05 (ownership, governance, lineage, verify-roles) │
  └────────────────────────────────────────────────────────────────────────────────────────────────┘
       │
       │ CODEOWNERS review + squash-merge to main
       ▼
  ┌────────────────────────────────────────────────────────────────────────────────────────────────┐
  │ .github/workflows/deploy.yml   env: PROD (main only, REQUIRED REVIEWER gate)                   │
  │                                OIDC: SVC_PROD (<repo>:environment:PROD -> _DCM_DEPLOYER_PROD)  │
  │                                (no PII_READER; never granted to humans or SYSADMIN)            │
  │                                                                                                │
  │  DCM plan -> guard -> DCM deploy + post_deploy -> dcm test -> dbt deploy -> dbt build ->       │
  │  refresh DTs -> post-dbt DCM check/re-attach (on --full-refresh) -> validation SQL             │
  └────────────────────────────────────────────────────────────────────────────────────────────────┘
       │
       │ every night (07:17 UTC)
       ▼
  ┌────────────────────────────────────────────────────────────────────────────────────────────────┐
  │ .github/workflows/drift.yml    env: PROD_PLAN (main only, NO reviewer gate)                    │
  │                                OIDC: SVC_PLANNER (<repo>:environment:PROD_PLAN -> PLANNER_PROD)│
  │                                                                                                │
  │  snow dcm plan main vs PROD -> must be SUCCESSFUL + 0 changes, else opens/updates drift issue  │
  └────────────────────────────────────────────────────────────────────────────────────────────────┘
```

## 4. Day-1 Bootstrap of a Brand-New Environment

Every environment deploys in 3 steps on day one (so DCM can reference dbt-created tables in `SERVE` and governance attachments), and 1 step on every deploy afterward:

```text
  Phase 1: DCM deploy with initial_deployment=true   (creates DB, schemas, RAW, roles, inherited grants; skips 07_serve_and_attachments)
     │
     ▼
  Phase 2: load fixtures -> dbt deploy -> dbt build  (creates MARTS.dim_customers, fct_ticket_sales, agg_daily_ticket_sales, REPORTING)
     │
     ▼
  Phase 3: DCM deploy with initial_deployment=false  (creates SERVE DT, View, Semantic View, Streamlit + attaches tags/RAP to dbt marts)
```
