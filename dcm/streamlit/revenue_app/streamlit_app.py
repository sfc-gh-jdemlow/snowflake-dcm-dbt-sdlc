import streamlit as st
from snowflake.snowpark.context import get_active_session

session = get_active_session()
db = session.sql("SELECT CURRENT_DATABASE()").collect()[0][0]

st.title("Ski Resort Ticket Revenue")
st.caption(
    f"Environment: `{db}` — reads DCM-governed `SERVE.DAILY_REVENUE` and "
    "`SERVE.TICKET_SALES_ANALYTICS` built on top of dbt marts."
)

daily_df = session.sql(
    f"""
    SELECT PURCHASE_DATE, CUSTOMER_SEGMENT, HOME_STATE, REVENUE, TICKETS_SOLD
    FROM {db}.SERVE.DAILY_REVENUE
    ORDER BY PURCHASE_DATE
    """
).to_pandas()

if daily_df.empty:
    st.info("No rows yet. Load fixture batches and refresh the Dynamic Tables.")
else:
    col1, col2, col3 = st.columns(3)
    col1.metric("Total Revenue", f"${daily_df['REVENUE'].sum():,.2f}")
    col2.metric("Tickets Sold", f"{int(daily_df['TICKETS_SOLD'].sum()):,}")
    col3.metric("Visible States", f"{daily_df['HOME_STATE'].nunique()}")

    st.subheader("Daily Revenue by Customer Segment")
    st.bar_chart(daily_df, x="PURCHASE_DATE", y="REVENUE", color="CUSTOMER_SEGMENT")

    st.subheader("Revenue by Loyalty Tier (Semantic View)")
    sem_df = session.sql(
        f"""
        SELECT *
        FROM SEMANTIC_VIEW(
            {db}.SERVE.TICKET_SALES_ANALYTICS
            DIMENSIONS CUSTOMERS.LOYALTY_TIER
            METRICS SALES.TOTAL_REVENUE, SALES.TICKETS_SOLD, SALES.SALE_COUNT
        )
        ORDER BY TOTAL_REVENUE DESC
        """
    ).to_pandas()
    st.dataframe(sem_df, use_container_width=True)
