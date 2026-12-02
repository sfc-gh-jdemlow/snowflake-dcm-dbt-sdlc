{% docs __overview__ %}
# DBT_PROJECT_EXAMPLE: the dbt half

This project turns the RAW tables that **Snowflake DCM** defines into analytics. The split is
deliberate:

| Layer | Owner | Why |
|---|---|---|
| Database, schemas, warehouse, roles, grants | DCM | Long-lived platform objects, reviewed with `snow dcm plan` |
| RAW tables, stage, file format | DCM | They are the contract between ingestion and dbt |
| PII tag, masking policy, source expectations | DCM | Governance must hold for every reader, not just dbt |
| Staging views, marts, reporting, seed, tests, docs | dbt | Transformation logic changes often and is tested as code |
| Loading the CSV batches | neither | `COPY INTO` run by the LOADER role |

dbt never creates schemas or grants: every schema is managed access and owned by DCM, and
DCM's future grants decide who can read what dbt builds. dbt never sees clear-text PII:
`stg_customers` keeps only the email domain, which survives the masking policy by design.

Schema changes flow **DCM first, dbt second**: DCM ships only changes the deployed dbt code
can tolerate (add a column at the end), dbt then adopts the new column, and removals come in
a later, separately reviewed release.
{% enddocs %}

{% docs raw_source %}
RAW tables defined by the DCM project (`dcm/sources/definitions/02_landing.sql`) and loaded by
`COPY INTO`. dbt treats them as a read-only contract: column changes happen in DCM first.
{% enddocs %}

{% docs customer_id %}
Guest business key from the source system, for example `C00001`. One row per guest in
`dim_customers`.
{% enddocs %}

{% docs sale_id %}
Ticket sale business key, for example `S0000001`. The incremental merge key of `fct_ticket_sales`.
{% enddocs %}

{% docs customer_segment %}
Guest persona: local_pass_holder, weekend_warrior, vacation_family, day_tripper,
expert_skier, group_corporate, or beginner.
{% enddocs %}

{% docs email_domain %}
Domain part of the guest email, lowercased. Derived from a masked value
(`*****@<domain>`), so it is identical for every role and carries no personal data.
{% enddocs %}

{% docs loaded_at %}
When `COPY INTO` scanned the source file (`METADATA$START_SCAN_TIME`). Drives source
freshness and the incremental filter of `fct_ticket_sales`.
{% enddocs %}

{% docs purchase_amount %}
QUANTITY x UNIT_PRICE in USD, as delivered by the source.
{% enddocs %}

{% docs loyalty_tier %}
Guest loyalty tier: BRONZE, SILVER, GOLD, or PLATINUM. Added to the RAW contract by DCM in
Step 3 (deployment `r2-loyalty-tier`, nullable, appended at the end) and adopted by dbt in
Step 4. The deployed dbt code kept passing in between because nothing read the new column yet.
{% enddocs %}
