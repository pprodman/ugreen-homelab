{% macro latest_month_flags(date_col) %}
    COALESCE({{ date_col }} = MAX({{ date_col }}) OVER (), FALSE) AS is_latest_month,
    COALESCE(
        {{ date_col }} = MAX(
            CASE
                WHEN {{ date_col }} < DATE_TRUNC('month', CURRENT_DATE)::DATE
                    THEN {{ date_col }}
            END
        ) OVER (),
        FALSE
    ) AS is_latest_closed_month
{% endmacro %}
