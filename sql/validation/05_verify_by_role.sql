-- sql/validation/05_verify_by_role.sql  [DCM]
-- Side-by-side role verification across RAW, MARTS, and SERVE (mirrors "Verify Masking by
-- Role" in Snowflake's DCM governance guide). Runs under TRANSFORMER, STEWARD, and ANALYST
-- with secondary roles disabled; `scripts/demo.sh verify-roles` also includes PII_READER in
-- DEV and CI (skipped in PROD, where the service user never holds PII_READER).

USE SECONDARY ROLES NONE;

USE ROLE <% transformer_role %>;
USE WAREHOUSE <% wh %>;
SELECT 'role_view_transformer' AS CHECK_NAME,
       IFF(COUNT(*) > 0, 'PASS', 'SKIP') AS STATUS,
       'RAW.CUSTOMERS rows=' || COUNT(*) || ' states=' || COUNT(DISTINCT HOME_STATE)
           || ' sample_first=' || COALESCE(MIN(FIRST_NAME), 'none')
           || ' sample_email=' || COALESCE(MIN(EMAIL), 'none') AS DETAIL
FROM <% db %>.RAW.CUSTOMERS;

USE ROLE <% steward_role %>;
USE WAREHOUSE <% wh %>;
SELECT 'role_view_steward_raw' AS CHECK_NAME,
       IFF(COUNT(*) > 0, 'PASS', 'SKIP') AS STATUS,
       'RAW.CUSTOMERS rows=' || COUNT(*)
           || ' states=(' || COALESCE(LISTAGG(DISTINCT HOME_STATE, ',') WITHIN GROUP (ORDER BY HOME_STATE), 'none') || ')'
           || ' sample_first=' || COALESCE(MIN(FIRST_NAME), 'none')
           || ' sample_email=' || COALESCE(MIN(EMAIL), 'none') AS DETAIL
FROM <% db %>.RAW.CUSTOMERS
UNION ALL
SELECT 'role_view_steward_serve',
       IFF(COUNT(*) > 0, 'PASS', 'SKIP'),
       'SERVE.DAILY_REVENUE rows=' || COUNT(*)
           || ' states=(' || COALESCE(LISTAGG(DISTINCT HOME_STATE, ',') WITHIN GROUP (ORDER BY HOME_STATE), 'none') || ')'
FROM <% db %>.SERVE.DAILY_REVENUE;

USE ROLE <% analyst_role %>;
USE WAREHOUSE <% wh %>;
SELECT 'role_view_analyst_marts' AS CHECK_NAME,
       IFF(COUNT(*) > 0, 'PASS', 'SKIP') AS STATUS,
       'MARTS.DIM_CUSTOMERS rows=' || COUNT(*) || ' states=' || COUNT(DISTINCT HOME_STATE)
           || ' (no RAW access; email_domain=' || COALESCE(MIN(EMAIL_DOMAIN), 'none') || ')' AS DETAIL
FROM <% db %>.MARTS.DIM_CUSTOMERS
UNION ALL
SELECT 'role_view_analyst_serve_dt',
       IFF(COUNT(*) > 0, 'PASS', 'SKIP'),
       'SERVE.DAILY_REVENUE rows=' || COUNT(*) || ' states=' || COUNT(DISTINCT HOME_STATE)
           || ' total_rev=' || COALESCE(SUM(REVENUE)::VARCHAR, '0')
FROM <% db %>.SERVE.DAILY_REVENUE
UNION ALL
SELECT 'role_view_analyst_semantic_view',
       IFF(COUNT(*) > 0, 'PASS', 'SKIP'),
       'SEMANTIC_VIEW TICKET_SALES_ANALYTICS segments=' || COUNT(*)
           || ' total_rev=' || COALESCE(SUM(TOTAL_REVENUE)::VARCHAR, '0')
FROM SEMANTIC_VIEW(
    <% db %>.SERVE.TICKET_SALES_ANALYTICS
    DIMENSIONS CUSTOMERS.CUSTOMER_SEGMENT
    METRICS SALES.TOTAL_REVENUE, SALES.TICKETS_SOLD
)
UNION ALL
SELECT 'role_view_analyst_exec_perspective',
       IFF(COUNT(*) > 0, 'PASS', 'SKIP'),
       'SV_EXEC_REVENUE_PERSPECTIVE tiers=' || COUNT(*)
           || ' total_rev=' || COALESCE(SUM(TOTAL_REVENUE)::VARCHAR, '0')
           || ' share_sum=' || COALESCE(ROUND(SUM(PCT_OF_GRAND_TOTAL_REVENUE), 4)::VARCHAR, '0')
FROM SEMANTIC_VIEW(
    <% db %>.SERVE.SV_EXEC_REVENUE_PERSPECTIVE
    DIMENSIONS CUSTOMERS.LOYALTY_TIER
    METRICS SALES.TOTAL_REVENUE, PCT_OF_GRAND_TOTAL_REVENUE
);
