# Architecture & SDLC Flow

End-to-end view of how **Snowflake DCM Projects** and **dbt Projects on Snowflake** divide ownership, governance, orchestration, and promotion across `DEV`, `CI`, `PROD`, and `PROD_PLAN`.

## 1. Platform Architecture (DCM -> dbt -> DCM)

![DCM Projects + dbt Projects on Snowflake End-to-End Architecture](docs/assets/01_architecture.png)

```mermaid
flowchart LR
  subgraph ingest ["Ingestion (Neither Tool)"]
    CSV["COPY INTO / Snowpipe"]
  end

  subgraph dcm_raw ["DCM: RAW Contract"]
    RAW_C["RAW.CUSTOMERS (Masking + RAP + DMFs)"]
    RAW_S["RAW.TICKET_SALES (CHANGE_TRACKING + DMFs)"]
  end

  subgraph dbt_layer ["dbt Projects on Snowflake (2.0.0)"]
    STG["STAGING Views + ticket_types Seed"]
    MARTS["MARTS: dim_customers, fct_ticket_sales, agg_daily_ticket_sales"]
    RPT["REPORTING: Enforced Contracts (+copy_grants, +copy_tags)"]
    STG --> MARTS --> RPT
  end

  subgraph dcm_serve ["DCM: SERVE Consumption Layer"]
    SERVE_DT["SERVE.DAILY_REVENUE (DT + DMF + RAP)"]
    SERVE_V["SERVE.CUSTOMER_DIRECTORY (View)"]
    SERVE_SV["SERVE.TICKET_SALES_ANALYTICS (Semantic View)"]
    SERVE_APP["SERVE.REVENUE_APP (Streamlit asset://)"]
  end

  CSV --> RAW_C
  CSV --> RAW_S
  RAW_C --> STG
  RAW_S --> STG
  MARTS --> SERVE_DT
  MARTS --> SERVE_V
  MARTS --> SERVE_SV
  SERVE_DT --> SERVE_APP
  SERVE_SV --> SERVE_APP
```

## 2. Zero-Secret SDLC & CI/CD Promotion Flow

![Zero-Secret SDLC and CI/CD Promotion Flow](docs/assets/02_sdlc_flow.gif)

```mermaid
flowchart LR
  DEV["DEV (Local / Workspaces)"] -->|Pull Request| STATIC["pr.yml: static (all PRs incl. forks)"]
  STATIC --> PPLAN["pr.yml: prod-plan (env: CI, PLAN-only)"]
  STATIC --> CIENV["pr.yml: ci-env (env: CI, Slim CI + post-dbt PLAN)"]
  PPLAN -->|CODEOWNERS merge| GATE["GitHub Environment: PROD (Required Reviewer)"]
  CIENV -->|CODEOWNERS merge| GATE
  GATE --> PROD["deploy.yml: PROD (SVC_PROD, no PII_READER)"]
  PROD -.->|07:17 UTC daily| DRIFT["drift.yml: PROD_PLAN (SVC_PLANNER, isolated concurrency)"]
```

## 3. Governance by Role (Verified with `USE SECONDARY ROLES NONE`)

![Governance by Role and Scenario F6](docs/assets/03_governance_by_role.gif)

## 4. Daily Scheduled Orchestration (`06_orchestration.sql` — 5-Task Root DAG)

![Daily Orchestration: 5-Task SQL Root DAG](docs/assets/04_orchestration_dag.png)

```mermaid
flowchart LR
  T1["1. CHECK_SOURCE_FRESHNESS (06:00 UTC)"] --> T2["2. RUN_DBT_INCREMENTAL (cautious build)"]
  T2 --> T3["3. APPLY_DBT_DYNAMIC_TABLES (DDL sync)"]
  T3 --> T4["4. REFRESH_DYNAMIC_TABLES (MARTS + SERVE)"]
  T4 --> T5["5. TEST_AND_BUILD_REPORTING"]
```

## 5. Defense in Depth: Where Each Deliberate Break Stops (F1–F6)

![Failure Scenarios Gate Map F1-F6](docs/assets/05_guardrails_map.png)

## 6. Day-1 Bootstrap of a Brand-New Environment

Every brand-new environment auto-detects missing `MARTS.AGG_DAILY_TICKET_SALES` on day one and executes 3 phases once, then 1 step on every deploy afterward:

```text
  Phase 1: DCM deploy with initial_deployment=true   (creates DB, 8 schemas, RAW, roles, inherited grants; skips 07_serve_and_attachments)
     │
     ▼
  Phase 2: load fixtures -> dbt deploy -> dbt build  (creates MARTS.dim_customers, fct_ticket_sales, agg_daily_ticket_sales, REPORTING)
     │
     ▼
  Phase 3: DCM deploy with initial_deployment=false  (creates SERVE DT, View, Semantic View, Streamlit + attaches tags/RAP to dbt marts)
```
