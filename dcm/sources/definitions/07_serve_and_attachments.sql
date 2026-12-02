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

DEFINE SEMANTIC VIEW {{db}}.SERVE.TICKET_SALES_ANALYTICS
    TABLES (
        SALES AS {{db}}.MARTS.FCT_TICKET_SALES
            PRIMARY KEY (SALE_ID)
            WITH SYNONYMS = ('ticket sales', 'orders', 'purchases')
            COMMENT = 'One row per ski resort ticket sale',
        CUSTOMERS AS {{db}}.MARTS.DIM_CUSTOMERS
            PRIMARY KEY (CUSTOMER_ID)
            WITH SYNONYMS = ('guests', 'buyers')
            COMMENT = 'One row per guest with segment, state, and loyalty tier'
    )
    RELATIONSHIPS (
        SALES_TO_CUSTOMERS AS SALES (CUSTOMER_ID)
            REFERENCES CUSTOMERS (CUSTOMER_ID)
    )
    DIMENSIONS (
        SALES.PURCHASE_DATE AS SALES.PURCHASE_DATE
            WITH SYNONYMS = ('sale date', 'date')
            COMMENT = 'Calendar date the ticket was purchased',
        SALES.PURCHASE_MONTH AS SALES.PURCHASE_MONTH
            WITH SYNONYMS = ('month')
            COMMENT = 'First day of the purchase month',
        SALES.TICKET_CATEGORY AS SALES.TICKET_CATEGORY
            WITH SYNONYMS = ('pass type', 'category')
            COMMENT = 'Ticket category from the dbt seed',
        SALES.SALES_CHANNEL AS SALES.SALES_CHANNEL
            WITH SYNONYMS = ('channel')
            COMMENT = 'online, ticket_window, or partner',
        CUSTOMERS.CUSTOMER_SEGMENT AS CUSTOMERS.CUSTOMER_SEGMENT
            WITH SYNONYMS = ('segment', 'persona')
            COMMENT = 'Guest persona segment',
        CUSTOMERS.HOME_STATE AS CUSTOMERS.HOME_STATE
            WITH SYNONYMS = ('state', 'region')
            COMMENT = 'Two-letter US state of residence',
        CUSTOMERS.LOYALTY_TIER AS CUSTOMERS.LOYALTY_TIER
            WITH SYNONYMS = ('tier', 'loyalty')
            COMMENT = 'BRONZE, SILVER, GOLD, or PLATINUM'
    )
    METRICS (
        SALES.TOTAL_REVENUE AS SUM(SALES.PURCHASE_AMOUNT)
            WITH SYNONYMS = ('revenue', 'gross sales')
            COMMENT = 'Total ticket revenue in USD',
        SALES.TOTAL_DISCOUNTS AS SUM(COALESCE(SALES.DISCOUNT_AMOUNT, 0))
            WITH SYNONYMS = ('discounts')
            COMMENT = 'Total discounts applied in USD',
        SALES.TICKETS_SOLD AS SUM(SALES.QUANTITY)
            WITH SYNONYMS = ('units', 'quantity')
            COMMENT = 'Total number of tickets sold',
        SALES.SALE_COUNT AS COUNT(SALES.SALE_ID)
            WITH SYNONYMS = ('transactions', 'sales count')
            COMMENT = 'Number of ticket sale transactions'
    )
    COMMENT = 'DCM: AI-ready semantic layer over dbt marts for Cortex Analyst'
    AI_SQL_GENERATION 'Round all currency totals to 2 decimal places. Revenue and discounts are in USD.'
    AI_VERIFIED_QUERIES (
        revenue_by_segment AS (
            QUESTION 'What is total revenue and tickets sold by customer segment?'
            ONBOARDING_QUESTION TRUE
            SQL 'SELECT * FROM SEMANTIC_VIEW({{db}}.SERVE.TICKET_SALES_ANALYTICS DIMENSIONS CUSTOMERS.CUSTOMER_SEGMENT METRICS SALES.TOTAL_REVENUE, SALES.TICKETS_SOLD) ORDER BY TOTAL_REVENUE DESC'
        )
    );

GRANT SELECT ON SEMANTIC VIEW {{db}}.SERVE.TICKET_SALES_ANALYTICS
    TO DATABASE ROLE {{db}}.MARTS_READ;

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
