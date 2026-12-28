-- 08_semantic_views.sql  [DCM]
-- 3-layer Composable Semantic View architecture over dbt MARTS:
--   Layer 1 (Shared Base):   SERVE.SV_GUEST_ENTITIES
--   Layer 2 (Core Domain):   SERVE.TICKET_SALES_ANALYTICS (IMPORTS base + MetricFlow parity + FIXED/INCLUDE/EXCLUDE LOD + Window metric)
--   Layer 3 (Perspectives):  SERVE.SV_EXEC_REVENUE_PERSPECTIVE (selective KPIs, AI_VERIFIED_QUERIES INCLUDE)
--                            SERVE.SV_REGIONAL_OPS_PERSPECTIVE (selective ops KPIs, AI_VERIFIED_QUERIES IGNORE)
--
-- Guarded by initial_deployment (default false) because these views reference dbt-built MARTS.
-- Security note: SAMPLE_VALUES are stored in unmasked metadata (visible via GET_DDL), so only
-- safe, non-PII categorical columns carry SAMPLE_VALUES and IS_ENUM.
{% set db = prefix ~ '_' ~ env %}

{% if not initial_deployment %}
----------------------------------------------------------------------
-- LAYER 1: Shared Base Entity Semantic View (authored once, reused everywhere)
----------------------------------------------------------------------
DEFINE SEMANTIC VIEW {{db}}.SERVE.SV_GUEST_ENTITIES
    TABLES (
        CUSTOMERS AS {{db}}.MARTS.DIM_CUSTOMERS
            PRIMARY KEY (CUSTOMER_ID)
            WITH SYNONYMS = ('guests', 'buyers')
            COMMENT = 'Canonical non-PII ski resort guest dimension (one row per guest)'
    )
    DIMENSIONS (
        CUSTOMERS.CUSTOMER_ID AS CUSTOMERS.CUSTOMER_ID
            COMMENT = 'Unique guest identifier',
        CUSTOMERS.CUSTOMER_SEGMENT AS CUSTOMERS.CUSTOMER_SEGMENT
            WITH SYNONYMS = ('segment', 'persona')
            COMMENT = 'Guest persona segment'
            SAMPLE_VALUES ('beginner', 'day_tripper', 'expert_skier', 'group_corporate', 'local_pass_holder', 'vacation_family', 'weekend_warrior')
            IS_ENUM,
        CUSTOMERS.HOME_STATE AS CUSTOMERS.HOME_STATE
            WITH SYNONYMS = ('state', 'region')
            COMMENT = 'Two-letter US state of residence',
        CUSTOMERS.LOYALTY_TIER AS CUSTOMERS.LOYALTY_TIER
            WITH SYNONYMS = ('tier', 'loyalty')
            COMMENT = 'Guest loyalty program tier'
            SAMPLE_VALUES ('BRONZE', 'SILVER', 'GOLD', 'PLATINUM')
            IS_ENUM,
        CUSTOMERS.EMAIL_DOMAIN AS CUSTOMERS.EMAIL_DOMAIN
            COMMENT = 'Non-PII email domain extracted from masked RAW.CUSTOMERS',
        CUSTOMERS.SIGNUP_DATE AS CUSTOMERS.SIGNUP_DATE
            COMMENT = 'Date the guest joined the loyalty program'
    )
    METRICS (
        CUSTOMERS.GUEST_COUNT AS COUNT(CUSTOMERS.CUSTOMER_ID)
            WITH SYNONYMS = ('customers', 'total guests')
            COMMENT = 'Count of distinct registered guests'
    )
    COMMENT = 'DCM Layer 1: Shared base guest entity semantic view imported by domain views and perspectives';

GRANT SELECT ON SEMANTIC VIEW {{db}}.SERVE.SV_GUEST_ENTITIES
    TO DATABASE ROLE {{db}}.MARTS_READ;

