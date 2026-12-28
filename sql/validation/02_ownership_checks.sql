-- sql/validation/02_ownership_checks.sql  [both DCM and dbt]
-- Is the responsibility split real in Snowflake metadata? DCM's deployer role must own the
-- 8 managed-access schemas, RAW contract, and SERVE consumers; dbt's TRANSFORMER role must
-- own everything dbt builds; and TRANSFORMER must be unable to grant on its own objects.

USE SECONDARY ROLES NONE;

-- Deployer's view: containers, inherited grants, and SERVE objects are DCM-owned.
USE ROLE <% deployer_role %>;
USE WAREHOUSE <% wh %>;

SELECT 'dcm_owns_all_eight_schemas' AS CHECK_NAME,
       IFF(COUNT_IF(SCHEMA_OWNER = '<% deployer_role %>') = 8, 'PASS', 'FAIL') AS STATUS,
       COUNT_IF(SCHEMA_OWNER = '<% deployer_role %>') || ' of 8 schemas owned by the deployer; managed access on '
           || COUNT_IF(IS_MANAGED_ACCESS = 'YES') AS DETAIL
FROM <% db %>.INFORMATION_SCHEMA.SCHEMATA
WHERE SCHEMA_NAME IN ('RAW', 'GOVERNANCE', 'STAGING', 'MARTS', 'REPORTING', 'SERVE', 'DBT_PROJECTS', 'DBT_TEST_AUDIT')
UNION ALL
SELECT 'all_eight_schemas_managed_access',
       IFF(COUNT_IF(IS_MANAGED_ACCESS = 'YES') = 8, 'PASS', 'FAIL'),
       COUNT_IF(IS_MANAGED_ACCESS = 'YES') || ' of 8 schemas are managed access'
FROM <% db %>.INFORMATION_SCHEMA.SCHEMATA
WHERE SCHEMA_NAME IN ('RAW', 'GOVERNANCE', 'STAGING', 'MARTS', 'REPORTING', 'SERVE', 'DBT_PROJECTS', 'DBT_TEST_AUDIT');

SHOW INHERITED GRANTS IN SCHEMA <% db %>.MARTS;
SELECT 'dcm_inherited_grants_cover_marts' AS CHECK_NAME,
       IFF(COUNT_IF("grantee_name" = 'MARTS_READ' AND "privilege" = 'SELECT') = 3, 'PASS', 'FAIL') AS STATUS,
       LISTAGG("privilege" || ' INHERITED ON ' || "granted_on" || ' -> ' || "grantee_name", '; ') AS DETAIL
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW INHERITED GRANTS IN SCHEMA <% db %>.REPORTING;
SELECT 'dcm_inherited_grants_cover_reporting' AS CHECK_NAME,
       IFF(COUNT_IF("grantee_name" = 'MARTS_READ' AND "privilege" = 'SELECT') = 3, 'PASS', 'FAIL') AS STATUS,
       LISTAGG("privilege" || ' INHERITED ON ' || "granted_on" || ' -> ' || "grantee_name", '; ') AS DETAIL
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW INHERITED GRANTS IN SCHEMA <% db %>.SERVE;
SELECT 'dcm_inherited_grants_cover_serve' AS CHECK_NAME,
       IFF(COUNT_IF("grantee_name" = 'MARTS_READ' AND "privilege" = 'SELECT') = 4, 'PASS', 'FAIL') AS STATUS,
       LISTAGG("privilege" || ' INHERITED ON ' || "granted_on" || ' -> ' || "grantee_name", '; ') AS DETAIL
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW SEMANTIC VIEWS IN SCHEMA <% db %>.SERVE;
SELECT 'dbt_owns_serve_semantic_views' AS CHECK_NAME,
       IFF(COUNT_IF("name" IN ('SV_GUEST_ENTITIES', 'TICKET_SALES_ANALYTICS', 'SV_EXEC_REVENUE_PERSPECTIVE', 'SV_REGIONAL_OPS_PERSPECTIVE') AND "owner" = '<% transformer_role %>') = 4, 'PASS', 'FAIL') AS STATUS,
       COALESCE(LISTAGG("name" || ' owner=' || "owner", '; ') WITHIN GROUP (ORDER BY "name"), 'missing') AS DETAIL
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW STREAMLITS LIKE 'REVENUE_APP' IN SCHEMA <% db %>.SERVE;
SELECT 'dcm_owns_serve_streamlit' AS CHECK_NAME,
       IFF(COUNT_IF("name" = 'REVENUE_APP' AND "owner" = '<% deployer_role %>') = 1, 'PASS', 'FAIL') AS STATUS,
       COALESCE(LISTAGG("name" || ' owner=' || "owner", '; '), 'missing') AS DETAIL
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

