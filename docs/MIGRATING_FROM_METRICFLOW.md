# Retiring dbt MetricFlow and Migrating to Native Snowflake Semantic Views

This guide walks through retiring **dbt MetricFlow (dbt Semantic Layer)** — and other legacy semantic model tools — in favor of **native Snowflake Semantic Views** governed inside this DCM + dbt SDLC.

Compare the concrete before/after files in this repo side by side:
- **Before (Legacy dbt MetricFlow YAML):** [`examples/metricflow_legacy/ski_resort_metricflow.yml`](../examples/metricflow_legacy/ski_resort_metricflow.yml)
- **After (Native 3-Layer Composable Snowflake Semantic Views + LOD in the dbt DAG):** [`dbt/models/semantic/`](../dbt/models/semantic/) (`sv_guest_entities.sql`, `ticket_sales_analytics.sql`, `sv_exec_revenue_perspective.sql`, `sv_regional_ops_perspective.sql` using offline vendored `dbt/vendor/dbt_semantic_view` + DCM `INHERITED SELECT ON ALL SEMANTIC VIEWS`)
- **Automated Reconciliation & Late-Binding CI Guard:** [`dbt/tests/assert_semantic_views_reconcile.sql`](../dbt/tests/assert_semantic_views_reconcile.sql) + [`sql/validation/06_semantic_views_checks.sql`](../sql/validation/06_semantic_views_checks.sql)

---

## Why Retire dbt MetricFlow for Native Snowflake Semantic Views?

1. **Zero external proxy or extra time-spine boilerplate:** MetricFlow requires a separate Semantic Layer server/API and a mandatory `metricflow_time_spine` model. Snowflake Semantic Views are native schema-level objects queried directly via standard SQL (`SELECT ... FROM SEMANTIC_VIEW(...)` or `SELECT dim, AGG(metric) FROM sv GROUP BY 1`).
2. **One security plane:** Masking policies, Row Access Policies, and RBAC on your underlying Snowflake tables propagate automatically — no duplicated permission model outside Snowflake.
3. **One semantic layer for both BI and AI:** The exact same Semantic View powers SQL/Streamlit/BI tools (Sigma, Omni, Hex, ThoughtSpot, Honeydew, Power BI, Tableau) *and* **Cortex Analyst / Cortex Agents** (with Routing Mode, `AI_SQL_GENERATION`, `AI_QUESTION_CATEGORIZATION`, `AI_VERIFIED_QUERIES`, and `IS_ENUM` sample values).
4. **Capabilities MetricFlow never had natively:** **Composable Semantic Views (`IMPORTS (...)`)** for shared base entities and selective audience Perspectives, plus **Level of Detail (`FIXED`, `INCLUDE`, `EXCLUDE DIMENSIONS`)** metrics.

---

## Construct-by-Construct Mapping: MetricFlow -> Snowflake Semantic Views

| Legacy dbt MetricFlow Construct | Native Snowflake Semantic View SQL (`08_semantic_views.sql`) | Notes |
|---|---|---|
| `semantic_models[*]` + `model: ref(...)` | `TABLES (ALIAS AS DB.MARTS.TABLE PRIMARY KEY (...))` | Put shared dimensions in Layer 1 (`SV_GUEST_ENTITIES`) and compose via `IMPORTS (...)` |
| `entities: primary` / `foreign` | `PRIMARY KEY (...)` + `RELATIONSHIPS (NAME AS A(FK) REFERENCES B(PK))` | Relationships must be explicitly named in DCM (`DEFINE SEMANTIC VIEW`) |
| `dimensions: categorical / time` | `DIMENSIONS (ALIAS.DIM AS EXPR SAMPLE_VALUES (...) IS_ENUM)` | No mandatory `metricflow_time_spine`; only put `SAMPLE_VALUES` on non-PII columns (metadata is not masked) |
| `measures` + `type: simple` metric | Table-scoped `METRICS (SALES.TOTAL_REVENUE AS SUM(...))` | Row-level reusable expressions live in `FACTS (...)` |
| `type: derived` metric | View-level derived `METRICS (NET_REVENUE AS SALES.TOTAL_REVENUE - SALES.TOTAL_DISCOUNTS)` | Omit the table prefix for view-level / cross-entity metrics |
| `type: ratio` metric | View-level `METRICS (AVG_ORDER_VALUE AS DIV0(SALES.TOTAL_REVENUE, SALES.SALE_COUNT))` | `DIV0` avoids divide-by-zero errors cleanly |
| `type: cumulative` metric | Window metric with `OVER (PARTITION BY EXCLUDING SALES.PURCHASE_MONTH ORDER BY SALES.PURCHASE_MONTH)` | `PARTITION BY EXCLUDING` adapts dynamically to whatever dimensions the query selects |
| Semi-additive balance/inventory metric | `NON ADDITIVE BY (YEAR_DIM, MONTH_DIM, DAY_DIM)` | Prevents summing point-in-time snapshots across time |
| *(No MetricFlow equivalent)* | **Composable Perspectives (`IMPORTS (SV DIMENSIONS (...) METRICS (...))`)** | Top-down selective surface area + per-import AI metadata control (`INCLUDE` / `IGNORE`) |
| *(No MetricFlow equivalent)* | **LOD Metrics (`FIXED`, `INCLUDE`, `EXCLUDE DIMENSIONS`)** | Works in SQL, BI, Streamlit, and Semantic Studio today (note: Cortex Analyst/Agents do not use LOD metrics yet) |

---

## Two Practical Migration Paths

### Path A — Automated Bridge via Apache Ossie (Incubating)

