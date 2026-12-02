-- sql/validation/04_dbt_run_history.sql  [dbt]
-- Did dbt run where and how we think? Reads the dbt project object's execution history:
-- the pinned runtime, a successful build, the optional dbt v1 compatibility run, zero stored
-- test failures, and the scheduled build task's owner and state.

USE SECONDARY ROLES NONE;
USE ROLE <% transformer_role %>;
USE WAREHOUSE <% wh %>;

SHOW DBT PROJECTS LIKE '<% dbt_object %>' IN SCHEMA <% db %>.DBT_PROJECTS;
SELECT 'dbt_object_pinned_to_primary_runtime' AS CHECK_NAME,
       IFF(ANY_VALUE("dbt_version") = '<% dbt_version_primary %>', 'PASS', 'FAIL') AS STATUS,
       'dbt_version=' || ANY_VALUE("dbt_version") || ' adapter=' || ANY_VALUE("dbt_snowflake_version")
           || ' default_target=' || ANY_VALUE("default_target") AS DETAIL
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

WITH history AS (
    SELECT *
    FROM TABLE(<% db %>.INFORMATION_SCHEMA.DBT_PROJECT_EXECUTION_HISTORY())
    WHERE OBJECT_NAME = '<% dbt_object %>' AND SCHEMA_NAME = 'DBT_PROJECTS'
)
SELECT 'successful_build_on_primary_runtime' AS CHECK_NAME,
       IFF(COUNT_IF(COMMAND = 'build' AND STATE = 'SUCCESS' AND DBT_VERSION = '<% dbt_version_primary %>') > 0, 'PASS', 'FAIL') AS STATUS,
       COUNT_IF(COMMAND = 'build' AND STATE = 'SUCCESS' AND DBT_VERSION = '<% dbt_version_primary %>')
           || ' successful build(s) on dbt <% dbt_version_primary %>' AS DETAIL
FROM history
UNION ALL
-- Optional: `scripts/demo.sh dbt-compat build` (DEV) proves the code still runs on dbt v1.
SELECT 'successful_build_on_compat_runtime',
       IFF(COUNT_IF(COMMAND = 'build' AND STATE = 'SUCCESS' AND DBT_VERSION = '<% dbt_version_compat %>') > 0, 'PASS', 'SKIP'),
       COUNT_IF(COMMAND = 'build' AND STATE = 'SUCCESS' AND DBT_VERSION = '<% dbt_version_compat %>')
           || ' successful build(s) on dbt <% dbt_version_compat %> (one-run override, optional)'
FROM history
UNION ALL
SELECT 'latest_build_succeeded',
       IFF(MAX_BY(STATE, QUERY_START_TIME) = 'SUCCESS', 'PASS', 'FAIL'),
       'latest build: ' || MAX_BY(STATE, QUERY_START_TIME) || ' on dbt ' || MAX_BY(DBT_VERSION, QUERY_START_TIME)
           || ' at ' || MAX(QUERY_START_TIME)::VARCHAR
FROM history
WHERE COMMAND = 'build';

SELECT 'no_failing_rows_in_dbt_test_audit' AS CHECK_NAME,
       IFF(COALESCE(SUM(ROW_COUNT), 0) = 0, 'PASS', 'FAIL') AS STATUS,
       COUNT(*) || ' store_failures table(s) in DBT_TEST_AUDIT holding ' || COALESCE(SUM(ROW_COUNT), 0) || ' failing row(s)' AS DETAIL
FROM <% db %>.INFORMATION_SCHEMA.TABLES
WHERE TABLE_SCHEMA = 'DBT_TEST_AUDIT';

-- 06_orchestration.sql: the deployer owns the 5-task root DAG and holds TRANSFORMER, so dbt
-- runs with TRANSFORMER's privileges; STARTED only in PROD. Checked as the owner.
USE ROLE <% deployer_role %>;
SHOW TASKS LIKE 'CHECK_SOURCE_FRESHNESS' IN SCHEMA <% db %>.DBT_PROJECTS;
SELECT 'scheduled_build_task' AS CHECK_NAME,
       CASE WHEN COUNT(*) = 0 THEN 'SKIP'
            WHEN ANY_VALUE("owner") = '<% deployer_role %>'
                 AND LOWER(ANY_VALUE("state")) = IFF('<% env %>' = 'PROD', 'started', 'suspended') THEN 'PASS'
            ELSE 'FAIL' END AS STATUS,
       COALESCE('CHECK_SOURCE_FRESHNESS owner=' || ANY_VALUE("owner") || ' state=' || ANY_VALUE("state")
           || ' schedule=' || ANY_VALUE("schedule"), 'no scheduled root task defined yet') AS DETAIL
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
