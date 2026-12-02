-- Governance check owned by dbt: nothing dbt publishes to consumers may expose a personal
-- data column of the DCM contract. Returns one row per offending column (the test fails).
-- The column list matches the columns tagged PII_TYPE in dcm/sources/definitions/03_governance.sql
-- and marked `meta: {pii: true}` in models/staging/_sources.yml.
--
-- The query reads information_schema, which has no ref(), so dbt would schedule it before the
-- marts exist. These depends_on lines make it run after every published model; add one for
-- each new model in MARTS or REPORTING.
-- depends_on: {{ ref('dim_customers') }}
-- depends_on: {{ ref('fct_ticket_sales') }}
-- depends_on: {{ ref('rpt_revenue_by_segment_monthly') }}
-- depends_on: {{ ref('rpt_revenue_by_loyalty_tier') }}
select
    table_schema,
    table_name,
    column_name
from {{ target.database }}.information_schema.columns
where table_schema in ('MARTS', 'REPORTING')
  and column_name in ('FIRST_NAME', 'LAST_NAME', 'EMAIL', 'PHONE')
