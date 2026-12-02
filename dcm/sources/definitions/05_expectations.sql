-- 05_expectations.sql  [DCM]
-- Source-side data quality: expectations on the RAW contract, checked by `snow dcm test`
-- after every load. They catch bad batches before dbt runs; dbt's own tests (dbt/models)
-- catch problems in the transformed layers. F4 shows both layers firing on one bad batch.
-- The DMFs run as the table owner (the DCM deployer), which holds
-- EXECUTE DATA METRIC FUNCTION from setup/00_bootstrap.sql.
{% set db = prefix ~ '_' ~ env %}

ATTACH DATA METRIC FUNCTION SNOWFLAKE.CORE.NULL_COUNT
    TO TABLE {{db}}.RAW.CUSTOMERS
    ON (CUSTOMER_ID)
    EXPECTATION CUSTOMER_ID_REQUIRED (value = 0);

ATTACH DATA METRIC FUNCTION SNOWFLAKE.CORE.DUPLICATE_COUNT
    TO TABLE {{db}}.RAW.CUSTOMERS
    ON (CUSTOMER_ID)
    EXPECTATION CUSTOMER_ID_UNIQUE (value = 0);

ATTACH DATA METRIC FUNCTION SNOWFLAKE.CORE.NULL_COUNT
    TO TABLE {{db}}.RAW.TICKET_SALES
    ON (SALE_ID)
    EXPECTATION SALE_ID_REQUIRED (value = 0);

ATTACH DATA METRIC FUNCTION SNOWFLAKE.CORE.DUPLICATE_COUNT
    TO TABLE {{db}}.RAW.TICKET_SALES
    ON (SALE_ID)
    EXPECTATION SALE_ID_UNIQUE (value = 0);

ATTACH DATA METRIC FUNCTION SNOWFLAKE.CORE.MIN
    TO TABLE {{db}}.RAW.TICKET_SALES
    ON (PURCHASE_AMOUNT)
    EXPECTATION PURCHASE_AMOUNT_NOT_NEGATIVE (value >= 0);

-- Step 3: LOYALTY_TIER joins the contract. It is nullable during the expand phase (rows
-- loaded before the change have no tier), so the expectation checks validity, not presence.
DEFINE DATA METRIC FUNCTION {{db}}.GOVERNANCE.INVALID_LOYALTY_TIER_COUNT(
    TABLE_NAME TABLE(COLUMN_VALUE VARCHAR)
)
RETURNS NUMBER
AS
$$
    SELECT COUNT(CASE WHEN COLUMN_VALUE NOT IN ('BRONZE', 'SILVER', 'GOLD', 'PLATINUM') THEN 1 END)
    FROM TABLE_NAME
$$;

ATTACH DATA METRIC FUNCTION {{db}}.GOVERNANCE.INVALID_LOYALTY_TIER_COUNT
    TO TABLE {{db}}.RAW.CUSTOMERS
    ON (LOYALTY_TIER)
    EXPECTATION LOYALTY_TIER_ACCEPTED_VALUES (value = 0);
