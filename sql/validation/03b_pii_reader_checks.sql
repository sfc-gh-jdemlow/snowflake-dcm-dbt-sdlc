-- sql/validation/03b_pii_reader_checks.sql  [DCM]
-- PII_READER sees clear text. Run in DEV and CI only: `scripts/demo.sh validate` skips this
-- file in PROD, where the pipeline's service user is deliberately not granted PII_READER
-- (pii_reader_for_users: false in dcm/manifest.yml).

USE SECONDARY ROLES NONE;
USE ROLE <% pii_reader_role %>;
USE WAREHOUSE <% wh %>;

SELECT 'pii_reader_sees_clear_text' AS CHECK_NAME,
       CASE WHEN COUNT(*) = 0 THEN 'SKIP'
            WHEN COUNT_IF(NOT STARTSWITH(EMAIL, '*****') AND FIRST_NAME <> '*****') = COUNT(*) THEN 'PASS'
            ELSE 'FAIL' END AS STATUS,
       'emails in clear text: ' || COUNT_IF(NOT STARTSWITH(EMAIL, '*****')) || ' of ' || COUNT(*) AS DETAIL
FROM <% db %>.RAW.CUSTOMERS;
