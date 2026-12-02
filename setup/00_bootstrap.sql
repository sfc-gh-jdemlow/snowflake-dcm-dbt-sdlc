-- setup/00_bootstrap.sql  (v2)
-- One-time account setup, run as ACCOUNTADMIN by `CONFIRM=yes scripts/demo.sh bootstrap`.
-- Owner: neither DCM nor dbt. A DCM project cannot define its own parent database or schema,
-- so the container that holds the DCM project objects, the roles that own them, and the
-- account-level privileges those roles need are created here, once, outside both tools.
--
-- v2 follows the DCM CI/CD guidance: projects for non-production and production
-- environments are owned by different roles, and the production deployer role is granted
-- only to a service user (setup/01_ci_identities.sql), never to a developer.
--   <prefix>_DCM_DEPLOYER_DEV    owns <prefix>_DEV   granted to developers and SYSADMIN
--   <prefix>_DCM_DEPLOYER_CI     owns <prefix>_CI    granted to the CI service user only
--   <prefix>_DCM_DEPLOYER_PROD   owns <prefix>_PROD  granted to the PROD service user only
--   <prefix>_DCM_PLANNER_PROD    PLAN on <prefix>_PROD (dry run, no deploy) for PR plans and drift
--   <prefix>_CI_DEFER            Slim CI bridge: PROD grants read to it, CI grants it to CI TRANSFORMER
--
-- Templated with `snow sql -D prefix=<DEMO_PREFIX>` (<% prefix %> placeholders). Idempotent:
-- re-running it changes nothing that already exists.

USE ROLE ACCOUNTADMIN;

-- Inherited grants opt-in: one-time, account-wide prerequisite for GRANT INHERITED
-- (dcm/sources/macros/access_macros.sql).
ALTER ACCOUNT SET FEATURE_RBAC_INHERITED_GRANTS = 'ENABLED';

CREATE DATABASE IF NOT EXISTS <% prefix %>_ADMIN
  DATA_RETENTION_TIME_IN_DAYS = 1
  COMMENT = 'Holds the DCM project objects for the <% prefix %> demo (bootstrap, not DCM-managed)';

CREATE SCHEMA IF NOT EXISTS <% prefix %>_ADMIN.DCM
  COMMENT = 'DCM project objects: <% prefix %>_DEV, <% prefix %>_CI, <% prefix %>_PROD';

CREATE SCHEMA IF NOT EXISTS <% prefix %>_ADMIN.SECURITY
  COMMENT = 'Authentication policy for the CI/CD service users (setup/01_ci_identities.sql)';

CREATE WAREHOUSE IF NOT EXISTS <% prefix %>_ADMIN_WH
  WAREHOUSE_SIZE = XSMALL
  AUTO_SUSPEND = 60
  AUTO_RESUME = TRUE
  INITIALLY_SUSPENDED = TRUE
  COMMENT = 'Warehouse for DCM plan/deploy/test of the <% prefix %> demo';

CREATE ROLE IF NOT EXISTS <% prefix %>_DCM_DEPLOYER_DEV
  COMMENT = 'Owns and deploys the <% prefix %>_DEV DCM project; granted to developers';
CREATE ROLE IF NOT EXISTS <% prefix %>_DCM_DEPLOYER_CI
  COMMENT = 'Owns and deploys the <% prefix %>_CI DCM project; granted only to the CI service user';
CREATE ROLE IF NOT EXISTS <% prefix %>_DCM_DEPLOYER_PROD
  COMMENT = 'Owns and deploys the <% prefix %>_PROD DCM project; granted only to the PROD service user';
CREATE ROLE IF NOT EXISTS <% prefix %>_DCM_PLANNER_PROD
  COMMENT = 'PLAN (dry run with the owner''s privileges) on the <% prefix %>_PROD DCM project; cannot deploy';
CREATE ROLE IF NOT EXISTS <% prefix %>_CI_DEFER
  COMMENT = 'Slim CI bridge: PROD DCM grants STAGING/MARTS read + dbt MONITOR to it; CI DCM grants it to CI TRANSFORMER';