----------------------------------------------------------------------
-- LAYER 2: Core Domain Semantic View (IMPORTS base + MetricFlow parity + LOD)
----------------------------------------------------------------------
DEFINE SEMANTIC VIEW {{db}}.SERVE.TICKET_SALES_ANALYTICS
    IMPORTS (
        {{db}}.SERVE.SV_GUEST_ENTITIES
    )
    TABLES (
        SALES AS {{db}}.MARTS.FCT_TICKET_SALES
            PRIMARY KEY (SALE_ID)
            WITH SYNONYMS = ('ticket sales', 'orders', 'purchases')
            COMMENT = 'One row per ski resort ticket sale transaction'
    )
    RELATIONSHIPS (
        SALES_TO_CUSTOMERS AS SALES (CUSTOMER_ID)
            REFERENCES CUSTOMERS (CUSTOMER_ID)
    )
    FACTS (
        SALES.ORDER_AMOUNT AS SALES.PURCHASE_AMOUNT
            COMMENT = 'Gross transaction revenue in USD',
        SALES.ORDER_DISCOUNT AS COALESCE(SALES.DISCOUNT_AMOUNT, 0)
            COMMENT = 'Discount applied to the transaction in USD',
        SALES.NET_ORDER_AMOUNT AS SALES.PURCHASE_AMOUNT - COALESCE(SALES.DISCOUNT_AMOUNT, 0)
            COMMENT = 'Transaction revenue net of discounts in USD',
        GRAND_TOTAL_REVENUE AS SUM(SALES.ORDER_AMOUNT)
            FIXED DIMENSIONS ()
            COMMENT = 'LOD scalar FIXED fact: grand total revenue across all guests and states'
    )
    DIMENSIONS (
        SALES.CUSTOMER_KEY AS SALES.CUSTOMER_ID
            COMMENT = 'Guest identifier on the ticket sale (local key for FIXED LOD)',
        SALES.PURCHASE_DATE AS SALES.PURCHASE_DATE
            WITH SYNONYMS = ('sale date', 'date')
            COMMENT = 'Calendar date the ticket was purchased',
        SALES.PURCHASE_MONTH AS SALES.PURCHASE_MONTH
            WITH SYNONYMS = ('month')
            COMMENT = 'First day of the purchase month',
        SALES.TICKET_CATEGORY AS SALES.TICKET_CATEGORY
            WITH SYNONYMS = ('pass type', 'category')
            COMMENT = 'Ticket category from the dbt seed'
            SAMPLE_VALUES ('day_pass', 'half_day', 'multi_day', 'season_pass')
            IS_ENUM,
        SALES.SALES_CHANNEL AS SALES.SALES_CHANNEL
            WITH SYNONYMS = ('channel')
            COMMENT = 'Booking channel for the ticket purchase'
            SAMPLE_VALUES ('online', 'partner', 'ticket_window')
            IS_ENUM
    )
    METRICS (
        -- MetricFlow simple metric equivalents (table-scoped)
        SALES.TOTAL_REVENUE AS SUM(SALES.PURCHASE_AMOUNT)
            WITH SYNONYMS = ('revenue', 'gross sales')
            COMMENT = 'Total gross ticket revenue in USD',
        SALES.TOTAL_DISCOUNTS AS SUM(COALESCE(SALES.DISCOUNT_AMOUNT, 0))
            WITH SYNONYMS = ('discounts')
            COMMENT = 'Total discounts applied in USD',
        SALES.TICKETS_SOLD AS SUM(SALES.QUANTITY)
            WITH SYNONYMS = ('units', 'quantity')
            COMMENT = 'Total number of lift tickets sold',
        SALES.SALE_COUNT AS COUNT(SALES.SALE_ID)
            WITH SYNONYMS = ('transactions', 'sales count')
            COMMENT = 'Number of ticket sale transactions',

        -- MetricFlow derived & ratio metric equivalents (view-scoped; usable by BI + Cortex AI)
        NET_REVENUE AS SALES.TOTAL_REVENUE - SALES.TOTAL_DISCOUNTS
            WITH SYNONYMS = ('net sales')
            COMMENT = 'Total revenue minus total discounts in USD',
        AVG_ORDER_VALUE AS DIV0(SALES.TOTAL_REVENUE, SALES.SALE_COUNT)
            WITH SYNONYMS = ('AOV', 'average sale')
            COMMENT = 'Average gross revenue per ticket sale transaction in USD',
        REVENUE_PER_GUEST AS DIV0(SALES.TOTAL_REVENUE, CUSTOMERS.GUEST_COUNT)
            WITH SYNONYMS = ('ARPU', 'revenue per customer')
            COMMENT = 'Gross revenue divided by distinct guests in the queried cohort',
        TICKETS_PER_GUEST AS DIV0(SALES.TICKETS_SOLD, CUSTOMERS.GUEST_COUNT)
            COMMENT = 'Average lift tickets sold per distinct guest in the queried cohort',
        DISCOUNT_RATE AS DIV0(SALES.TOTAL_DISCOUNTS, SALES.TOTAL_REVENUE)
            COMMENT = 'Discounts as a share of gross ticket revenue',

        -- MetricFlow cumulative metric replacement (window metric with PARTITION BY EXCLUDING)
        SALES.REVENUE_RUNNING_TOTAL AS SUM(SALES.TOTAL_REVENUE) OVER (
            PARTITION BY EXCLUDING SALES.PURCHASE_MONTH
            ORDER BY SALES.PURCHASE_MONTH
        )
            COMMENT = 'Cumulative running revenue over purchase months within each non-time slice',

        -- Level of Detail (LOD) metrics (Preview: SQL, BI, Streamlit, Semantic Studio)
        AVG_GUEST_LIFETIME_REVENUE AS AVG(
            SUM(SALES.ORDER_AMOUNT) FIXED DIMENSIONS (SALES.CUSTOMER_KEY)
        )
            COMMENT = 'LOD FIXED: average guest lifetime revenue (ignores query filters before LOD)',
        PCT_OF_GRAND_TOTAL_REVENUE AS DIV0(SUM(SALES.ORDER_AMOUNT), AVG(GRAND_TOTAL_REVENUE))
            COMMENT = 'LOD scalar FIXED (): share of grand total resort revenue',
        AVG_GUEST_REVENUE_IN_GROUP AS AVG(
            SUM(SALES.ORDER_AMOUNT) INCLUDE DIMENSIONS (SALES.CUSTOMER_KEY)
        )
            COMMENT = 'LOD INCLUDE: average revenue per guest inside the active query grain',
        PCT_OF_STATE_REVENUE_BY_CATEGORY AS DIV0(
            SUM(SALES.ORDER_AMOUNT),
            AVG(SUM(SALES.ORDER_AMOUNT) EXCLUDE DIMENSIONS (SALES.TICKET_CATEGORY))
        )
            COMMENT = 'LOD EXCLUDE: ticket category share of revenue within the remaining query dimensions'
    )
    COMMENT = 'DCM Layer 2: Core ticket sales domain semantic view composing SV_GUEST_ENTITIES with MetricFlow-parity, window, and LOD metrics'
    AI_SQL_GENERATION 'Round all currency totals to 2 decimal places. Revenue and discounts are in USD. Prefer NET_REVENUE when asked for net sales.'
    AI_QUESTION_CATEGORIZATION 'Categories: Revenue Performance, Guest Segmentation, Channel Mix, Discounting. Redirect PII requests to GOVERNANCE policy.'
    AI_VERIFIED_QUERIES (
        revenue_by_segment AS (
            QUESTION 'What is total revenue and tickets sold by customer segment?'
            ONBOARDING_QUESTION TRUE
            SQL 'SELECT * FROM SEMANTIC_VIEW({{db}}.SERVE.TICKET_SALES_ANALYTICS DIMENSIONS CUSTOMERS.CUSTOMER_SEGMENT METRICS SALES.TOTAL_REVENUE, SALES.TICKETS_SOLD) ORDER BY TOTAL_REVENUE DESC'
        ),
        net_revenue_and_aov_by_loyalty AS (
            QUESTION 'What are net revenue, average order value, and discount rate by loyalty tier?'
            ONBOARDING_QUESTION TRUE
            SQL 'SELECT * FROM SEMANTIC_VIEW({{db}}.SERVE.TICKET_SALES_ANALYTICS DIMENSIONS CUSTOMERS.LOYALTY_TIER METRICS SALES.TOTAL_REVENUE, NET_REVENUE, AVG_ORDER_VALUE, DISCOUNT_RATE) ORDER BY TOTAL_REVENUE DESC'
        )
    );

