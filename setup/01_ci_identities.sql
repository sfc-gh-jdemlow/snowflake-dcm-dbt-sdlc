-- setup/01_ci_identities.sql
-- The three CI/CD service users, run as ACCOUNTADMIN by
--   CONFIRM=yes scripts/demo.sh ci-identities 'repo:<owner>@<owner_id>/<repo>@<repo_id>'
-- after the GitHub repository exists: for repositories created after 2026-07-15, GitHub's
-- OIDC subject embeds the immutable owner and repository IDs. The connections workflow
-- prints the exact subject each GitHub Environment receives (.github/workflows/connections.yml).
--
-- No passwords, keys, or GitHub secrets: each user authenticates only with a short-lived
-- GitHub Actions OIDC token whose subject matches its GitHub Environment:
--   SVC_<prefix>_CI       subject <repo>:environment:CI         pr.yml (CI deploy + PROD plan)
--   SVC_<prefix>_PROD     subject <repo>:environment:PROD       deploy.yml, load.yml (reviewer-gated)
--   SVC_<prefix>_PLANNER  subject <repo>:environment:PROD_PLAN  drift.yml (nightly PLAN only, no reviewer)
--
-- Templated with snow sql -D prefix=<DEMO_PREFIX> -D subject_prefix=<repo part of the subject>.
-- Idempotent: re-running it resets all three users' identities, policies, and role grants.

USE ROLE ACCOUNTADMIN;

-- GitHub-hosted runners only (Snowflake-managed network rule), attached to these service users
-- only. The account-level network policy is unchanged; a user-level policy takes precedence.
CREATE NETWORK POLICY IF NOT EXISTS <% prefix %>_GITHUB_ACTIONS
  ALLOWED_NETWORK_RULE_LIST = ('SNOWFLAKE.NETWORK_SECURITY.GITHUBACTIONS_GLOBAL')
  COMMENT = 'GitHub-hosted Actions runners; attached only to the <% prefix %> CI/CD service users';

-- These users can sign in only with an OIDC token from GitHub Actions.
CREATE AUTHENTICATION POLICY IF NOT EXISTS <% prefix %>_ADMIN.SECURITY.GITHUB_ACTIONS_OIDC_ONLY
  AUTHENTICATION_METHODS = ('WORKLOAD_IDENTITY')
  WORKLOAD_IDENTITY_POLICY = (
    ALLOWED_PROVIDERS = (OIDC)
    ALLOWED_OIDC_ISSUERS = ('https://token.actions.githubusercontent.com')
  )
  COMMENT = 'Workload identity federation from GitHub Actions only (no password, key pair, or PAT)';

CREATE USER IF NOT EXISTS SVC_<% prefix %>_CI
  TYPE = SERVICE
  DEFAULT_ROLE = <% prefix %>_DCM_DEPLOYER_CI
  DEFAULT_WAREHOUSE = <% prefix %>_ADMIN_WH
  COMMENT = 'GitHub Actions CI environment: deploy CI, plan PROD (PLAN only)';
ALTER USER SVC_<% prefix %>_CI SET WORKLOAD_IDENTITY = (
  TYPE = OIDC
  ISSUER = 'https://token.actions.githubusercontent.com'
  SUBJECT = '<% subject_prefix %>:environment:CI'
);

CREATE USER IF NOT EXISTS SVC_<% prefix %>_PROD
  TYPE = SERVICE
  DEFAULT_ROLE = <% prefix %>_DCM_DEPLOYER_PROD
  DEFAULT_WAREHOUSE = <% prefix %>_ADMIN_WH
  COMMENT = 'GitHub Actions PROD environment (reviewer-gated): deploy PROD and load batches';
ALTER USER SVC_<% prefix %>_PROD SET WORKLOAD_IDENTITY = (
  TYPE = OIDC
  ISSUER = 'https://token.actions.githubusercontent.com'
  SUBJECT = '<% subject_prefix %>:environment:PROD'
);

