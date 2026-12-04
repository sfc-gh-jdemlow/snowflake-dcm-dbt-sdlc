{{
    config(
        materialized='incremental',
        unique_key='sale_id',
        incremental_strategy='merge',
        on_schema_change='fail',
        post_hook="ALTER TABLE {{ this }} SET CHANGE_TRACKING = TRUE"
    )
}}

-- One row per ticket sale, enriched from the ticket_types seed.
-- Incremental on the COPY INTO load time: each run merges only rows loaded after the newest
-- row already in the table. on_schema_change='fail' makes a column added upstream stop the
-- run instead of silently diverging (scenario F5); the fix is a reviewed --full-refresh.
with sales as (

    select * from {{ ref('stg_ticket_sales') }}
    {{ incremental_watermark('_loaded_at') }}

),

ticket_types as (

    select * from {{ ref('ticket_types') }}

)

select
    sales.sale_id,
    sales.customer_id,
    sales.ticket_type_id,
    ticket_types.ticket_name,
    ticket_types.ticket_category,
    sales.purchase_date,
    date_trunc('month', sales.purchase_date)::date as purchase_month,
    sales.visit_date,
    sales.quantity,
    sales.unit_price,
    sales.purchase_amount,
    sales.discount_amount,
    sales.promo_code,
    sales.sales_channel,
    sales._loaded_at
from sales
left join ticket_types
    on sales.ticket_type_id = ticket_types.ticket_type_id
