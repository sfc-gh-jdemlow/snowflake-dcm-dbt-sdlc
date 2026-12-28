-- 07_serve_and_attachments.sql  [DCM]
-- Governed consumption layer built on top of the dbt marts, plus DCM-managed tags and
-- downstream row access policy attachments on dbt objects.
--
-- Guarded by `initial_deployment` (default false in manifest.yml) because these definitions
-- reference dbt-built tables in MARTS and REPORTING that do not exist yet on day 1 of a
-- brand-new environment.
-- Day 1 deploys with initial_deployment=true -> dbt build -> normal deploy (initial_deployment=false);
-- every subsequent deploy is a single step.
{% set db = prefix ~ '_' ~ env %}
{% set wh = prefix ~ '_WH_' ~ env %}

{% if not initial_deployment %}
----------------------------------------------------------------------
-- Governance attachments on dbt-built marts & reporting tables
----------------------------------------------------------------------
ATTACH TAG {{db}}.GOVERNANCE.DATA_DOMAIN = 'customers'
    TO TABLE {{db}}.MARTS.DIM_CUSTOMERS;

ATTACH TAG {{db}}.GOVERNANCE.DATA_DOMAIN = 'sales'
    TO TABLE {{db}}.MARTS.FCT_TICKET_SALES,
       DYNAMIC TABLE {{db}}.MARTS.AGG_DAILY_TICKET_SALES;

ATTACH TAG {{db}}.GOVERNANCE.DATA_DOMAIN = 'reporting'
    TO TABLE {{db}}.REPORTING.RPT_REVENUE_BY_SEGMENT_MONTHLY,
       TABLE {{db}}.REPORTING.RPT_REVENUE_BY_LOYALTY_TIER;

-- A Dynamic Table materializes with its owner's privileges, so the row access policy on
-- RAW.CUSTOMERS does not filter rows materialized in downstream Dynamic Tables. Attach the
-- policy to every Dynamic Table exposing HOME_STATE that STEWARD can read.
ATTACH ROW ACCESS POLICY {{db}}.GOVERNANCE.CUSTOMER_REGION_FILTER
    TO DYNAMIC TABLE {{db}}.MARTS.AGG_DAILY_TICKET_SALES ON (HOME_STATE),
       DYNAMIC TABLE {{db}}.SERVE.DAILY_REVENUE ON (HOME_STATE);

----------------------------------------------------------------------
-- SERVE consumption layer (Dynamic Table, View, Semantic View, Streamlit)
----------------------------------------------------------------------
DEFINE DYNAMIC TABLE {{db}}.SERVE.DAILY_REVENUE
    WAREHOUSE = {{wh}}
    TARGET_LAG = 'DOWNSTREAM'
    REFRESH_MODE = INCREMENTAL
    INITIALIZE = ON_SCHEDULE
    DATA_METRIC_SCHEDULE = 'TRIGGER_ON_CHANGES'
    COMMENT = 'DCM: daily ticket revenue by segment and state over dbt marts (refreshed by task DAG)'
AS
SELECT
    sales.PURCHASE_DATE,
    customers.CUSTOMER_SEGMENT,
    customers.HOME_STATE,
    COUNT(*) AS SALES_COUNT,
    SUM(sales.QUANTITY) AS TICKETS_SOLD,
    SUM(sales.PURCHASE_AMOUNT) AS REVENUE
FROM {{db}}.MARTS.FCT_TICKET_SALES AS sales
INNER JOIN {{db}}.MARTS.DIM_CUSTOMERS AS customers
    ON sales.CUSTOMER_ID = customers.CUSTOMER_ID
GROUP BY
    sales.PURCHASE_DATE,
    customers.CUSTOMER_SEGMENT,
    customers.HOME_STATE;

ATTACH TAG {{db}}.GOVERNANCE.DATA_DOMAIN = 'serve'
    TO DYNAMIC TABLE {{db}}.SERVE.DAILY_REVENUE;

ATTACH DATA METRIC FUNCTION SNOWFLAKE.CORE.NULL_COUNT
    TO DYNAMIC TABLE {{db}}.SERVE.DAILY_REVENUE
    ON (CUSTOMER_SEGMENT)
    EXPECTATION NO_NULL_SEGMENTS (VALUE = 0);

DEFINE VIEW {{db}}.SERVE.CUSTOMER_DIRECTORY
    COMMENT = 'DCM: clean non-PII guest directory over dbt MARTS.DIM_CUSTOMERS'
AS
SELECT
    CUSTOMER_ID,
    CUSTOMER_SEGMENT,
    HOME_STATE,
    LOYALTY_TIER,
    EMAIL_DOMAIN,
    SIGNUP_DATE
FROM {{db}}.MARTS.DIM_CUSTOMERS;

-- Semantic Views (3-layer Composable Base -> Domain + LOD -> Selective Perspectives)
-- live in dbt/models/semantic/ (via Snowflake-Labs/dbt_semantic_view) so they render in
-- the Snowsight dbt DAG, while DCM owns SERVE and grants INHERITED SELECT to MARTS_READ.

DEFINE STREAMLIT {{db}}.SERVE.REVENUE_APP
    FROM 'asset://revenue_app/'
    MAIN_FILE = 'streamlit_app.py'
    QUERY_WAREHOUSE = {{wh}}
    RUNTIME_NAME = 'SYSTEM$WAREHOUSE_RUNTIME'
    TITLE = 'Ski Resort Revenue ({{env}})'
    COMMENT = 'DCM: Streamlit dashboard reading SERVE.DAILY_REVENUE and SERVE.TICKET_SALES_ANALYTICS';

GRANT USAGE ON STREAMLIT {{db}}.SERVE.REVENUE_APP
    TO DATABASE ROLE {{db}}.MARTS_READ;
{% endif %}
