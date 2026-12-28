{{ config(materialized='semantic_view', copy_grants=true) }}

IMPORTS (
    {{ ref('sv_guest_entities') }}
        DIMENSIONS (CUSTOMERS.CUSTOMER_SEGMENT, CUSTOMERS.LOYALTY_TIER, CUSTOMERS.HOME_STATE)
        METRICS (CUSTOMERS.GUEST_COUNT),
    {{ ref('ticket_sales_analytics') }}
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
COMMENT = 'dbt Layer 3 Perspective: Curated executive revenue & loyalty KPI surface (selective diamond import)'
AI_QUESTION_CATEGORIZATION 'Executive KPI categories: Monthly Revenue Trend, Loyalty Tier Economics, Segment Share.'
AI_VERIFIED_QUERIES (
    monthly_exec_kpi_summary AS (
        QUESTION 'Show monthly gross revenue, net revenue, and average order value.'
        ONBOARDING_QUESTION TRUE
        SQL 'SELECT * FROM SEMANTIC_VIEW({{ this }} DIMENSIONS SALES.PURCHASE_MONTH METRICS SALES.TOTAL_REVENUE, NET_REVENUE, AVG_ORDER_VALUE) ORDER BY PURCHASE_MONTH'
    )
)
