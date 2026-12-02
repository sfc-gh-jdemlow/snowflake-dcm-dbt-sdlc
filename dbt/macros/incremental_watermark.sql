{# Null-safe incremental watermark with optional lookback window (`--vars '{"reprocess_days": 7}'`). #}
{% macro incremental_watermark(column_name) -%}
    {%- if is_incremental() %}
    where {{ column_name }} > (
        select dateadd(
            'day',
            -{{ var('reprocess_days', 0) | int }},
            coalesce(max({{ column_name }}), '1900-01-01'::timestamp_ltz)
        )
        from {{ this }}
    )
    {%- endif %}
{%- endmacro %}
