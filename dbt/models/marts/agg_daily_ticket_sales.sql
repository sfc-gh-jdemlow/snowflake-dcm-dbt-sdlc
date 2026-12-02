{{
    config(
        materialized='dynamic_table',
        snowflake_warehouse=target.warehouse,
        target_lag='DOWNSTREAM',
        refresh_mode='AUTO',
        initialize='ON_CREATE',
        transient=false
    )
}}

-- Daily ticket revenue and volume by segment and home state, materialized as a Snowflake
-- Dynamic Table managed by dbt. target_lag='DOWNSTREAM' delegates scheduled refreshes to
-- the DCM orchestration task DAG; initialize='ON_CREATE' lets dbt build test immediately.
select
    sales.purchase_date,
    customers.customer_segment,
    customers.home_state,
    count(*) as sales_count,
    sum(sales.quantity) as tickets_sold,
    sum(sales.purchase_amount) as revenue,
    sum(coalesce(sales.discount_amount, 0)) as total_discounts
from {{ ref('fct_ticket_sales') }} as sales
inner join {{ ref('dim_customers') }} as customers
    on sales.customer_id = customers.customer_id
group by 1, 2, 3
