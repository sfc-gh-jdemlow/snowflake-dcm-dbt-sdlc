-- sql/validation/06_semantic_views_checks.sql  [DCM]
-- Automated late-binding CI & numeric parity checks for the 3-layer Composable Semantic Views
-- and Level of Detail (LOD) metrics in 08_semantic_views.sql.
--
-- Why this suite matters: Composable semantic views are late-bound (upstream drops fail only
-- at query/describe time with 000904, and there is no dedicated VALIDATE SEMANTIC VIEW DDL).
-- Running DESC MODE = EXPANDED + MODE = COMPACT and live queries across all 4 views in CI
-- catches any upstream drift before PROD.

USE SECONDARY ROLES NONE;

USE ROLE <% transformer_role %>;
USE WAREHOUSE <% wh %>;

-- 1. All 4 semantic views exist and composed views expose non-empty imports metadata.
SHOW SEMANTIC VIEWS IN SCHEMA <% db %>.SERVE;
SELECT 'sv_all_four_composable_views_present' AS CHECK_NAME,
       IFF(
           COUNT_IF("name" IN ('SV_GUEST_ENTITIES', 'TICKET_SALES_ANALYTICS', 'SV_EXEC_REVENUE_PERSPECTIVE', 'SV_REGIONAL_OPS_PERSPECTIVE')) = 4
           AND COUNT_IF("name" IN ('TICKET_SALES_ANALYTICS', 'SV_EXEC_REVENUE_PERSPECTIVE', 'SV_REGIONAL_OPS_PERSPECTIVE') AND ARRAY_SIZE("imports") > 0) = 3,
           'PASS', 'FAIL'
       ) AS STATUS,
       LISTAGG("name" || ' imports=' || ARRAY_SIZE("imports")::VARCHAR, '; ') WITHIN GROUP (ORDER BY "name") AS DETAIL
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

-- 2. Late-binding validation: DESC MODE = EXPANDED and MODE = COMPACT resolve cleanly on all 4 views.
EXECUTE IMMEDIATE $$
DECLARE
    v_ok INTEGER DEFAULT 0;
    v_err VARCHAR DEFAULT '';
    res RESULTSET;
BEGIN
    BEGIN
        DESC SEMANTIC VIEW <% db %>.SERVE.SV_GUEST_ENTITIES MODE = EXPANDED;
        DESC SEMANTIC VIEW <% db %>.SERVE.TICKET_SALES_ANALYTICS MODE = COMPACT;
        DESC SEMANTIC VIEW <% db %>.SERVE.TICKET_SALES_ANALYTICS MODE = EXPANDED;
        DESC SEMANTIC VIEW <% db %>.SERVE.SV_EXEC_REVENUE_PERSPECTIVE MODE = COMPACT;
        DESC SEMANTIC VIEW <% db %>.SERVE.SV_EXEC_REVENUE_PERSPECTIVE MODE = EXPANDED;
        DESC SEMANTIC VIEW <% db %>.SERVE.SV_REGIONAL_OPS_PERSPECTIVE MODE = COMPACT;
        DESC SEMANTIC VIEW <% db %>.SERVE.SV_REGIONAL_OPS_PERSPECTIVE MODE = EXPANDED;
        v_ok := 1;
    EXCEPTION
        WHEN OTHER THEN v_err := SQLERRM;
    END;
    res := (SELECT 'sv_late_binding_desc_compact_and_expanded' AS CHECK_NAME,
                   IFF(:v_ok = 1, 'PASS', 'FAIL') AS STATUS,
                   IFF(:v_ok = 1, 'all 4 semantic views passed COMPACT + EXPANDED describe (0 late-binding errors)', :v_err) AS DETAIL);
    RETURN TABLE(res);
END;
$$;

-- Consumer-side parity & LOD math checks run strictly as ANALYST (least privilege).
USE ROLE <% analyst_role %>;
USE WAREHOUSE <% wh %>;

-- 3. Standard SQL (SELECT dim, AGG(metric) FROM sv) matches FROM SEMANTIC_VIEW(...) and MARTS to the penny.
WITH sv_clause AS (
    SELECT SUM(TOTAL_REVENUE) AS rev, COUNT(*) AS segs
    FROM SEMANTIC_VIEW(
        <% db %>.SERVE.TICKET_SALES_ANALYTICS
        DIMENSIONS CUSTOMERS.CUSTOMER_SEGMENT
        METRICS SALES.TOTAL_REVENUE
    )
),
std_sql AS (
    SELECT SUM(rev) AS rev, COUNT(*) AS segs
    FROM (
        SELECT CUSTOMER_SEGMENT, AGG(TOTAL_REVENUE) AS rev
        FROM <% db %>.SERVE.TICKET_SALES_ANALYTICS
        GROUP BY CUSTOMER_SEGMENT
    )
),
marts_base AS (
    SELECT SUM(PURCHASE_AMOUNT) AS rev FROM <% db %>.MARTS.FCT_TICKET_SALES
)
SELECT 'sv_standard_sql_matches_semantic_view_and_marts' AS CHECK_NAME,
       IFF(sv_clause.rev = std_sql.rev AND sv_clause.rev = marts_base.rev AND sv_clause.segs = 7, 'PASS', 'FAIL') AS STATUS,
       'SEMANTIC_VIEW=' || sv_clause.rev || ' standard_SQL=' || std_sql.rev || ' MARTS=' || marts_base.rev || ' segs=' || sv_clause.segs AS DETAIL
