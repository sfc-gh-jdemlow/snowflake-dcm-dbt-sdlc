-- Singular dbt test: verifies the composed Executive Perspective Semantic View
-- reconciles to the penny against MARTS.FCT_TICKET_SALES and its scalar FIXED ()
-- grand-total shares sum to 1.0000.
WITH sv AS (
    SELECT
        SUM(TOTAL_REVENUE) AS sv_revenue,
        SUM(PCT_OF_GRAND_TOTAL_REVENUE) AS share_sum
    FROM SEMANTIC_VIEW(
        {{ ref('sv_exec_revenue_perspective') }}
        DIMENSIONS CUSTOMERS.LOYALTY_TIER
        METRICS SALES.TOTAL_REVENUE, PCT_OF_GRAND_TOTAL_REVENUE
    )
),
base AS (
    SELECT SUM(PURCHASE_AMOUNT) AS base_revenue
    FROM {{ ref('fct_ticket_sales') }}
)
SELECT
    sv.sv_revenue,
    base.base_revenue,
    sv.share_sum
FROM sv
CROSS JOIN base
WHERE sv.sv_revenue <> base.base_revenue
   OR ABS(sv.share_sum - 1.0) >= 0.0001