GRANT SELECT ON SEMANTIC VIEW {{db}}.SERVE.TICKET_SALES_ANALYTICS
    TO DATABASE ROLE {{db}}.MARTS_READ;

----------------------------------------------------------------------
-- LAYER 3a: Executive Revenue Perspective (Diamond Selective IMPORTS + VQR INCLUDE)
----------------------------------------------------------------------
DEFINE SEMANTIC VIEW {{db}}.SERVE.SV_EXEC_REVENUE_PERSPECTIVE
    IMPORTS (
        {{db}}.SERVE.SV_GUEST_ENTITIES
            DIMENSIONS (CUSTOMERS.CUSTOMER_SEGMENT, CUSTOMERS.LOYALTY_TIER, CUSTOMERS.HOME_STATE)
            METRICS (CUSTOMERS.GUEST_COUNT),
        {{db}}.SERVE.TICKET_SALES_ANALYTICS
            DIMENSIONS (SALES.CUSTOMER_KEY, SALES.PURCHASE_MONTH)
            METRICS (
                SALES.TOTAL_REVENUE,
                NET_REVENUE,
                AVG_ORDER_VALUE,
                REVENUE_PER_GUEST,
                DISCOUNT_RATE,
                PCT_OF_GRAND_TOTAL_REVENUE,
                AVG_GUEST_LIFETIME_REVENUE,
                AVG_GUEST_REVENUE_IN_GROUP
            )
            AI_SQL_GENERATION INCLUDE
            AI_QUESTION_CATEGORIZATION IGNORE
            AI_VERIFIED_QUERIES INCLUDE
    )
    COMMENT = 'DCM Layer 3 Perspective: Curated executive revenue & loyalty KPI surface (selective diamond import)'
    AI_QUESTION_CATEGORIZATION 'Executive KPI categories: Monthly Revenue Trend, Loyalty Tier Economics, Segment Share.'
    AI_VERIFIED_QUERIES (
        monthly_exec_kpi_summary AS (
            QUESTION 'Show monthly gross revenue, net revenue, and average order value.'
            ONBOARDING_QUESTION TRUE
            SQL 'SELECT * FROM SEMANTIC_VIEW({{db}}.SERVE.SV_EXEC_REVENUE_PERSPECTIVE DIMENSIONS SALES.PURCHASE_MONTH METRICS SALES.TOTAL_REVENUE, NET_REVENUE, AVG_ORDER_VALUE) ORDER BY PURCHASE_MONTH'
        )
    );

