{{ config(materialized='semantic_view', copy_grants=true) }}

IMPORTS (
    {{ ref('sv_guest_entities') }}
)
TABLES (
    SALES AS {{ ref('fct_ticket_sales') }}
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
        COMMENT = 'Guest identifier on the ticket sale (local key for FIXED/INCLUDE LOD)',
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

    SALES.REVENUE_RUNNING_TOTAL AS SUM(SALES.TOTAL_REVENUE) OVER (
        PARTITION BY EXCLUDING SALES.PURCHASE_MONTH
        ORDER BY SALES.PURCHASE_MONTH
    )
        COMMENT = 'Cumulative running revenue over purchase months within each non-time slice',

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
COMMENT = 'dbt Layer 2: Core ticket sales domain semantic view composing SV_GUEST_ENTITIES with MetricFlow-parity, window, and LOD metrics'
AI_SQL_GENERATION 'Round all currency totals to 2 decimal places. Revenue and discounts are in USD. Prefer NET_REVENUE when asked for net sales.'
AI_QUESTION_CATEGORIZATION 'Categories: Revenue Performance, Guest Segmentation, Channel Mix, Discounting. Redirect PII requests to GOVERNANCE policy.'
AI_VERIFIED_QUERIES (
    revenue_by_segment AS (
        QUESTION 'What is total revenue and tickets sold by customer segment?'
        ONBOARDING_QUESTION TRUE
        SQL 'SELECT * FROM SEMANTIC_VIEW({{ this }} DIMENSIONS CUSTOMERS.CUSTOMER_SEGMENT METRICS SALES.TOTAL_REVENUE, SALES.TICKETS_SOLD) ORDER BY TOTAL_REVENUE DESC'
    ),
    net_revenue_and_aov_by_loyalty AS (
        QUESTION 'What are net revenue, average order value, and discount rate by loyalty tier?'
        ONBOARDING_QUESTION TRUE
        SQL 'SELECT * FROM SEMANTIC_VIEW({{ this }} DIMENSIONS CUSTOMERS.LOYALTY_TIER METRICS SALES.TOTAL_REVENUE, NET_REVENUE, AVG_ORDER_VALUE, DISCOUNT_RATE) ORDER BY TOTAL_REVENUE DESC'
    )
)