-- Where the DCM project objects live and the warehouse DCM uses. snow dcm plan and deploy
-- upload the definitions to a temporary stage in the project's schema, hence CREATE STAGE.
GRANT USAGE ON DATABASE <% prefix %>_ADMIN TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;
GRANT USAGE ON DATABASE <% prefix %>_ADMIN TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
GRANT USAGE ON DATABASE <% prefix %>_ADMIN TO ROLE <% prefix %>_DCM_DEPLOYER_PROD;
GRANT USAGE ON DATABASE <% prefix %>_ADMIN TO ROLE <% prefix %>_DCM_PLANNER_PROD;
GRANT USAGE, CREATE STAGE ON SCHEMA <% prefix %>_ADMIN.DCM TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;
GRANT USAGE, CREATE STAGE ON SCHEMA <% prefix %>_ADMIN.DCM TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
GRANT USAGE, CREATE STAGE ON SCHEMA <% prefix %>_ADMIN.DCM TO ROLE <% prefix %>_DCM_DEPLOYER_PROD;
GRANT USAGE, CREATE STAGE ON SCHEMA <% prefix %>_ADMIN.DCM TO ROLE <% prefix %>_DCM_PLANNER_PROD;
GRANT USAGE, OPERATE ON WAREHOUSE <% prefix %>_ADMIN_WH TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;
GRANT USAGE, OPERATE ON WAREHOUSE <% prefix %>_ADMIN_WH TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
GRANT USAGE, OPERATE ON WAREHOUSE <% prefix %>_ADMIN_WH TO ROLE <% prefix %>_DCM_DEPLOYER_PROD;
GRANT USAGE ON WAREHOUSE <% prefix %>_ADMIN_WH TO ROLE <% prefix %>_DCM_PLANNER_PROD;

-- Developers may create additional DEV projects (per-developer environments, docs/SDLC.md).
GRANT CREATE DCM PROJECT ON SCHEMA <% prefix %>_ADMIN.DCM TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;

-- Account-level privileges each deployer needs to create and govern the environment it manages.
-- One privilege per line with the feature that needs it:
--   CREATE DATABASE / WAREHOUSE / ROLE  environment containers and functional roles (01_infrastructure, 04_access)
--   MANAGE GRANTS                       required to issue GRANT INHERITED in DCM (04_access, access_macros)
--   EXECUTE DATA METRIC FUNCTION        DMF expectations run as the table owner (05_expectations)
--   EXECUTE TASK                        scheduled dbt build task owned by the deployer (06_orchestration)
--   APPLY MASKING POLICY                tag-based masking in dcm/post_deploy/01_tag_masking.sql (ALTER TAG)
--   APPLY ROW ACCESS POLICY / APPLY TAG attaching governance to dbt-owned marts (07_serve_and_attachments)
--   SNOWFLAKE.DATA_METRIC_USER          evaluating system DMFs on RAW and SERVE Dynamic Tables
GRANT CREATE DATABASE, CREATE WAREHOUSE, CREATE ROLE ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;
GRANT CREATE DATABASE, CREATE WAREHOUSE, CREATE ROLE ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
GRANT CREATE DATABASE, CREATE WAREHOUSE, CREATE ROLE ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_PROD;

GRANT MANAGE GRANTS ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;
GRANT MANAGE GRANTS ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
GRANT MANAGE GRANTS ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_PROD;

GRANT EXECUTE DATA METRIC FUNCTION ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;
GRANT EXECUTE DATA METRIC FUNCTION ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
GRANT EXECUTE DATA METRIC FUNCTION ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_PROD;
GRANT DATABASE ROLE SNOWFLAKE.DATA_METRIC_USER TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;
GRANT DATABASE ROLE SNOWFLAKE.DATA_METRIC_USER TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
GRANT DATABASE ROLE SNOWFLAKE.DATA_METRIC_USER TO ROLE <% prefix %>_DCM_DEPLOYER_PROD;

GRANT EXECUTE TASK ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;
GRANT EXECUTE TASK ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
GRANT EXECUTE TASK ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_PROD;

GRANT APPLY MASKING POLICY ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;
GRANT APPLY MASKING POLICY ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
GRANT APPLY MASKING POLICY ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_PROD;

GRANT APPLY ROW ACCESS POLICY ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;
GRANT APPLY ROW ACCESS POLICY ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
GRANT APPLY ROW ACCESS POLICY ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_PROD;

