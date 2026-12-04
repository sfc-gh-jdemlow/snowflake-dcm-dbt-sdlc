-- Staging view over the DCM-owned RAW.TICKET_SALES contract: one row per sale, typed by the
-- RAW table definition, with the load metadata kept for the incremental fact.
select
    sale_id,
    customer_id,
    ticket_type_id,
    purchase_date,
    visit_date,
    quantity,
    unit_price,
    purchase_amount,
    discount_amount,
    promo_code,
    sales_channel,
    _source_file,
    _loaded_at
from {{ source('raw', 'ticket_sales') }}