CREATE USER IF NOT EXISTS SVC_<% prefix %>_PLANNER
  TYPE = SERVICE
  DEFAULT_ROLE = <% prefix %>_DCM_PLANNER_PROD
  DEFAULT_WAREHOUSE = <% prefix %>_ADMIN_WH
  COMMENT = 'GitHub Actions PROD_PLAN environment: nightly drift check (PLAN only, cannot deploy)';
ALTER USER SVC_<% prefix %>_PLANNER SET WORKLOAD_IDENTITY = (
  TYPE = OIDC
  ISSUER = 'https://token.actions.githubusercontent.com'
  SUBJECT = '<% subject_prefix %>:environment:PROD_PLAN'
);

ALTER USER SVC_<% prefix %>_CI SET NETWORK_POLICY = <% prefix %>_GITHUB_ACTIONS;
ALTER USER SVC_<% prefix %>_PROD SET NETWORK_POLICY = <% prefix %>_GITHUB_ACTIONS;
ALTER USER SVC_<% prefix %>_PLANNER SET NETWORK_POLICY = <% prefix %>_GITHUB_ACTIONS;
ALTER USER SVC_<% prefix %>_CI SET AUTHENTICATION POLICY <% prefix %>_ADMIN.SECURITY.GITHUB_ACTIONS_OIDC_ONLY FORCE;
ALTER USER SVC_<% prefix %>_PROD SET AUTHENTICATION POLICY <% prefix %>_ADMIN.SECURITY.GITHUB_ACTIONS_OIDC_ONLY FORCE;
ALTER USER SVC_<% prefix %>_PLANNER SET AUTHENTICATION POLICY <% prefix %>_ADMIN.SECURITY.GITHUB_ACTIONS_OIDC_ONLY FORCE;

-- Deployer and planner roles. Functional roles (LOADER, TRANSFORMER, ANALYST, STEWARD, and
-- PII_READER in CI) are granted by DCM itself from functional_role_users in dcm/manifest.yml.
GRANT ROLE <% prefix %>_DCM_DEPLOYER_CI TO USER SVC_<% prefix %>_CI;
GRANT ROLE <% prefix %>_DCM_PLANNER_PROD TO USER SVC_<% prefix %>_CI;
GRANT ROLE <% prefix %>_DCM_DEPLOYER_PROD TO USER SVC_<% prefix %>_PROD;
GRANT ROLE <% prefix %>_DCM_PLANNER_PROD TO USER SVC_<% prefix %>_PLANNER;

-- Ensure SVC_PROD no longer holds the separate PLANNER role if upgraded from an earlier setup.
EXECUTE IMMEDIATE $$
DECLARE
  has_planner INTEGER;
BEGIN
  SHOW GRANTS TO USER SVC_<% prefix %>_PROD;
  SELECT COUNT(*) INTO :has_planner FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
   WHERE "role" = '<% prefix %>_DCM_PLANNER_PROD';
  IF (has_planner > 0) THEN
    REVOKE ROLE <% prefix %>_DCM_PLANNER_PROD FROM USER SVC_<% prefix %>_PROD;
  END IF;
  RETURN 'checked SVC_PROD grants';
END;
$$;

SHOW USER WORKLOAD IDENTITY AUTHENTICATION METHODS FOR USER SVC_<% prefix %>_CI;
SHOW USER WORKLOAD IDENTITY AUTHENTICATION METHODS FOR USER SVC_<% prefix %>_PROD;
SHOW USER WORKLOAD IDENTITY AUTHENTICATION METHODS FOR USER SVC_<% prefix %>_PLANNER;
SHOW GRANTS TO USER SVC_<% prefix %>_CI;
SHOW GRANTS TO USER SVC_<% prefix %>_PROD;
SHOW GRANTS TO USER SVC_<% prefix %>_PLANNER;
