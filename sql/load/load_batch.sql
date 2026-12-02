-- sql/load/load_batch.sql  [neither DCM nor dbt]
-- Loads one batch from @RAW.LANDING_STAGE into the DCM-defined RAW tables. Run as the LOADER
-- role by `scripts/demo.sh load <batch>`, which first uploads data/<batch>/<table>.csv to
-- @RAW.LANDING_STAGE/<batch>/<table>/ with `snow stage copy`.
-- Templated with snow sql -D: db, batch.
--
-- Ingestion belongs to neither tool on purpose: DCM defines WHERE data lands (tables, stage,
-- file format, grants) and dbt defines WHAT happens to it next. MATCH_BY_COLUMN_NAME maps
-- CSV headers to table columns, so a batch that adds a column (batch_2 adds LOYALTY_TIER)
-- loads only after DCM has added that column to the contract.

-- Guest profiles are a full snapshot: replace them on every batch.
TRUNCATE TABLE <% db %>.RAW.CUSTOMERS;

COPY INTO <% db %>.RAW.CUSTOMERS
  FROM @<% db %>.RAW.LANDING_STAGE/<% batch %>/customers/
  FILE_FORMAT = (FORMAT_NAME = '<% db %>.RAW.CSV_FORMAT')
  MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE
  INCLUDE_METADATA = (_SOURCE_FILE = METADATA$FILENAME, _LOADED_AT = METADATA$START_SCAN_TIME)
  ON_ERROR = ABORT_STATEMENT
  FORCE = TRUE;

-- Ticket sales are append-only: each batch adds new files, and COPY load metadata skips
-- any file that was already loaded, so re-running a batch is a no-op.
COPY INTO <% db %>.RAW.TICKET_SALES
  FROM @<% db %>.RAW.LANDING_STAGE/<% batch %>/ticket_sales/
  FILE_FORMAT = (FORMAT_NAME = '<% db %>.RAW.CSV_FORMAT')
  MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE
  INCLUDE_METADATA = (_SOURCE_FILE = METADATA$FILENAME, _LOADED_AT = METADATA$START_SCAN_TIME)
  ON_ERROR = ABORT_STATEMENT;

SELECT 'CUSTOMERS' AS TABLE_NAME, COUNT(*) AS ROW_COUNT,
       COUNT(DISTINCT _SOURCE_FILE) AS SOURCE_FILES, MAX(_LOADED_AT) AS LAST_LOADED_AT
FROM <% db %>.RAW.CUSTOMERS
UNION ALL
SELECT 'TICKET_SALES', COUNT(*), COUNT(DISTINCT _SOURCE_FILE), MAX(_LOADED_AT)
FROM <% db %>.RAW.TICKET_SALES;
