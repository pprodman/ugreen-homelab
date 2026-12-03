{{ config(
    tags = ['mart', 'dimension', 'core']
) }}

WITH date_spine AS (
    SELECT
        datum::DATE AS date_day
    FROM generate_series(
        '{{ var("calendar_start_date") }}'::DATE,
        '{{ var("calendar_end_date") }}'::DATE,
        '1 day'::INTERVAL
    ) AS datum
)

SELECT
    date_day AS date_key,
    EXTRACT(YEAR FROM date_day)::INT AS year,
    EXTRACT(MONTH FROM date_day)::INT AS month,
    EXTRACT(DAY FROM date_day)::INT AS day,
    EXTRACT(QUARTER FROM date_day)::INT AS quarter,
    EXTRACT(ISODOW FROM date_day)::INT AS day_of_week,

    -- Primer y último día del mes (ideal para agregaciones y relaciones)
    DATE_TRUNC('month', date_day)::DATE AS start_of_month,
    (DATE_TRUNC('month', date_day) + INTERVAL '1 month - 1 day')::DATE AS end_of_month,

    -- Formatos de visualización
    TO_CHAR(date_day, 'YYYY-MM') AS year_month,
    TO_CHAR(date_day, 'Mon YYYY') AS month_year,
    TO_CHAR(date_day, 'FMMonth') AS month_name,
    TO_CHAR(date_day, 'FMDay') AS day_name,
    'Q' || EXTRACT(QUARTER FROM date_day)::TEXT AS quarter_name,

    -- Flags analíticos
    (EXTRACT(ISODOW FROM date_day) IN (6, 7)) AS is_weekend

FROM date_spine
ORDER BY date_key ASC
