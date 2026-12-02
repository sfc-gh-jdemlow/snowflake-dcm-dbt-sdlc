-- Monthly revenue by loyalty tier: the new consumer table that Step 4 adds once DCM has
-- shipped LOYALTY_TIER (Step 3). A new model instead of a new column on
-- rpt_revenue_by_segment_monthly, so that table's enforced contract stays exactly as it was.
select
    sales.purchase_month::date as purchase_month,
    customers.loyalty_tier::varchar(20) as loyalty_tier,
    count(*)::number(18, 0) as sales_count,
    count(distinct sales.customer_id)::number(18, 0) as customers,
    sum(sales.purchase_amount)::number(18, 2) as revenue
from {{ ref('fct_ticket_sales') }} as sales
inner join {{ ref('dim_customers') }} as customers
    on sales.customer_id = customers.customer_id
group by 1, 2
