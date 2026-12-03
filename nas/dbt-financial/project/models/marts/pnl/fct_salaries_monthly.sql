{{ config(
    tags = ['mart', 'finance', 'salaries']
) }}

WITH max_available_month AS (
    -- Fuente de verdad: último mes con datos reales en fct_transactions (no CURRENT_DATE)
    SELECT MAX(accrual_month) AS max_month
    FROM {{ ref('fct_transactions') }}
),

monthly_spine AS (
    SELECT DISTINCT c.start_of_month, c.year, c.month, c.year_month
    FROM {{ ref('dim_calendar') }} c
    CROSS JOIN max_available_month m
    WHERE c.start_of_month >= '{{ var("salaries_start_date") }}'::DATE
      AND c.start_of_month <= m.max_month
),

devengo_laboral AS (
    SELECT
        accrual_month AS accrual_date,
        personal_amount,
        merchant,
        category_id
    FROM {{ ref('fct_transactions') }}
    WHERE category_id IN ('ING_NOMINA', 'ING_PRESTACIONES')
),

aggregated_salaries AS (
    SELECT
        accrual_date,
        COALESCE(
            MAX(CASE WHEN category_id = 'ING_NOMINA' THEN merchant END),
            'INSS'
        ) AS empresa,
        ROUND(SUM(CASE WHEN category_id = 'ING_NOMINA' THEN personal_amount ELSE 0.00 END), 2) AS importe_nomina,
        ROUND(SUM(CASE WHEN category_id = 'ING_PRESTACIONES' THEN personal_amount ELSE 0.00 END), 2) AS importe_prestacion,
        ROUND(SUM(personal_amount), 2) AS importe_total
    FROM devengo_laboral
    GROUP BY accrual_date
),

base_salaries AS (
    SELECT
        s.start_of_month AS fecha,
        s.year_month AS periodo,
        s.year,
        s.month,
        COALESCE(a.empresa, '-') AS empresa,
        COALESCE(a.importe_nomina, 0.00) AS importe_nomina,
        COALESCE(a.importe_prestacion, 0.00) AS importe_prestacion,
        COALESCE(a.importe_total, 0.00) AS importe_total
    FROM monthly_spine s
    LEFT JOIN aggregated_salaries a
        ON s.start_of_month = a.accrual_date
),

with_windows AS (
    SELECT
        *,
        ROUND(
            AVG(importe_total) OVER (
                ORDER BY fecha ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            ), 2
        ) AS media_movil_12m,
        ROUND(
            SUM(importe_total) OVER (
                PARTITION BY year
                ORDER BY fecha ASC
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ytd_importe_total,
        LAG(importe_total, 12) OVER (ORDER BY fecha ASC) AS prev_year_importe_total
    FROM base_salaries
)

SELECT
    fecha,
    periodo,
    year,
    month,
    empresa,
    importe_nomina,
    importe_prestacion,
    importe_total,
    media_movil_12m,
    ytd_importe_total,
    ROUND(
        (importe_total - prev_year_importe_total) / NULLIF(prev_year_importe_total, 0),
        4
    ) AS yoy_pct,
    {{ latest_month_flags('fecha') }}
FROM with_windows
ORDER BY fecha DESC