Best when you have dozens of existing MetricFlow YAML files and want a mechanical first pass before cleaning up and retiring MetricFlow (see Snowflake's engineering guide: *dbt to Snowflake Semantic Views With Apache Ossie*).

1. **Export MetricFlow models to Ossie YAML:** Using dbt Core (`1.12.6+`) or `github.com/apache/ossie-converters/tree/main/dbt`, run `dbt parse` to emit Apache Ossie YAML documents.
2. **Materialize in Snowflake:**
   ```sql
   CALL SYSTEM$CREATE_SEMANTIC_VIEW_FROM_OSSIE_YAML(
       'DBT_PROJECT_EXAMPLE_DEV.SERVE',
       <ossie_yaml_contents>
   );
   ```
3. **Export canonical SQL DDL & commit to GitOps:**
   ```sql
   SELECT GET_DDL('SEMANTIC_VIEW', 'DBT_PROJECT_EXAMPLE_DEV.SERVE.TICKET_SALES_ANALYTICS', TRUE);
   ```
   Convert `CREATE OR REPLACE SEMANTIC VIEW` to `DEFINE SEMANTIC VIEW` in `dcm/sources/definitions/08_semantic_views.sql` (or a `materialized='semantic_view'` model via `Snowflake-Labs/dbt_semantic_view`), add window/LOD metrics + `AI_VERIFIED_QUERIES` (areas Ossie does not yet express natively), and retire the legacy MetricFlow YAML.

### Path B — Direct Native DDL Rewrite into the 3-Layer Composable Pattern

Best when retiring a focused set of MetricFlow models and simultaneously cleaning up duplication across domains:

1. **Extract shared entities into Layer 1 (`SERVE.SV_GUEST_ENTITIES`):** Customers, accounts, products, calendar — authored once and immutable downstream.
2. **Build Layer 2 Domain Views (`SERVE.TICKET_SALES_ANALYTICS`):** `IMPORTS (SERVE.SV_GUEST_ENTITIES)` + local fact table + MetricFlow-parity metrics + window + LOD metrics.
3. **Carve Layer 3 Audience Perspectives (`SV_EXEC_REVENUE_PERSPECTIVE`, `SV_REGIONAL_OPS_PERSPECTIVE`):** Use **Diamond Selective `IMPORTS`** (importing shared guest dimensions from `SV_GUEST_ENTITIES` and sales metrics from `TICKET_SALES_ANALYTICS`) with explicit `AI_VERIFIED_QUERIES INCLUDE | IGNORE` so each team and Cortex Agent gets a focused, low-noise surface.
4. **Gate every PR with late-binding CI checks (`06_semantic_views_checks.sql`):** Composed views are late-bound — always run `DESC SEMANTIC VIEW ... MODE = EXPANDED` and live `SEMANTIC_VIEW(...)` parity assertions in CI before PROD.
5. **Decommission MetricFlow:** Once BI dashboards, SQL workloads, and Cortex Agents reconcile to the penny against the Semantic Views, delete `metricflow_time_spine`, remove legacy `semantic_models:` YAML, and turn off the dbt Semantic Layer proxy.

---

## Migrating From Other Semantic Tools

| Source Tool | Recommended Snowflake Ingestion Path | Key Caveats |
|---|---|---|
| **Power BI (`.pbit` / `.pbix`)** | **Semantic View Autopilot** upload or **Horizon Catalog connector** | Single-table and cross-table DAX measures convert; unsupported DAX functions require SQL rewrite. |
| **Tableau (`.twb` / `.twbx` / `.tds` / `.tdsx`)** | **Semantic View Autopilot** upload or **Horizon Catalog connector** | Direct Snowflake connection required. For consumption back in Tableau, `SYSTEM$EXPORT_TDS_FROM_SEMANTIC_VIEW` remains Preview (does not export imported views); native Tableau SV connector is targeted for H1 2027. |
| **Looker (LookML Explores)** | **Semantic View Autopilot** via **Horizon Catalog connector** | Derived tables (`derived_table`) and LookML filtered measures are skipped and added manually in DDL/YAML. |
| **Legacy Stage-based Cortex Analyst YAML** | `CALL SYSTEM$CREATE_SEMANTIC_VIEW_FROM_YAML('DB.SCHEMA', <yaml>, TRUE)` (validate first, then omit `TRUE`) | Move `custom_instructions` to `AI_SQL_GENERATION` / `AI_QUESTION_CATEGORIZATION` and commit `GET_DDL` into DCM. |

---

## Consumption Matrix: Analytics vs. AI Workloads

| Consumer | Query Pattern | Standard / Derived Metrics | Composable Perspectives (`IMPORTS`) | LOD Metrics (`FIXED`/`INCLUDE`/`EXCLUDE`) |
|---|---|---|---|---|
| **SQL / Apps / Streamlit (`SERVE.REVENUE_APP`)** | `FROM SEMANTIC_VIEW(...)` or `SELECT dim, AGG(metric) FROM sv GROUP BY 1` | Supported | Supported | Supported (Preview) |
| **BI Tools (Sigma, Omni, Hex, ThoughtSpot, Honeydew)** | Native Snowflake Semantic View integration / SQL | Supported | Supported | Supported via SQL |
| **Cortex Analyst (Routing Mode) & Cortex Agents** | Natural language -> Semantic SQL / SQL over Semantic View | Supported (`AI_VERIFIED_QUERIES` + `IS_ENUM`) | Supported (per-import AI metadata control) | **Not used by Cortex Analyst / Agents yet** (as of Dec 2026) |

---

*Legal Notice: This guide and repository are personal demonstration materials only — not an official Snowflake product or service, not supported by Snowflake Inc., and provided "AS IS" under Apache 2.0.*
