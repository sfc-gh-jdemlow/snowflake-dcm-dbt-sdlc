-- setup/98_break_glass.sql
-- Emergency or teardown access to the CI and PROD environments. No human holds the CI or
-- PROD deployer role, and ownership of a deployed DCM project cannot be transferred, so the
-- only way for a person to purge or repair those projects is for ACCOUNTADMIN to grant the
-- owner role to that person. The grant is recorded (SNOWFLAKE.ACCOUNT_USAGE.GRANTS_TO_USERS
-- and query history); revoke it as soon as the work is done:
--   REVOKE ROLE <prefix>_DCM_DEPLOYER_PROD FROM USER <you>;
-- Run by `CONFIRM=yes scripts/demo.sh teardown`, which then drops every role in
-- setup/99_teardown_bootstrap.sql. Templated with snow sql -D prefix=<DEMO_PREFIX>.

USE ROLE ACCOUNTADMIN;
SET operator = CURRENT_USER();
GRANT ROLE <% prefix %>_DCM_DEPLOYER_DEV TO USER IDENTIFIER($operator);
GRANT ROLE <% prefix %>_DCM_DEPLOYER_CI TO USER IDENTIFIER($operator);
GRANT ROLE <% prefix %>_DCM_DEPLOYER_PROD TO USER IDENTIFIER($operator);
