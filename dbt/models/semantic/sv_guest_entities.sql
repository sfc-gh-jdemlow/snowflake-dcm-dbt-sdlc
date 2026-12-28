{{ config(materialized='semantic_view', copy_grants=true) }}

TABLES (
    CUSTOMERS AS {{ ref('dim_customers') }}
        PRIMARY KEY (CUSTOMER_ID)
        WITH SYNONYMS = ('guests', 'buyers')
        COMMENT = 'Canonical non-PII ski resort guest dimension (one row per guest)'
)
DIMENSIONS (
    CUSTOMERS.CUSTOMER_ID AS CUSTOMERS.CUSTOMER_ID
        COMMENT = 'Unique guest identifier',
    CUSTOMERS.CUSTOMER_SEGMENT AS CUSTOMERS.CUSTOMER_SEGMENT
        WITH SYNONYMS = ('segment', 'persona')
        COMMENT = 'Guest persona segment'
        SAMPLE_VALUES ('beginner', 'day_tripper', 'expert_skier', 'group_corporate', 'local_pass_holder', 'vacation_family', 'weekend_warrior')
        IS_ENUM,
    CUSTOMERS.HOME_STATE AS CUSTOMERS.HOME_STATE
        WITH SYNONYMS = ('state', 'region')
        COMMENT = 'Two-letter US state of residence',
    CUSTOMERS.LOYALTY_TIER AS CUSTOMERS.LOYALTY_TIER
        WITH SYNONYMS = ('tier', 'loyalty')
        COMMENT = 'Guest loyalty program tier'
        SAMPLE_VALUES ('BRONZE', 'SILVER', 'GOLD', 'PLATINUM')
        IS_ENUM,
    CUSTOMERS.EMAIL_DOMAIN AS CUSTOMERS.EMAIL_DOMAIN
        COMMENT = 'Non-PII email domain extracted from masked RAW.CUSTOMERS',
    CUSTOMERS.SIGNUP_DATE AS CUSTOMERS.SIGNUP_DATE
        COMMENT = 'Date the guest joined the loyalty program'
)
METRICS (
    CUSTOMERS.GUEST_COUNT AS COUNT(CUSTOMERS.CUSTOMER_ID)
        WITH SYNONYMS = ('customers', 'total guests')
        COMMENT = 'Count of distinct registered guests'
)
COMMENT = 'dbt Layer 1: Shared base guest entity semantic view imported by domain views and perspectives'
