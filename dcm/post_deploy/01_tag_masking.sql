-- dcm/post_deploy/01_tag_masking.sql
-- Tag-based masking: associates PII_STRING_MASK with the GOVERNANCE.PII_TYPE tag so any
-- future column tagged PII_TYPE is masked automatically. Direct column attachments in
-- 03_governance.sql take precedence when both apply.
--
-- Runs via `post-scripts-path: "post_deploy"` in snowflakedb/snowflake-actions/dcm/deploy
-- (CI and PROD) and via `scripts/demo.sh dcm-deploy` (DEV). Unset before PURGE.
ALTER TAG {{prefix}}_{{env}}.GOVERNANCE.PII_TYPE
  SET MASKING POLICY {{prefix}}_{{env}}.GOVERNANCE.PII_STRING_MASK FORCE;
