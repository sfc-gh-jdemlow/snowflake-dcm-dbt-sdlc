-- Staging view over the DCM-owned RAW.CUSTOMERS contract.
-- Personal data stops here: names, email, and phone are not selected. Only the email
-- domain survives, and it is computed from the value the masking policy already hands this
-- role ('*****@<domain>'), so the result is the same for every reader, masked or not.
with source as (

    select * from {{ source('raw', 'customers') }}

)

select
    customer_id,
    customer_segment,
    home_state,
    signup_date,
    lower(split_part(email, '@', -1)) as email_domain,
    loyalty_tier,
    preferred_channel,
    _source_file,
    _loaded_at
from source
