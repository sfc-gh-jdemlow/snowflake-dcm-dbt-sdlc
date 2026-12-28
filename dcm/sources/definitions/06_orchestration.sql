-- 06_orchestration.sql  [DCM]
-- Five-step SQL root-task DAG that orchestrates dbt and refreshes the Dynamic Table chain:
--   1. CHECK_SOURCE_FRESHNESS     (root; SCHEDULE 06:00 UTC; STARTED in PROD, SUSPENDED in DEV/CI)
--   2. RUN_DBT_INCREMENTAL        (staging views, seed, incremental merge marts; failing test stops DAG)
--   3. APPLY_DBT_DYNAMIC_TABLES   (applies dbt Dynamic Table definitions; no data moved yet)
--   4. REFRESH_DYNAMIC_TABLES     (refreshes MARTS.AGG_DAILY_TICKET_SALES and SERVE.DAILY_REVENUE)
--   5. TEST_AND_BUILD_REPORTING   (tests Dynamic Tables, then builds contracted REPORTING tables)
--
-- Uses a standard SQL root-task graph (SCHEDULE on root, AFTER on children) rather than
-- DEFINE TASK GRAPH so it deploys cleanly on every Snowflake account without per-account
-- preview flags. All tasks live in DBT_PROJECTS (same schema as the dbt project object so
-- Snowsight displays them under the dbt project's Schedules tab) and stay owned by the
-- deployer, which holds TRANSFORMER so dbt runs with TRANSFORMER's privileges while PLAN-only
-- PR checks pass DCM's owner-lockout check.
{% set db = prefix ~ '_' ~ env %}
{% set wh = prefix ~ '_WH_' ~ env %}
{% set transformer = prefix ~ '_TRANSFORMER_' ~ env %}
{% set deployer = deployer_role if deployer_role else (prefix ~ '_DCM_DEPLOYER_' ~ env) %}

DEFINE TASK {{db}}.DBT_PROJECTS.CHECK_SOURCE_FRESHNESS
    WAREHOUSE = {{wh}}
    SCHEDULE = '{{dbt_task_schedule}}'
    COMMENT = 'DCM: root task — checks dbt source freshness on RAW before running models'
    {{dbt_task_state}}
AS
    EXECUTE DBT PROJECT {{db}}.DBT_PROJECTS.{{prefix}}
        ARGS = 'source freshness --target {{env | lower}}'
        WRITEBACK = FALSE;

DEFINE TASK {{db}}.DBT_PROJECTS.RUN_DBT_INCREMENTAL
    WAREHOUSE = {{wh}}
    COMMENT = 'DCM: builds staging views, seed, and incremental merge marts (failing test gates downstream)'
    AFTER {{db}}.DBT_PROJECTS.CHECK_SOURCE_FRESHNESS
    {{dbt_task_state}}
AS
    EXECUTE DBT PROJECT {{db}}.DBT_PROJECTS.{{prefix}}
        ARGS = 'build --selector incremental_models --target {{env | lower}}'
        WRITEBACK = FALSE;

DEFINE TASK {{db}}.DBT_PROJECTS.APPLY_DBT_DYNAMIC_TABLES
    WAREHOUSE = {{wh}}
    COMMENT = 'DCM: applies dbt Dynamic Table definitions (refreshes run in the next task)'
    AFTER {{db}}.DBT_PROJECTS.RUN_DBT_INCREMENTAL
    {{dbt_task_state}}
AS
    EXECUTE DBT PROJECT {{db}}.DBT_PROJECTS.{{prefix}}
        ARGS = 'run --selector dynamic_tables --target {{env | lower}}'
        WRITEBACK = FALSE;

DEFINE TASK {{db}}.DBT_PROJECTS.REFRESH_DYNAMIC_TABLES
    WAREHOUSE = {{wh}}
    COMMENT = 'DCM: refreshes dbt and SERVE Dynamic Tables in one controlled step'
    AFTER {{db}}.DBT_PROJECTS.APPLY_DBT_DYNAMIC_TABLES
    {{dbt_task_state}}
AS
{% if not initial_deployment %}
    ALTER DYNAMIC TABLE {{db}}.MARTS.AGG_DAILY_TICKET_SALES,
                        {{db}}.SERVE.DAILY_REVENUE REFRESH;
{% else %}
    ALTER DYNAMIC TABLE {{db}}.MARTS.AGG_DAILY_TICKET_SALES REFRESH;
{% endif %}

DEFINE TASK {{db}}.DBT_PROJECTS.TEST_AND_BUILD_REPORTING
    WAREHOUSE = {{wh}}
    COMMENT = 'DCM: tests refreshed Dynamic Tables and builds contracted REPORTING tables'
    AFTER {{db}}.DBT_PROJECTS.REFRESH_DYNAMIC_TABLES
    {{dbt_task_state}}
AS
BEGIN
    EXECUTE DBT PROJECT {{db}}.DBT_PROJECTS.{{prefix}}
        ARGS = 'test --selector dynamic_tables --target {{env | lower}}'
        WRITEBACK = FALSE;
    EXECUTE DBT PROJECT {{db}}.DBT_PROJECTS.{{prefix}}
        ARGS = 'build --selector reporting_tables --target {{env | lower}}'
        WRITEBACK = FALSE;
    EXECUTE DBT PROJECT {{db}}.DBT_PROJECTS.{{prefix}}
        ARGS = 'build --selector semantic_views --target {{env | lower}}'
        WRITEBACK = FALSE;
END;

GRANT ROLE {{transformer}} TO ROLE {{deployer}};