GRANT SELECT ON SEMANTIC VIEW {{db}}.SERVE.SV_EXEC_REVENUE_PERSPECTIVE
    TO DATABASE ROLE {{db}}.MARTS_READ;

----------------------------------------------------------------------
-- LAYER 3b: Regional Ops Perspective (Diamond Selective IMPORTS + VQR IGNORE)
----------------------------------------------------------------------
DEFINE SEMANTIC VIEW {{db}}.SERVE.SV_REGIONAL_OPS_PERSPECTIVE
    IMPORTS (
        {{db}}.SERVE.SV_GUEST_ENTITIES
            DIMENSIONS (CUSTOMERS.HOME_STATE, CUSTOMERS.CUSTOMER_SEGMENT),
        {{db}}.SERVE.TICKET_SALES_ANALYTICS
            DIMENSIONS (
                SALES.PURCHASE_DATE,
                SALES.PURCHASE_MONTH,
                SALES.SALES_CHANNEL,
                SALES.TICKET_CATEGORY
            )
            METRICS (
                SALES.TOTAL_REVENUE,
                SALES.TICKETS_SOLD,
                SALES.SALE_COUNT,
                TICKETS_PER_GUEST,
                PCT_OF_STATE_REVENUE_BY_CATEGORY
            )
            AI_SQL_GENERATION INCLUDE
            AI_QUESTION_CATEGORIZATION IGNORE
            AI_VERIFIED_QUERIES IGNORE
    )
    COMMENT = 'DCM Layer 3 Perspective: Regional ticket volume, booking channel mix, and category share surface'
    AI_SQL_GENERATION 'Default operational breakdowns by HOME_STATE, SALES_CHANNEL, and TICKET_CATEGORY.'
    AI_QUESTION_CATEGORIZATION 'Regional Ops categories: Channel Volume, State Pass Mix, Daily Window Traffic.'
    AI_VERIFIED_QUERIES (
        channel_volume_by_state AS (
            QUESTION 'How many tickets were sold by state and booking channel?'
            ONBOARDING_QUESTION TRUE
            SQL 'SELECT * FROM SEMANTIC_VIEW({{db}}.SERVE.SV_REGIONAL_OPS_PERSPECTIVE DIMENSIONS CUSTOMERS.HOME_STATE, SALES.SALES_CHANNEL METRICS SALES.TICKETS_SOLD, SALES.TOTAL_REVENUE) ORDER BY TICKETS_SOLD DESC'
        )
    );

GRANT SELECT ON SEMANTIC VIEW {{db}}.SERVE.SV_REGIONAL_OPS_PERSPECTIVE
    TO DATABASE ROLE {{db}}.MARTS_READ;
{% endif %}
