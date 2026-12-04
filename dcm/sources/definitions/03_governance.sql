-- 03_governance.sql  [DCM]
-- Column and row protection, plus business-domain and cost-attribution tags.
-- DCM owns governance because masking, row filtering, and classification must not depend on
-- whichever tool builds a downstream model: policies and tags are defined here and attached
-- to RAW (below) and to dbt-built marts / SERVE consumers (07_serve_and_attachments.sql).
{% set db = prefix ~ '_' ~ env %}
{% set deployer = deployer_role if deployer_role else (prefix ~ '_DCM_DEPLOYER_' ~ env) %}

DEFINE TAG {{db}}.GOVERNANCE.PII_TYPE
    ALLOWED_VALUES 'NAME', 'EMAIL', 'PHONE'
    COMMENT = 'DCM: classifies columns that hold personal data';

DEFINE TAG {{db}}.GOVERNANCE.DATA_DOMAIN
    ALLOWED_VALUES 'customers', 'sales', 'reporting', 'serve'
    COMMENT = 'DCM: business domain classification applied across RAW, MARTS, REPORTING, and SERVE';

DEFINE TAG {{db}}.GOVERNANCE.COST_CENTER
    COMMENT = 'DCM: cost attribution tag attached to environment compute';

ATTACH TAG {{db}}.GOVERNANCE.COST_CENTER = 'analytics-engineering'
    TO WAREHOUSE {{prefix}}_WH_{{env}};

-- One generic policy for every string PII column. IS_ROLE_IN_SESSION follows the role
-- hierarchy, so admins that inherit PII_READER see clear text; validation therefore checks
-- each functional role with USE SECONDARY ROLES NONE.
DEFINE MASKING POLICY {{db}}.GOVERNANCE.PII_STRING_MASK
    AS (VAL STRING)
    RETURNS STRING ->
    CASE
        WHEN VAL IS NULL THEN NULL
        WHEN IS_ROLE_IN_SESSION('{{prefix}}_PII_READER_{{env}}') THEN VAL
        WHEN CONTAINS(VAL, '@') THEN '*****@' || SPLIT_PART(VAL, '@', -1)
        ELSE '*****'
    END
    COMMENT = 'DCM: clear text for PII_READER sessions; otherwise ***** (emails keep only the domain)';

-- Row-level security on RAW.CUSTOMERS and downstream Dynamic Tables (07_serve_and_attachments.sql):
-- pipeline roles (LOADER, TRANSFORMER, deployer), PII_READER, and ANALYST see every row so dbt
-- builds never silently drop records and ANALYST reporting stays complete; regional STEWARD sees
-- only its assigned states (widened in Scenario F6 as a single-ALTER DCM change).
DEFINE ROW ACCESS POLICY {{db}}.GOVERNANCE.CUSTOMER_REGION_FILTER
    AS (HOME_STATE VARCHAR)
    RETURNS BOOLEAN ->
    CASE
        WHEN IS_ROLE_IN_SESSION('{{prefix}}_LOADER_{{env}}')
          OR IS_ROLE_IN_SESSION('{{prefix}}_TRANSFORMER_{{env}}')
          OR IS_ROLE_IN_SESSION('{{prefix}}_PII_READER_{{env}}')
          OR IS_ROLE_IN_SESSION('{{prefix}}_ANALYST_{{env}}')
          OR IS_ROLE_IN_SESSION('{{deployer}}')
          OR CURRENT_ROLE() = 'ACCOUNTADMIN' THEN TRUE
        WHEN IS_ROLE_IN_SESSION('{{prefix}}_STEWARD_{{env}}')
          AND HOME_STATE IN ('CO', 'UT', 'CA', 'WA') THEN TRUE
        ELSE FALSE
    END
    COMMENT = 'DCM: pipeline, PII_READER, and ANALYST see all rows; STEWARD sees Mountain West (CO, UT)';

-- ATTACH MASKING POLICY, ATTACH ROW ACCESS POLICY, and column-level ATTACH TAG are Preview
-- features of DCM Projects. Tag-based masking (ALTER TAG ... SET MASKING POLICY) is not yet
-- a DCM attachment, so it runs in dcm/post_deploy/01_tag_masking.sql after each deploy.
ATTACH MASKING POLICY {{db}}.GOVERNANCE.PII_STRING_MASK
    TO TABLE {{db}}.RAW.CUSTOMERS COLUMN FIRST_NAME,
       TABLE {{db}}.RAW.CUSTOMERS COLUMN LAST_NAME,
       TABLE {{db}}.RAW.CUSTOMERS COLUMN EMAIL,
       TABLE {{db}}.RAW.CUSTOMERS COLUMN PHONE;

ATTACH ROW ACCESS POLICY {{db}}.GOVERNANCE.CUSTOMER_REGION_FILTER
    TO TABLE {{db}}.RAW.CUSTOMERS ON (HOME_STATE);

ATTACH TAG {{db}}.GOVERNANCE.PII_TYPE = 'NAME'
    TO TABLE {{db}}.RAW.CUSTOMERS COLUMN FIRST_NAME,
       TABLE {{db}}.RAW.CUSTOMERS COLUMN LAST_NAME;

ATTACH TAG {{db}}.GOVERNANCE.PII_TYPE = 'EMAIL'
    TO TABLE {{db}}.RAW.CUSTOMERS COLUMN EMAIL;

ATTACH TAG {{db}}.GOVERNANCE.PII_TYPE = 'PHONE'
    TO TABLE {{db}}.RAW.CUSTOMERS COLUMN PHONE;