GRANT APPLY TAG ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;
GRANT APPLY TAG ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
GRANT APPLY TAG ON ACCOUNT TO ROLE <% prefix %>_DCM_DEPLOYER_PROD;

-- Who holds what. DEV: SYSADMIN and the operator running this script (in a team, an IdP or
-- SCIM group). The CI and PROD roles go to service users only, in 01_ci_identities.sql. The
-- PROD deployer is deliberately not granted to SYSADMIN, so no human inherits it; emergency
-- access is the recorded break-glass grant in setup/98_break_glass.sql.
GRANT ROLE <% prefix %>_DCM_DEPLOYER_DEV TO ROLE SYSADMIN;
SET bootstrap_user = CURRENT_USER();
GRANT ROLE <% prefix %>_DCM_DEPLOYER_DEV TO USER IDENTIFIER($bootstrap_user);

-- The DCM project objects. Created here, then handed to their owner role: ownership of a
-- DCM project can move only while it has never been deployed, so the transfer runs only
-- when the owner is not already the right role (re-runs stay no-ops).
CREATE DCM PROJECT IF NOT EXISTS <% prefix %>_ADMIN.DCM.<% prefix %>_DEV
  COMMENT = 'DCM project for the <% prefix %>_DEV environment';
CREATE DCM PROJECT IF NOT EXISTS <% prefix %>_ADMIN.DCM.<% prefix %>_CI
  COMMENT = 'DCM project for the <% prefix %>_CI environment (every pull request)';
CREATE DCM PROJECT IF NOT EXISTS <% prefix %>_ADMIN.DCM.<% prefix %>_PROD
  COMMENT = 'DCM project for the <% prefix %>_PROD environment (deployed from main only)';

EXECUTE IMMEDIATE $$
DECLARE
  current_owner VARCHAR;
BEGIN
  SHOW DCM PROJECTS LIKE '<% prefix %>_DEV' IN SCHEMA <% prefix %>_ADMIN.DCM;
  SELECT "owner" INTO :current_owner FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (current_owner <> '<% prefix %>_DCM_DEPLOYER_DEV') THEN
    GRANT OWNERSHIP ON DCM PROJECT <% prefix %>_ADMIN.DCM.<% prefix %>_DEV TO ROLE <% prefix %>_DCM_DEPLOYER_DEV;
  END IF;
  SHOW DCM PROJECTS LIKE '<% prefix %>_CI' IN SCHEMA <% prefix %>_ADMIN.DCM;
  SELECT "owner" INTO :current_owner FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (current_owner <> '<% prefix %>_DCM_DEPLOYER_CI') THEN
    GRANT OWNERSHIP ON DCM PROJECT <% prefix %>_ADMIN.DCM.<% prefix %>_CI TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
  END IF;
  SHOW DCM PROJECTS LIKE '<% prefix %>_PROD' IN SCHEMA <% prefix %>_ADMIN.DCM;
  SELECT "owner" INTO :current_owner FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (current_owner <> '<% prefix %>_DCM_DEPLOYER_PROD') THEN
    GRANT OWNERSHIP ON DCM PROJECT <% prefix %>_ADMIN.DCM.<% prefix %>_PROD TO ROLE <% prefix %>_DCM_DEPLOYER_PROD;
  END IF;
  -- The CI project grants the bridge role to the CI TRANSFORMER, so the CI deployer owns it.
  SHOW ROLES LIKE '<% prefix %>_CI_DEFER';
  SELECT "owner" INTO :current_owner FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (current_owner <> '<% prefix %>_DCM_DEPLOYER_CI') THEN
    GRANT OWNERSHIP ON ROLE <% prefix %>_CI_DEFER TO ROLE <% prefix %>_DCM_DEPLOYER_CI;
  END IF;
  RETURN 'owners checked';
END;
$$;

-- Least privilege for pull request plans and the nightly drift check: PLAN runs with the
-- owner's privileges but cannot deploy (Snowsight Workspaces don't support it; the CLI does).
GRANT PLAN ON DCM PROJECT <% prefix %>_ADMIN.DCM.<% prefix %>_PROD TO ROLE <% prefix %>_DCM_PLANNER_PROD;

SHOW DCM PROJECTS IN SCHEMA <% prefix %>_ADMIN.DCM;
