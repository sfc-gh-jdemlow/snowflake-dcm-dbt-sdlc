-- setup/99_teardown_bootstrap.sql  (v2)
-- Removes what setup/00_bootstrap.sql and setup/01_ci_identities.sql created. Run by
-- `CONFIRM=yes scripts/demo.sh teardown` only AFTER each DCM project has been purged by its
-- owner role and dropped (demo.sh teardown does that first, after setup/98_break_glass.sql).
-- Templated with `snow sql -D prefix=<DEMO_PREFIX>`.

USE ROLE ACCOUNTADMIN;

DROP DCM PROJECT IF EXISTS <% prefix %>_ADMIN.DCM.<% prefix %>_DEV;
DROP DCM PROJECT IF EXISTS <% prefix %>_ADMIN.DCM.<% prefix %>_CI;
DROP DCM PROJECT IF EXISTS <% prefix %>_ADMIN.DCM.<% prefix %>_PROD;

-- Users first: a network or authentication policy cannot be dropped while it is attached.
DROP USER IF EXISTS SVC_<% prefix %>_CI;
DROP USER IF EXISTS SVC_<% prefix %>_PROD;
DROP USER IF EXISTS SVC_<% prefix %>_PLANNER;
DROP NETWORK POLICY IF EXISTS <% prefix %>_GITHUB_ACTIONS;
DROP AUTHENTICATION POLICY IF EXISTS <% prefix %>_ADMIN.SECURITY.GITHUB_ACTIONS_OIDC_ONLY;

DROP DATABASE IF EXISTS <% prefix %>_ADMIN;
DROP WAREHOUSE IF EXISTS <% prefix %>_ADMIN_WH;
DROP ROLE IF EXISTS <% prefix %>_CI_DEFER;
DROP ROLE IF EXISTS <% prefix %>_DCM_PLANNER_PROD;
DROP ROLE IF EXISTS <% prefix %>_DCM_DEPLOYER_DEV;
DROP ROLE IF EXISTS <% prefix %>_DCM_DEPLOYER_CI;
DROP ROLE IF EXISTS <% prefix %>_DCM_DEPLOYER_PROD;

SHOW DATABASES LIKE '<% prefix %>%';
SHOW WAREHOUSES LIKE '<% prefix %>%';
SHOW ROLES LIKE '<% prefix %>%';
SHOW USERS LIKE 'SVC_<% prefix %>%';
