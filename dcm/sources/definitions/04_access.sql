-- 04_access.sql  [DCM]
-- The access contract between loading, dbt, and consumers. DCM owns every role and grant,
-- including grants on objects dbt builds later: all schemas are managed access, so the
-- object owner (dbt's TRANSFORMER role) cannot grant, and DCM's inherited grants decide who
-- reads dbt output. Access roles are database roles; functional roles are account roles.
{% set db = prefix ~ '_' ~ env %}
{% set wh = prefix ~ '_WH_' ~ env %}
{% set loader = prefix ~ '_LOADER_' ~ env %}
{% set transformer = prefix ~ '_TRANSFORMER_' ~ env %}
{% set analyst = prefix ~ '_ANALYST_' ~ env %}
{% set steward = prefix ~ '_STEWARD_' ~ env %}
{% set pii_reader = prefix ~ '_PII_READER_' ~ env %}
{% set functional_roles = [loader, transformer, analyst, steward, pii_reader] %}
{% set user_roles = [loader, transformer, analyst, steward] %}
{% if pii_reader_for_users %}{% set user_roles = user_roles + [pii_reader] %}{% endif %}

-- Access roles: what can be done to which objects.
DEFINE DATABASE ROLE {{db}}.RAW_READ
    COMMENT = 'SELECT on the RAW source tables (PII stays masked by policy)';
DEFINE DATABASE ROLE {{db}}.RAW_WRITE
    COMMENT = 'Load batches into RAW: stage read/write, INSERT and TRUNCATE on RAW tables';
DEFINE DATABASE ROLE {{db}}.TRANSFORM_BUILD
    COMMENT = 'Create and replace dbt tables and views in STAGING, MARTS, REPORTING, DBT_TEST_AUDIT';
DEFINE DATABASE ROLE {{db}}.MARTS_READ
    COMMENT = 'SELECT on every table and view dbt builds in MARTS and REPORTING';

-- Functional roles: who does the work.
DEFINE ROLE {{loader}}
    COMMENT = 'Loads synthetic batches into RAW with COPY INTO (neither DCM nor dbt)';
DEFINE ROLE {{transformer}}
    COMMENT = 'dbt profile role: owns the dbt project object and every object dbt builds';
DEFINE ROLE {{analyst}}
    COMMENT = 'Reads MARTS and REPORTING only; no access to RAW';
DEFINE ROLE {{steward}}
    COMMENT = 'Regional data steward: reads RAW with masked PII and row-level state filtering';
DEFINE ROLE {{pii_reader}}
    COMMENT = 'Reads RAW with PII in clear text (the masking policy checks for this role)';

GRANT USAGE ON DATABASE {{db}} TO DATABASE ROLE {{db}}.RAW_READ;
GRANT USAGE ON DATABASE {{db}} TO DATABASE ROLE {{db}}.RAW_WRITE;
GRANT USAGE ON DATABASE {{db}} TO DATABASE ROLE {{db}}.TRANSFORM_BUILD;
GRANT USAGE ON DATABASE {{db}} TO DATABASE ROLE {{db}}.MARTS_READ;

-- RAW_READ: explicit grants on the tables DCM itself defines.
{{ schema_usage(db, 'RAW', 'RAW_READ') }}
{{ table_read(db, 'RAW', 'CUSTOMERS', 'RAW_READ') }}
{{ table_read(db, 'RAW', 'TICKET_SALES', 'RAW_READ') }}

-- RAW_WRITE: what COPY INTO needs.
{{ schema_usage(db, 'RAW', 'RAW_WRITE') }}
GRANT READ, WRITE ON STAGE {{db}}.RAW.LANDING_STAGE TO DATABASE ROLE {{db}}.RAW_WRITE;
GRANT USAGE ON FILE FORMAT {{db}}.RAW.CSV_FORMAT TO DATABASE ROLE {{db}}.RAW_WRITE;
{{ table_load(db, 'RAW', 'CUSTOMERS', 'RAW_WRITE') }}
{{ table_load(db, 'RAW', 'TICKET_SALES', 'RAW_WRITE') }}

-- TRANSFORM_BUILD: the schemas dbt writes into. dbt cannot create schemas.
{{ dbt_build_schema(db, 'STAGING', 'TRANSFORM_BUILD') }}
{{ dbt_build_schema(db, 'MARTS', 'TRANSFORM_BUILD') }}
{{ dbt_build_schema(db, 'REPORTING', 'TRANSFORM_BUILD') }}
{{ dbt_build_schema(db, 'DBT_TEST_AUDIT', 'TRANSFORM_BUILD') }}
-- Semantic Views are authored inside dbt/models/semantic/ (via Snowflake-Labs/dbt_semantic_view)
-- so they render directly in the Snowsight dbt DAG; DCM still owns SERVE and all grants.
GRANT USAGE ON SCHEMA {{db}}.SERVE TO DATABASE ROLE {{db}}.TRANSFORM_BUILD;
GRANT CREATE SEMANTIC VIEW ON SCHEMA {{db}}.SERVE TO DATABASE ROLE {{db}}.TRANSFORM_BUILD;

-- MARTS_READ: inherited grants cover all current and future tables, views, dynamic tables,
-- and dbt-built semantic views in MARTS, REPORTING, and SERVE.
{{ inherited_read(db, 'MARTS', 'MARTS_READ') }}
{{ inherited_read(db, 'REPORTING', 'MARTS_READ') }}
{{ inherited_read(db, 'SERVE', 'MARTS_READ') }}
GRANT INHERITED SELECT ON ALL SEMANTIC VIEWS IN SCHEMA {{db}}.SERVE TO DATABASE ROLE {{db}}.MARTS_READ;

-- The dbt project object (created by `snow dbt deploy`, which stages files first).
GRANT USAGE ON SCHEMA {{db}}.DBT_PROJECTS TO ROLE {{transformer}};
GRANT CREATE DBT PROJECT ON SCHEMA {{db}}.DBT_PROJECTS TO ROLE {{transformer}};
GRANT CREATE STAGE ON SCHEMA {{db}}.DBT_PROJECTS TO ROLE {{transformer}};

-- Functional roles bundle access roles.
GRANT DATABASE ROLE {{db}}.RAW_WRITE TO ROLE {{loader}};
GRANT DATABASE ROLE {{db}}.RAW_READ TO ROLE {{loader}};
GRANT DATABASE ROLE {{db}}.RAW_READ TO ROLE {{transformer}};
GRANT DATABASE ROLE {{db}}.TRANSFORM_BUILD TO ROLE {{transformer}};
GRANT DATABASE ROLE {{db}}.MARTS_READ TO ROLE {{transformer}};
GRANT DATABASE ROLE {{db}}.MARTS_READ TO ROLE {{analyst}};
GRANT DATABASE ROLE {{db}}.RAW_READ TO ROLE {{steward}};
GRANT DATABASE ROLE {{db}}.MARTS_READ TO ROLE {{steward}};
GRANT DATABASE ROLE {{db}}.RAW_READ TO ROLE {{pii_reader}};

-- Warehouse USAGE must go to account roles; every functional role rolls up to SYSADMIN.
{% for role in functional_roles %}
GRANT USAGE ON WAREHOUSE {{wh}} TO ROLE {{role}};
GRANT ROLE {{role}} TO ROLE SYSADMIN;
{% endfor %}

-- Slim CI (PROD side). CI imports PROD's last successful dbt run as state and defers
-- unchanged models to PROD relations, so the CI dbt role needs MONITOR on the PROD dbt
-- project object and SELECT on what it defers to: STAGING and MARTS, never RAW or PII.
-- The grantee is <prefix>_CI_DEFER, a role created by setup/00_bootstrap.sql, so PROD never
-- depends on objects the CI project manages; the CI project grants that role to its
-- TRANSFORMER below.
{% if grant_ci_defer %}
DEFINE DATABASE ROLE {{db}}.CI_DEFER_READ
    COMMENT = 'Slim CI: read STAGING and MARTS and MONITOR the dbt project object, for --state and --defer';
GRANT USAGE ON DATABASE {{db}} TO DATABASE ROLE {{db}}.CI_DEFER_READ;
{{ inherited_read(db, 'STAGING', 'CI_DEFER_READ') }}
{{ inherited_read(db, 'MARTS', 'CI_DEFER_READ') }}
{{ schema_usage(db, 'SERVE', 'CI_DEFER_READ') }}
GRANT INHERITED SELECT ON ALL SEMANTIC VIEWS IN SCHEMA {{db}}.SERVE TO DATABASE ROLE {{db}}.CI_DEFER_READ;
{{ schema_usage(db, 'DBT_PROJECTS', 'CI_DEFER_READ') }}
GRANT MONITOR ON FUTURE DBT PROJECTS IN SCHEMA {{db}}.DBT_PROJECTS TO DATABASE ROLE {{db}}.CI_DEFER_READ;
GRANT DATABASE ROLE {{db}}.CI_DEFER_READ TO ROLE {{prefix}}_CI_DEFER;
{% endif %}

-- Slim CI (CI side): the CI dbt role inherits PROD's CI_DEFER_READ through the bridge role.
{% if env == 'CI' %}
GRANT ROLE {{prefix}}_CI_DEFER TO ROLE {{transformer}};
{% endif %}

-- Who can act as each functional role. DEV: the developer passed by scripts/demo.sh, so no
-- human identity is in source control. CI and PROD: the service user named in
-- dcm/manifest.yml. Anything that is not an unquoted UPPERCASE identifier renders invalid
-- SQL, so analyze and plan fail loudly.
{% for user_name in functional_role_users.split(',') if user_name | trim %}
{% set u = user_name | trim %}
{% set body = u.replace('_', '').replace('$', '') %}
{% if u == u | upper and body.isalnum() and not u[0].isdigit() %}
{% for role in user_roles %}
GRANT ROLE {{role}} TO USER {{u}};
{% endfor %}
{% else %}
SELECT FUNCTIONAL_ROLE_USERS_MUST_BE_UNQUOTED_UPPERCASE_IDENTIFIERS FROM;
{% endif %}
{% endfor %}