FROM sv_clause, std_sql, marts_base;

-- 4. MetricFlow-parity derived & ratio metrics reconcile exactly.
WITH m AS (
    SELECT *
    FROM SEMANTIC_VIEW(
        <% db %>.SERVE.TICKET_SALES_ANALYTICS
        METRICS SALES.TOTAL_REVENUE, SALES.TOTAL_DISCOUNTS, SALES.SALE_COUNT, CUSTOMERS.GUEST_COUNT,
                NET_REVENUE, AVG_ORDER_VALUE, REVENUE_PER_GUEST, DISCOUNT_RATE
    )
)
SELECT 'sv_metricflow_parity_derived_and_ratio_metrics' AS CHECK_NAME,
       IFF(
           NET_REVENUE = TOTAL_REVENUE - TOTAL_DISCOUNTS
           AND ABS(AVG_ORDER_VALUE - (TOTAL_REVENUE / SALE_COUNT)) < 0.01
           AND ABS(REVENUE_PER_GUEST - (TOTAL_REVENUE / GUEST_COUNT)) < 0.01
           AND ABS(DISCOUNT_RATE - (TOTAL_DISCOUNTS / TOTAL_REVENUE)) < 0.0001,
           'PASS', 'FAIL'
       ) AS STATUS,
       'net=' || NET_REVENUE || ' aov=' || ROUND(AVG_ORDER_VALUE, 2)
           || ' rev_per_guest=' || ROUND(REVENUE_PER_GUEST, 2)
           || ' disc_rate=' || ROUND(DISCOUNT_RATE, 4) AS DETAIL
FROM m;

-- 5. MetricFlow cumulative metric replacement (window metric with PARTITION BY EXCLUDING).
WITH running AS (
    SELECT PURCHASE_MONTH, TOTAL_REVENUE, REVENUE_RUNNING_TOTAL
    FROM SEMANTIC_VIEW(
        <% db %>.SERVE.TICKET_SALES_ANALYTICS
        DIMENSIONS SALES.PURCHASE_MONTH
        METRICS SALES.TOTAL_REVENUE, SALES.REVENUE_RUNNING_TOTAL
    )
)
SELECT 'sv_metricflow_parity_window_running_total' AS CHECK_NAME,
       IFF(MAX(REVENUE_RUNNING_TOTAL) = SUM(TOTAL_REVENUE) AND COUNT(*) > 1, 'PASS', 'FAIL') AS STATUS,
       'months=' || COUNT(*) || ' max_running_total=' || MAX(REVENUE_RUNNING_TOTAL) || ' sum_rev=' || SUM(TOTAL_REVENUE) AS DETAIL
FROM running;

-- 6. LOD scalar FIXED (): PCT_OF_GRAND_TOTAL_REVENUE sums to 1.0000 across all customer segments.
WITH shares AS (
    SELECT SUM(PCT_OF_GRAND_TOTAL_REVENUE) AS total_share, COUNT(*) AS segs
    FROM SEMANTIC_VIEW(
        <% db %>.SERVE.TICKET_SALES_ANALYTICS
        DIMENSIONS CUSTOMERS.CUSTOMER_SEGMENT
        METRICS PCT_OF_GRAND_TOTAL_REVENUE
    )
)
SELECT 'sv_lod_fixed_grand_total_sums_to_one' AS CHECK_NAME,
       IFF(ABS(total_share - 1.0) < 0.0001 AND segs = 7, 'PASS', 'FAIL') AS STATUS,
       'sum_of_segment_shares=' || ROUND(total_share, 6) || ' across ' || segs || ' segments' AS DETAIL
FROM shares;

