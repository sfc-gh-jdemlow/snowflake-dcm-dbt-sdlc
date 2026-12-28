{{ config(materialized='semantic_view', copy_grants=true) }}

IMPORTS (
    {{ ref('sv_guest_entities') }}
        DIMENSIONS (CUSTOMERS.HOME_STATE, CUSTOMERS.CUSTOMER_SEGMENT),
    {{ ref('ticket_sales_analytics') }}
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
COMMENT = 'dbt Layer 3 Perspective: Regional ticket volume, booking channel mix, and category share surface'
AI_SQL_GENERATION 'Default operational breakdowns by HOME_STATE, SALES_CHANNEL, and TICKET_CATEGORY.'
AI_QUESTION_CATEGORIZATION 'Regional Ops categories: Channel Volume, State Pass Mix, Daily Window Traffic.'
AI_VERIFIED_QUERIES (
    channel_volume_by_state AS (
        QUESTION 'How many tickets were sold by state and booking channel?'
        ONBOARDING_QUESTION TRUE
        SQL 'SELECT * FROM SEMANTIC_VIEW({{ this }} DIMENSIONS CUSTOMERS.HOME_STATE, SALES.SALES_CHANNEL METRICS SALES.TICKETS_SOLD, SALES.TOTAL_REVENUE) ORDER BY TICKETS_SOLD DESC'
    )
)
