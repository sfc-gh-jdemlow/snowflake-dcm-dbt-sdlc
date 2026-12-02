{{
    config(
        materialized='incremental',
        unique_key='customer_id',
        incremental_strategy='merge',
        on_schema_change='append_new_columns',
        post_hook="ALTER TABLE {{ this }} SET CHANGE_TRACKING = TRUE"
    )
}}

-- One row per guest, no personal data: the dimension every report and consumer joins to.
-- Incremental merge keeps table identity across runs so DCM-attached tags and downstream
-- Dynamic Tables / Semantic Views stay intact; on_schema_change='append_new_columns'
-- contrasts with fct_ticket_sales's stricter on_schema_change='fail'.
select
    customer_id,
    customer_segment,
    home_state,
    signup_date,
    email_domain,
    loyalty_tier,
    _loaded_at
from {{ ref('stg_customers') }}
{{ incremental_watermark('_loaded_at') }}