-- Who can deploy this environment. DEV: developers and SYSADMIN, by design. CI and PROD: only
-- that environment's service user; any other holder (a person, a role) is a FAIL.
SHOW GRANTS OF ROLE <% deployer_role %>;
SELECT 'deployer_role_held_only_by_its_service_user' AS CHECK_NAME,
       CASE WHEN '<% env %>' = 'DEV' THEN 'PASS'
            WHEN COUNT_IF("granted_to" = 'USER' AND "grantee_name" = 'SVC_<% prefix %>_<% env %>') = 1
                 AND COUNT(*) = 1 THEN 'PASS'
            ELSE 'FAIL' END AS STATUS,
       '<% deployer_role %> granted to: ' || LISTAGG("granted_to" || ' ' || "grantee_name", ', ') AS DETAIL
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

-- TRANSFORMER's view: RAW is DCM-owned (read-only for dbt), dbt output is dbt-owned.
USE ROLE <% transformer_role %>;

SELECT 'raw_tables_owned_by_dcm' AS CHECK_NAME,
       IFF(COUNT(*) >= 2 AND COUNT_IF(TABLE_OWNER <> '<% deployer_role %>') = 0, 'PASS', 'FAIL') AS STATUS,
       LISTAGG(TABLE_NAME || '=' || TABLE_OWNER, ', ') AS DETAIL
FROM <% db %>.INFORMATION_SCHEMA.TABLES
WHERE TABLE_SCHEMA = 'RAW'
UNION ALL
SELECT 'dbt_objects_owned_by_transformer',
       IFF(COUNT(*) > 0 AND COUNT_IF(TABLE_OWNER <> '<% transformer_role %>') = 0, 'PASS', 'FAIL'),
       COUNT(*) || ' tables/views/DTs in STAGING, MARTS, REPORTING, DBT_TEST_AUDIT; not owned by TRANSFORMER: '
           || COUNT_IF(TABLE_OWNER <> '<% transformer_role %>')
FROM <% db %>.INFORMATION_SCHEMA.TABLES
WHERE TABLE_SCHEMA IN ('STAGING', 'MARTS', 'REPORTING', 'DBT_TEST_AUDIT');

SHOW DBT PROJECTS IN SCHEMA <% db %>.DBT_PROJECTS;
SELECT 'dbt_project_object_owned_by_transformer' AS CHECK_NAME,
       IFF(COUNT_IF("name" = '<% dbt_object %>' AND "owner" = '<% transformer_role %>') = 1, 'PASS', 'FAIL') AS STATUS,
       LISTAGG("name" || ' owner=' || "owner" || ' dbt_version=' || "dbt_version" || ' default_target=' || "default_target", '; ') AS DETAIL
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

-- dbt owns its tables but must not be able to grant on them: DCM is the only grant authority.
EXECUTE IMMEDIATE $$
DECLARE
    msg VARCHAR DEFAULT 'grant succeeded';
    res RESULTSET;
BEGIN
    BEGIN
        GRANT SELECT ON TABLE <% db %>.MARTS.DIM_CUSTOMERS TO ROLE <% analyst_role %>;
    EXCEPTION
        WHEN OTHER THEN msg := 'refused: ' || SQLERRM;
    END;
    res := (SELECT 'transformer_cannot_grant_in_managed_schema' AS CHECK_NAME,
                   IFF(STARTSWITH(:msg, 'refused'), 'PASS', 'FAIL') AS STATUS,
                   :msg AS DETAIL);
    RETURN TABLE(res);
END;
$$;
