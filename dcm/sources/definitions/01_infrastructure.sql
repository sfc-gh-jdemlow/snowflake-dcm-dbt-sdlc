-- 01_infrastructure.sql  [DCM]
-- The environment container: one database, eight managed-access schemas, one warehouse.
-- DCM owns these because they are long-lived platform objects whose lifecycle, retention,
-- and access model must be reviewed and identical across DEV, CI, and PROD (only sizes and
-- retention differ, through dcm/manifest.yml). dbt only writes inside the STAGING, MARTS,
-- REPORTING, and DBT_TEST_AUDIT schemas and never creates schemas.
{% set db = prefix ~ '_' ~ env %}

DEFINE DATABASE {{db}}
    DATA_RETENTION_TIME_IN_DAYS = {{retention_days}}
    COMMENT = 'DCM-managed {{env}} environment for the {{prefix}} DCM + dbt demo';

-- Every schema is managed access: only the schema owner (the DCM deployer) can grant on the
-- objects inside, so DCM stays the single grant authority even for dbt-built objects.
DEFINE SCHEMA {{db}}.RAW
    WITH MANAGED ACCESS
    DATA_RETENTION_TIME_IN_DAYS = {{retention_days}}
    COMMENT = 'DCM: landing tables (the source contract dbt reads) and the landing stage';

DEFINE SCHEMA {{db}}.GOVERNANCE
    WITH MANAGED ACCESS
    COMMENT = 'DCM: PII tag, masking policy, and custom data metric functions';

DEFINE SCHEMA {{db}}.STAGING
    WITH MANAGED ACCESS
    COMMENT = 'dbt builds staging views and the ticket_types seed here (schema owned by DCM)';

DEFINE SCHEMA {{db}}.MARTS
    WITH MANAGED ACCESS
    COMMENT = 'dbt builds dimension and fact tables here; no PII columns (schema owned by DCM)';

DEFINE SCHEMA {{db}}.REPORTING
    WITH MANAGED ACCESS
    COMMENT = 'dbt builds contracted reporting tables here; ANALYST reads (schema owned by DCM)';

DEFINE SCHEMA {{db}}.SERVE
    WITH MANAGED ACCESS
    COMMENT = 'DCM-governed consumption layer over dbt marts: Dynamic Table, View, Semantic View, Streamlit';

DEFINE SCHEMA {{db}}.DBT_PROJECTS
    WITH MANAGED ACCESS
    COMMENT = 'Holds the dbt project object (deployed by dbt) and its scheduled task (defined by DCM)';

DEFINE SCHEMA {{db}}.DBT_TEST_AUDIT
    WITH MANAGED ACCESS
    COMMENT = 'dbt store_failures tables: rows that failed a dbt data test (schema owned by DCM)';

DEFINE WAREHOUSE {{prefix}}_WH_{{env}}
WITH
    WAREHOUSE_SIZE = '{{wh_size}}'
    AUTO_SUSPEND = {{wh_auto_suspend}}
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE
    COMMENT = 'DCM: compute for loading, dbt runs, and validation in {{db}}';
