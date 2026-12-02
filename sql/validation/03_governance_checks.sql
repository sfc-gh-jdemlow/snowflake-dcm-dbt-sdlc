-- sql/validation/03_governance_checks.sql  [DCM]
-- Verifies masking policies, tag-based masking, row access policies (on RAW and downstream
-- Dynamic Tables), DATA_DOMAIN tags on dbt marts, and end-to-end Horizon lineage. Each block
-- switches into one functional role with secondary roles OFF.

USE SECONDARY ROLES NONE;

USE ROLE <% deployer_role %>;
USE WAREHOUSE <% wh %>;
SET deployer_customer_count = (SELECT COUNT(*) FROM <% db %>.RAW.CUSTOMERS);

SELECT 'masking_policy_on_four_pii_columns' AS CHECK_NAME,
       IFF(COUNT(*) = 4 AND COUNT_IF(POLICY_NAME = 'PII_STRING_MASK') = 4, 'PASS', 'FAIL') AS STATUS,
       LISTAGG(REF_COLUMN_NAME || '->' || POLICY_NAME, ', ') WITHIN GROUP (ORDER BY REF_COLUMN_NAME) AS DETAIL
FROM TABLE(<% db %>.INFORMATION_SCHEMA.POLICY_REFERENCES(
    REF_ENTITY_NAME => '<% db %>.RAW.CUSTOMERS', REF_ENTITY_DOMAIN => 'table'))
WHERE POLICY_KIND = 'MASKING_POLICY' AND REF_COLUMN_NAME IS NOT NULL
UNION ALL
SELECT 'row_access_policy_on_customers',
       IFF(COUNT(*) = 1 AND COUNT_IF(POLICY_NAME = 'CUSTOMER_REGION_FILTER') = 1, 'PASS', 'FAIL'),
       COALESCE(LISTAGG(POLICY_NAME || ' ON (' || REF_ARG_COLUMN_NAMES || ')', ', '), 'none')
FROM TABLE(<% db %>.INFORMATION_SCHEMA.POLICY_REFERENCES(
    REF_ENTITY_NAME => '<% db %>.RAW.CUSTOMERS', REF_ENTITY_DOMAIN => 'table'))
WHERE POLICY_KIND = 'ROW_ACCESS_POLICY'
UNION ALL
SELECT 'row_access_policy_on_serve_daily_revenue',
       IFF(COUNT(*) = 1 AND COUNT_IF(POLICY_NAME = 'CUSTOMER_REGION_FILTER') = 1, 'PASS', 'FAIL'),
       COALESCE(LISTAGG(POLICY_NAME || ' ON (' || REF_ARG_COLUMN_NAMES || ')', ', '), 'none')
FROM TABLE(<% db %>.INFORMATION_SCHEMA.POLICY_REFERENCES(
    REF_ENTITY_NAME => '<% db %>.SERVE.DAILY_REVENUE', REF_ENTITY_DOMAIN => 'table'))
WHERE POLICY_KIND = 'ROW_ACCESS_POLICY'
UNION ALL
SELECT 'row_access_policy_on_marts_agg_dt',
       IFF(COUNT(*) = 1 AND COUNT_IF(POLICY_NAME = 'CUSTOMER_REGION_FILTER') = 1, 'PASS', 'FAIL'),
       COALESCE(LISTAGG(POLICY_NAME || ' ON (' || REF_ARG_COLUMN_NAMES || ')', ', '), 'none')
FROM TABLE(<% db %>.INFORMATION_SCHEMA.POLICY_REFERENCES(
    REF_ENTITY_NAME => '<% db %>.MARTS.AGG_DAILY_TICKET_SALES', REF_ENTITY_DOMAIN => 'table'))
WHERE POLICY_KIND = 'ROW_ACCESS_POLICY'
UNION ALL
SELECT 'tag_based_masking_on_pii_type',
       IFF(COUNT_IF(POLICY_NAME = 'PII_STRING_MASK' AND POLICY_KIND = 'MASKING_POLICY') = 1, 'PASS', 'FAIL'),
       COALESCE(LISTAGG(POLICY_NAME || ' (' || POLICY_KIND || ')', ', '), 'none')
