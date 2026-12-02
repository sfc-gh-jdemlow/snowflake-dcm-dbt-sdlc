-- Monthly revenue by guest segment and ticket category: the table analysts consume.
-- Its columns and types are an enforced dbt contract (_reporting.yml), so a change that would
-- alter this interface fails the build instead of reaching ANALYST queries.
select
    sales.purchase_month::date as purchase_month,
    customers.customer_segment::varchar(30) as customer_segment,
    sales.ticket_category::varchar(30) as ticket_category,
    count(*)::number(18, 0) as sales_count,
    sum(sales.quantity)::number(18, 0) as tickets_sold,
    count(distinct sales.customer_id)::number(18, 0) as customers,
    sum(sales.purchase_amount)::number(18, 2) as revenue
from {{ ref('fct_ticket_sales') }} as sales
inner join {{ ref('dim_customers') }} as customers
    on sales.customer_id = customers.customer_id
group by 1, 2, 3
