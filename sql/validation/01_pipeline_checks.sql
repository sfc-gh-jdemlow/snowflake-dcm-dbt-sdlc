-- sql/validation/01_pipeline_checks.sql  [both DCM and dbt]
-- Does data flow RAW (DCM contract, COPY INTO) -> dbt marts -> dbt report without loss?
-- Run by `scripts/demo.sh validate` (snow sql -D db, transformer_role, wh, ...).
-- Every row: CHECK_NAME, STATUS (PASS | WARN | SKIP | FAIL), DETAIL. SKIP = no data loaded
-- yet (a fresh environment); WARN = expected during a staged change; only FAIL fails.

USE SECONDARY ROLES NONE;
USE ROLE <% transformer_role %>;
USE WAREHOUSE <% wh %>;

WITH raw_sales AS (
    SELECT COUNT(*) AS n, SUM(PURCHASE_AMOUNT) AS revenue FROM <% db %>.RAW.TICKET_SALES
), fct AS (
    SELECT COUNT(*) AS n, SUM(PURCHASE_AMOUNT) AS revenue FROM <% db %>.MARTS.FCT_TICKET_SALES
), rpt AS (
    SELECT SUM(SALES_COUNT) AS n, SUM(REVENUE) AS revenue FROM <% db %>.REPORTING.RPT_REVENUE_BY_SEGMENT_MONTHLY
), customers AS (
    SELECT (SELECT COUNT(*) FROM <% db %>.RAW.CUSTOMERS) AS raw_n,
           (SELECT COUNT(*) FROM <% db %>.MARTS.DIM_CUSTOMERS) AS dim_n
), freshness AS (
    SELECT DATEDIFF('hour', MAX(_LOADED_AT), CURRENT_TIMESTAMP()) AS hours_old FROM <% db %>.RAW.TICKET_SALES
), loyalty AS (
    -- COUNT(CASE ...) returns 0 on an empty input; COUNT_IF over zero rows came back NULL here.
    SELECT
        COUNT(CASE WHEN TABLE_SCHEMA = 'RAW' AND TABLE_NAME = 'CUSTOMERS' THEN 1 END) AS in_raw,
        COUNT(CASE WHEN TABLE_SCHEMA = 'MARTS' AND TABLE_NAME = 'DIM_CUSTOMERS' THEN 1 END) AS in_dim,
        COUNT(CASE WHEN TABLE_SCHEMA = 'REPORTING' AND TABLE_NAME = 'RPT_REVENUE_BY_LOYALTY_TIER' THEN 1 END) AS in_rpt
    FROM <% db %>.INFORMATION_SCHEMA.COLUMNS
    WHERE COLUMN_NAME = 'LOYALTY_TIER'
)
SELECT 'raw_rows_reach_fct' AS CHECK_NAME,
       CASE WHEN raw_sales.n = 0 THEN 'SKIP' WHEN raw_sales.n = fct.n THEN 'PASS' ELSE 'FAIL' END AS STATUS,
       'RAW.TICKET_SALES=' || raw_sales.n || ' MARTS.FCT_TICKET_SALES=' || fct.n AS DETAIL
FROM raw_sales, fct
UNION ALL
SELECT 'raw_revenue_equals_fct_revenue',
       CASE WHEN raw_sales.n = 0 THEN 'SKIP' WHEN raw_sales.revenue = fct.revenue THEN 'PASS' ELSE 'FAIL' END,
       'RAW=' || COALESCE(raw_sales.revenue::VARCHAR, 'none') || ' FCT=' || COALESCE(fct.revenue::VARCHAR, 'none')
FROM raw_sales, fct
UNION ALL
SELECT 'fct_reconciles_to_report',
       CASE WHEN fct.n = 0 THEN 'SKIP' WHEN fct.n = rpt.n AND fct.revenue = rpt.revenue THEN 'PASS' ELSE 'FAIL' END,
       'FCT sales=' || fct.n || ' revenue=' || COALESCE(fct.revenue::VARCHAR, 'none')
           || ' | RPT sales=' || COALESCE(rpt.n::VARCHAR, 'none') || ' revenue=' || COALESCE(rpt.revenue::VARCHAR, 'none')
FROM fct, rpt
UNION ALL
SELECT 'every_guest_in_dim_customers',
       CASE WHEN raw_n = 0 THEN 'SKIP' WHEN raw_n = dim_n THEN 'PASS' ELSE 'FAIL' END,
       'RAW.CUSTOMERS=' || raw_n || ' MARTS.DIM_CUSTOMERS=' || dim_n
FROM customers
UNION ALL
SELECT 'raw_sales_freshness',
       CASE WHEN hours_old IS NULL THEN 'SKIP'
            WHEN hours_old <= 24 * 7 THEN 'PASS'
            WHEN hours_old <= 24 * 30 THEN 'WARN'
            ELSE 'FAIL' END,
       COALESCE('newest _LOADED_AT is ' || hours_old || ' hour(s) old (<=7d PASS, <=30d WARN, >30d FAIL)', 'no rows loaded yet')
FROM freshness
UNION ALL
-- Expand -> adopt: once DCM adds LOYALTY_TIER to RAW, dbt must carry it to the dimension and
-- the loyalty report. None of them has it before the expand PR (PASS); between the DCM expand
-- and the dbt adopt PR the gap is expected, so it is a WARN, not a failure.
SELECT 'loyalty_tier_adopted_end_to_end',
       CASE WHEN (in_raw = 0 AND in_dim = 0 AND in_rpt = 0) OR (in_raw = 1 AND in_dim = 1 AND in_rpt = 1) THEN 'PASS'
            WHEN in_raw = 1 THEN 'WARN' ELSE 'FAIL' END,
       'LOYALTY_TIER present in RAW.CUSTOMERS=' || in_raw || ' MARTS.DIM_CUSTOMERS=' || in_dim
           || ' REPORTING.RPT_REVENUE_BY_LOYALTY_TIER=' || in_rpt
           || IFF(in_raw = 1 AND (in_dim = 0 OR in_rpt = 0), ' (expand phase: dbt has not adopted it yet)', '')
FROM loyalty;