-- 7. LOD FIXED filter semantics: filtering to CO keeps the grand-total denominator across ALL states (< 1.0).
WITH co_share AS (
    SELECT TOTAL_REVENUE, PCT_OF_GRAND_TOTAL_REVENUE
    FROM SEMANTIC_VIEW(
        <% db %>.SERVE.TICKET_SALES_ANALYTICS
        DIMENSIONS CUSTOMERS.HOME_STATE
        METRICS SALES.TOTAL_REVENUE, PCT_OF_GRAND_TOTAL_REVENUE
        WHERE CUSTOMERS.HOME_STATE = 'CO'
    )
),
all_rev AS (
    SELECT SUM(PURCHASE_AMOUNT) AS total_rev FROM <% db %>.MARTS.FCT_TICKET_SALES
)
SELECT 'sv_lod_fixed_filter_independence' AS CHECK_NAME,
       IFF(
           co_share.PCT_OF_GRAND_TOTAL_REVENUE < 1.0
           AND ABS(co_share.PCT_OF_GRAND_TOTAL_REVENUE - (co_share.TOTAL_REVENUE / all_rev.total_rev)) < 0.0001,
           'PASS', 'FAIL'
       ) AS STATUS,
       'CO rev=' || co_share.TOTAL_REVENUE || ' fixed_share=' || ROUND(co_share.PCT_OF_GRAND_TOTAL_REVENUE, 6)
           || ' expected=' || ROUND(co_share.TOTAL_REVENUE / all_rev.total_rev, 6) AS DETAIL
FROM co_share, all_rev;

-- 8. LOD INCLUDE DIMENSIONS (CUSTOMERS.CUSTOMER_ID): matches independent per-guest SQL average by loyalty tier.
WITH sv_incl AS (
    SELECT LOYALTY_TIER, AVG_GUEST_REVENUE_IN_GROUP
    FROM SEMANTIC_VIEW(
        <% db %>.SERVE.SV_EXEC_REVENUE_PERSPECTIVE
        DIMENSIONS CUSTOMERS.LOYALTY_TIER
        METRICS AVG_GUEST_REVENUE_IN_GROUP
    )
),
sql_check AS (
    SELECT LOYALTY_TIER, AVG(cust_rev) AS expected_avg
    FROM (
        SELECT c.LOYALTY_TIER, c.CUSTOMER_ID, SUM(s.PURCHASE_AMOUNT) AS cust_rev
        FROM <% db %>.MARTS.FCT_TICKET_SALES AS s
        INNER JOIN <% db %>.MARTS.DIM_CUSTOMERS AS c ON s.CUSTOMER_ID = c.CUSTOMER_ID
        GROUP BY c.LOYALTY_TIER, c.CUSTOMER_ID
    )
    GROUP BY LOYALTY_TIER
)
SELECT 'sv_lod_include_avg_guest_rev_matches_sql' AS CHECK_NAME,
       IFF(COUNT(*) = 4 AND MAX(ABS(sv_incl.AVG_GUEST_REVENUE_IN_GROUP - sql_check.expected_avg)) < 0.01, 'PASS', 'FAIL') AS STATUS,
       'tiers=' || COUNT(*) || ' max_diff=' || ROUND(MAX(ABS(sv_incl.AVG_GUEST_REVENUE_IN_GROUP - sql_check.expected_avg)), 6) AS DETAIL
FROM sv_incl
INNER JOIN sql_check ON sv_incl.LOYALTY_TIER = sql_check.LOYALTY_TIER;

-- 9. LOD EXCLUDE DIMENSIONS (SALES.TICKET_CATEGORY): category shares sum to 1.0000 inside every HOME_STATE.
WITH state_cat AS (
    SELECT HOME_STATE, SUM(PCT_OF_STATE_REVENUE_BY_CATEGORY) AS state_share_sum
    FROM SEMANTIC_VIEW(
        <% db %>.SERVE.SV_REGIONAL_OPS_PERSPECTIVE
        DIMENSIONS CUSTOMERS.HOME_STATE, SALES.TICKET_CATEGORY
        METRICS PCT_OF_STATE_REVENUE_BY_CATEGORY
    )
    GROUP BY HOME_STATE
)
SELECT 'sv_lod_exclude_category_share_sums_to_one_per_state' AS CHECK_NAME,
       IFF(COUNT(*) = 10 AND MAX(ABS(state_share_sum - 1.0)) < 0.0001, 'PASS', 'FAIL') AS STATUS,
       'states=' || COUNT(*) || ' max_deviation_from_1=' || ROUND(MAX(ABS(state_share_sum - 1.0)), 6) AS DETAIL
FROM state_cat;

-- 10. Selective Perspective isolation: SV_REGIONAL_OPS_PERSPECTIVE must refuse un-imported NET_REVENUE.
EXECUTE IMMEDIATE $$
DECLARE
    msg VARCHAR DEFAULT 'query succeeded unexpectedly';
    res RESULTSET;
BEGIN
    BEGIN
        SELECT * FROM SEMANTIC_VIEW(
            <% db %>.SERVE.SV_REGIONAL_OPS_PERSPECTIVE
            DIMENSIONS CUSTOMERS.HOME_STATE
            METRICS NET_REVENUE
        );
    EXCEPTION
        WHEN OTHER THEN msg := 'refused: ' || SQLERRM;
    END;
    res := (SELECT 'sv_perspective_selective_surface_isolation' AS CHECK_NAME,
                   IFF(STARTSWITH(:msg, 'refused'), 'PASS', 'FAIL') AS STATUS,
                   LEFT(:msg, 180) AS DETAIL);
    RETURN TABLE(res);
END;
$$;
