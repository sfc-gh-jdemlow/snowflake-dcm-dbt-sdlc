-- 02_landing.sql  [DCM]
-- The landing contract: file format, stage, and the two RAW tables dbt reads as sources.
-- DCM owns these because their columns ARE the interface between ingestion and dbt: a
-- column change here is a contract change, so it goes through plan -> review -> deploy.
-- Rows are loaded by COPY INTO (sql/load/load_batch.sql), which is neither DCM nor dbt.
--
-- Contract rules this demo follows: add columns only at the END of a table, never rename a
-- column (DCM plans a rename as drop + add, which loses data), and never change a type to an
-- incompatible one (CREATE OR ALTER rejects it).
{% set db = prefix ~ '_' ~ env %}

DEFINE FILE FORMAT {{db}}.RAW.CSV_FORMAT
    TYPE = 'CSV'
    PARSE_HEADER = TRUE
    FIELD_OPTIONALLY_ENCLOSED_BY = '"'
    NULL_IF = ('')
    EMPTY_FIELD_AS_NULL = TRUE
    ERROR_ON_COLUMN_COUNT_MISMATCH = FALSE
    COMMENT = 'DCM: header-aware CSV so COPY INTO can MATCH_BY_COLUMN_NAME';

DEFINE STAGE {{db}}.RAW.LANDING_STAGE
    DIRECTORY = (ENABLE = TRUE)
    FILE_FORMAT = (FORMAT_NAME = '{{db}}.RAW.CSV_FORMAT')
    ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE')
    COMMENT = 'DCM: internal landing zone; LOADER uploads batch files under <batch>/<table>/';

DEFINE TABLE {{db}}.RAW.CUSTOMERS (
    CUSTOMER_ID VARCHAR(12) NOT NULL COMMENT 'Guest business key, e.g. C00001',
    FIRST_NAME VARCHAR(50) COMMENT 'PII (NAME); masked unless the session holds PII_READER',
    LAST_NAME VARCHAR(50) COMMENT 'PII (NAME); masked unless the session holds PII_READER',
    EMAIL VARCHAR(120) COMMENT 'PII (EMAIL); masked to *****@<domain> unless PII_READER',
    PHONE VARCHAR(20) COMMENT 'PII (PHONE); masked unless the session holds PII_READER',
    CUSTOMER_SEGMENT VARCHAR(30) NOT NULL COMMENT 'Guest persona (7 values); dbt groups revenue by it',
    HOME_STATE VARCHAR(2) COMMENT 'Two-letter US state of residence',
    SIGNUP_DATE DATE COMMENT 'Date the guest profile was created',
    _SOURCE_FILE VARCHAR(300) COMMENT 'Stage file the row came from (COPY INTO metadata)',
    _LOADED_AT TIMESTAMP_LTZ COMMENT 'When COPY INTO scanned the file (drives dbt source freshness)',
    LOYALTY_TIER VARCHAR(20) COMMENT 'Guest loyalty tier: BRONZE, SILVER, GOLD, PLATINUM (Step 3: added at the end, nullable)'
)
DATA_RETENTION_TIME_IN_DAYS = {{retention_days}}
CHANGE_TRACKING = TRUE
DATA_METRIC_SCHEDULE = 'TRIGGER_ON_CHANGES'
COMMENT = 'DCM: guest profile snapshot, fully reloaded each batch';

DEFINE TABLE {{db}}.RAW.TICKET_SALES (
    SALE_ID VARCHAR(16) NOT NULL COMMENT 'Sale business key, e.g. S0000001',
    CUSTOMER_ID VARCHAR(12) NOT NULL COMMENT 'Buyer; joins RAW.CUSTOMERS.CUSTOMER_ID',
    TICKET_TYPE_ID VARCHAR(20) NOT NULL COMMENT 'Joins the dbt seed ticket_types',
    PURCHASE_DATE DATE NOT NULL COMMENT 'Date the ticket was bought',
    VISIT_DATE DATE COMMENT 'First planned ski day',
    QUANTITY NUMBER(4,0) NOT NULL COMMENT 'Tickets in the sale',
    UNIT_PRICE NUMBER(10,2) NOT NULL COMMENT 'Price per ticket in USD',
    PURCHASE_AMOUNT NUMBER(12,2) NOT NULL COMMENT 'QUANTITY x UNIT_PRICE in USD',
    SALES_CHANNEL VARCHAR(20) COMMENT 'online, ticket_window, or partner',
    _SOURCE_FILE VARCHAR(300) COMMENT 'Stage file the row came from (COPY INTO metadata)',
    _LOADED_AT TIMESTAMP_LTZ COMMENT 'When COPY INTO scanned the file (drives dbt incremental + freshness)',
    DISCOUNT_AMOUNT NUMBER(12,2) COMMENT 'Discount on the sale in USD (F5: added at the end, nullable)',
    PROMO_CODE VARCHAR(30) COMMENT 'Promotional code on the sale (F5 replay: added at the end, nullable)'
)
DATA_RETENTION_TIME_IN_DAYS = {{retention_days}}
CHANGE_TRACKING = TRUE
DATA_METRIC_SCHEDULE = 'TRIGGER_ON_CHANGES'
COMMENT = 'DCM: append-only ticket sales; each batch adds new files';