FROM TABLE(<% db %>.INFORMATION_SCHEMA.POLICY_REFERENCES(
    REF_ENTITY_NAME => '<% db %>.GOVERNANCE.PII_TYPE', REF_ENTITY_DOMAIN => 'tag'))
UNION ALL
SELECT 'pii_type_tag_on_four_pii_columns',
       IFF(COUNT(*) = 4, 'PASS', 'FAIL'),
       LISTAGG(COLUMN_NAME || '=' || TAG_VALUE, ', ') WITHIN GROUP (ORDER BY COLUMN_NAME)
FROM TABLE(<% db %>.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('<% db %>.RAW.CUSTOMERS', 'table'))
WHERE TAG_NAME = 'PII_TYPE'
UNION ALL
SELECT 'data_domain_tag_on_dim_customers',
       IFF(COUNT_IF(TAG_NAME = 'DATA_DOMAIN' AND TAG_VALUE = 'customers') = 1, 'PASS', 'FAIL'),
       COALESCE(LISTAGG(TAG_NAME || '=' || TAG_VALUE, ', '), 'none')
FROM TABLE(<% db %>.INFORMATION_SCHEMA.TAG_REFERENCES('<% db %>.MARTS.DIM_CUSTOMERS', 'table'))
UNION ALL
SELECT 'table_owner_sees_masked_pii',
       CASE WHEN COUNT(*) = 0 THEN 'SKIP'
            WHEN COUNT_IF(STARTSWITH(EMAIL, '*****@') AND FIRST_NAME = '*****') = COUNT(*) THEN 'PASS' ELSE 'FAIL' END,
       COALESCE('sample email as deployer: ' || ANY_VALUE(EMAIL), 'RAW.CUSTOMERS is empty')
FROM <% db %>.RAW.CUSTOMERS;

USE ROLE <% transformer_role %>;
SELECT 'dbt_role_sees_masked_pii' AS CHECK_NAME,
       CASE WHEN COUNT(*) = 0 THEN 'SKIP'
            WHEN COUNT_IF(STARTSWITH(EMAIL, '*****@') AND LAST_NAME = '*****' AND PHONE = '*****') = COUNT(*) THEN 'PASS'
            ELSE 'FAIL' END AS STATUS,
       COALESCE('sample email as TRANSFORMER: ' || ANY_VALUE(EMAIL), 'RAW.CUSTOMERS is empty') AS DETAIL
FROM <% db %>.RAW.CUSTOMERS
UNION ALL
SELECT 'transformer_sees_all_customer_rows',
       CASE WHEN $deployer_customer_count = 0 THEN 'SKIP'
            WHEN COUNT(*) = $deployer_customer_count THEN 'PASS' ELSE 'FAIL' END,
       'TRANSFORMER sees ' || COUNT(*) || ' of ' || $deployer_customer_count || ' RAW.CUSTOMERS rows'
FROM <% db %>.RAW.CUSTOMERS
UNION ALL
SELECT 'email_domain_survives_masking',
       CASE WHEN COUNT(*) = 0 THEN 'SKIP' WHEN COUNT_IF(EMAIL_DOMAIN LIKE '%example%') = COUNT(*) THEN 'PASS' ELSE 'FAIL' END,
       COUNT(DISTINCT EMAIL_DOMAIN) || ' distinct domains in stg_customers: '
           || COALESCE(LISTAGG(DISTINCT EMAIL_DOMAIN, ', ') WITHIN GROUP (ORDER BY EMAIL_DOMAIN), 'none')
FROM <% db %>.STAGING.STG_CUSTOMERS
UNION ALL
SELECT 'no_pii_columns_published',
       IFF(COUNT(*) = 0, 'PASS', 'FAIL'),
       COUNT(*) || ' PII-named column(s) in MARTS/REPORTING'
FROM <% db %>.INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_SCHEMA IN ('MARTS', 'REPORTING') AND COLUMN_NAME IN ('FIRST_NAME', 'LAST_NAME', 'EMAIL', 'PHONE');

