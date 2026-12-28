import streamlit as st
from snowflake.snowpark.context import get_active_session

session = get_active_session()
db = session.sql("SELECT CURRENT_DATABASE()").collect()[0][0]


@st.cache_data(ttl=300)
def run_query(sql: str):
    return session.sql(sql).to_pandas()


st.set_page_config(page_title="Ski resort revenue and semantic views", layout="wide")
st.title("Ski resort ticket revenue")
st.caption(
    f"Environment: `{db}` — reads DCM-governed `SERVE.DAILY_REVENUE` and the 3-layer "
    "Composable Semantic Views (`SV_GUEST_ENTITIES` -> `TICKET_SALES_ANALYTICS` -> Perspectives)."
)

daily_df = run_query(
    f"""
    SELECT PURCHASE_DATE, CUSTOMER_SEGMENT, HOME_STATE, REVENUE, TICKETS_SOLD
    FROM {db}.SERVE.DAILY_REVENUE
    ORDER BY PURCHASE_DATE
    """
)

if daily_df.empty:
    st.info("No rows yet. Load fixture batches and refresh the Dynamic Tables.")
else:
    col1, col2, col3 = st.columns(3)
    col1.metric("Total revenue", f"${daily_df['REVENUE'].sum():,.2f}")
    col2.metric("Tickets sold", f"{int(daily_df['TICKETS_SOLD'].sum()):,}")
    col3.metric("Visible states (RAP)", f"{daily_df['HOME_STATE'].nunique()}")

    st.subheader("Daily revenue by customer segment")
    st.bar_chart(daily_df, x="PURCHASE_DATE", y="REVENUE", color="CUSTOMER_SEGMENT")

    st.divider()
    st.subheader("Composable Semantic View Perspectives & LOD metrics")

    perspective = st.selectbox(
        "Select semantic perspective",
        options=[
            "Executive Revenue Perspective (SV_EXEC_REVENUE_PERSPECTIVE)",
            "Regional Ops Perspective (SV_REGIONAL_OPS_PERSPECTIVE)",
            "Core Domain View — Cumulative & Ratio (TICKET_SALES_ANALYTICS)",
        ],
    )

    if perspective.startswith("Executive"):
        sv_sql = f"""
        SELECT *
        FROM SEMANTIC_VIEW(
            {db}.SERVE.SV_EXEC_REVENUE_PERSPECTIVE
            DIMENSIONS CUSTOMERS.LOYALTY_TIER
            METRICS SALES.TOTAL_REVENUE, NET_REVENUE, AVG_ORDER_VALUE, DISCOUNT_RATE,
                    PCT_OF_GRAND_TOTAL_REVENUE, AVG_GUEST_REVENUE_IN_GROUP
        )
        ORDER BY TOTAL_REVENUE DESC
        """
        st.caption(
            "Selective diamond import from `SV_GUEST_ENTITIES` + `TICKET_SALES_ANALYTICS` "
            "(`AI_VERIFIED_QUERIES INCLUDE`). Shows scalar `FIXED ()` grand-total share and "
            "`INCLUDE DIMENSIONS (CUSTOMERS.CUSTOMER_ID)` average guest spend."
        )
        df = run_query(sv_sql)
        st.dataframe(df)
        st.bar_chart(df, x="LOYALTY_TIER", y="AVG_GUEST_REVENUE_IN_GROUP")

    elif perspective.startswith("Regional"):
        sv_sql = f"""
        SELECT *
        FROM SEMANTIC_VIEW(
            {db}.SERVE.SV_REGIONAL_OPS_PERSPECTIVE
            DIMENSIONS CUSTOMERS.HOME_STATE, SALES.TICKET_CATEGORY
            METRICS SALES.TOTAL_REVENUE, SALES.TICKETS_SOLD, PCT_OF_STATE_REVENUE_BY_CATEGORY
        )
        ORDER BY HOME_STATE, TOTAL_REVENUE DESC
        """
        st.caption(
            "Selective diamond import (`AI_VERIFIED_QUERIES IGNORE`) scoped to regional operations. "
            "Uses `EXCLUDE DIMENSIONS (SALES.TICKET_CATEGORY)` so category shares sum to 100% within every state."
        )
        df = run_query(sv_sql)
        st.dataframe(df)
        st.bar_chart(df, x="HOME_STATE", y="TOTAL_REVENUE", color="TICKET_CATEGORY")

    else:
        sv_sql = f"""
        SELECT *
        FROM SEMANTIC_VIEW(
            {db}.SERVE.TICKET_SALES_ANALYTICS
            DIMENSIONS SALES.PURCHASE_MONTH
            METRICS SALES.TOTAL_REVENUE, NET_REVENUE, SALES.REVENUE_RUNNING_TOTAL, AVG_ORDER_VALUE
        )
        ORDER BY PURCHASE_MONTH
        """
        st.caption(
            "Core domain semantic view showing MetricFlow-parity derived/ratio metrics and a "
            "`PARTITION BY EXCLUDING` window metric replacing MetricFlow cumulative metrics."
        )
        df = run_query(sv_sql)
        st.dataframe(df)
        st.line_chart(df, x="PURCHASE_MONTH", y="REVENUE_RUNNING_TOTAL")

    with st.expander("Inspect Semantic SQL"):
        st.code(sv_sql.strip(), language="sql")