USE ROLE <% steward_role %>;
SELECT 'steward_sees_filtered_masked_rows' AS CHECK_NAME,
       CASE WHEN $deployer_customer_count = 0 THEN 'SKIP'
            WHEN COUNT(*) > 0
                 AND COUNT(*) < $deployer_customer_count
                 AND COUNT_IF(STARTSWITH(EMAIL, '*****@') AND FIRST_NAME = '*****') = COUNT(*) THEN 'PASS'
            ELSE 'FAIL' END AS STATUS,
       'STEWARD sees ' || COUNT(*) || ' of ' || $deployer_customer_count || ' RAW rows; states='
           || COALESCE(LISTAGG(DISTINCT HOME_STATE, ',') WITHIN GROUP (ORDER BY HOME_STATE), 'none')
           || '; sample=' || COALESCE(ANY_VALUE(EMAIL), 'none') AS DETAIL
FROM <% db %>.RAW.CUSTOMERS
UNION ALL
SELECT 'steward_sees_filtered_serve_rows',
       CASE WHEN $deployer_customer_count = 0 THEN 'SKIP'
            WHEN COUNT(*) > 0 AND COUNT(DISTINCT HOME_STATE) <= 4 THEN 'PASS' ELSE 'FAIL' END,
       'STEWARD sees ' || COUNT(*) || ' SERVE.DAILY_REVENUE rows; states='
           || COALESCE(LISTAGG(DISTINCT HOME_STATE, ',') WITHIN GROUP (ORDER BY HOME_STATE), 'none')
FROM <% db %>.SERVE.DAILY_REVENUE;

USE ROLE <% loader_role %>;
SELECT 'loader_sees_masked_pii' AS CHECK_NAME,
       CASE WHEN COUNT(*) = 0 THEN 'SKIP' WHEN COUNT_IF(STARTSWITH(EMAIL, '*****@')) = COUNT(*) THEN 'PASS' ELSE 'FAIL' END AS STATUS,
       COALESCE('sample email as LOADER: ' || ANY_VALUE(EMAIL), 'RAW.CUSTOMERS is empty') AS DETAIL
FROM <% db %>.RAW.CUSTOMERS;

USE ROLE <% analyst_role %>;
SELECT 'analyst_reads_reporting' AS CHECK_NAME,
       IFF(COUNT(*) > 0, 'PASS', 'SKIP') AS STATUS,
       COUNT(*) || ' rows readable in REPORTING.RPT_REVENUE_BY_SEGMENT_MONTHLY' AS DETAIL
FROM <% db %>.REPORTING.RPT_REVENUE_BY_SEGMENT_MONTHLY
UNION ALL
SELECT 'analyst_reads_marts',
       IFF(COUNT(*) > 0, 'PASS', 'SKIP'),
       COUNT(*) || ' rows readable in MARTS.DIM_CUSTOMERS'
FROM <% db %>.MARTS.DIM_CUSTOMERS
UNION ALL
SELECT 'analyst_reads_serve_daily_revenue',
       IFF(COUNT(*) > 0, 'PASS', 'SKIP'),
       COUNT(*) || ' rows readable in SERVE.DAILY_REVENUE across ' || COUNT(DISTINCT HOME_STATE) || ' states'
FROM <% db %>.SERVE.DAILY_REVENUE;

EXECUTE IMMEDIATE $$
DECLARE
    msg VARCHAR DEFAULT 'query succeeded';
    n INTEGER;
    res RESULTSET;
BEGIN
    BEGIN
        SELECT COUNT(*) INTO :n FROM <% db %>.RAW.CUSTOMERS;
    EXCEPTION
        WHEN OTHER THEN msg := 'refused: ' || SQLERRM;
    END;
    res := (SELECT 'analyst_cannot_read_raw' AS CHECK_NAME,
                   IFF(STARTSWITH(:msg, 'refused'), 'PASS', 'FAIL') AS STATUS,
                   :msg AS DETAIL);
    RETURN TABLE(res);
END;
$$;
