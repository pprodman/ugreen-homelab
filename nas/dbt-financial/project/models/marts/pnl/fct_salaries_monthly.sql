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
        COUNT(*) OVER (
            PARTITION BY year
            ORDER BY fecha ASC
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        )::INT AS ytd_months_with_data,
        ROUND(
            AVG(importe_total) OVER (
                ORDER BY fecha ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            ), 2
        ) AS media_movil_12m,
        ROUND(
            SUM(importe_nomina) OVER (
                PARTITION BY year
                ORDER BY fecha ASC
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ytd_importe_nomina,
        ROUND(
            SUM(importe_prestacion) OVER (
                PARTITION BY year
                ORDER BY fecha ASC
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ytd_importe_prestacion,
        ROUND(
            SUM(importe_total) OVER (
                PARTITION BY year
                ORDER BY fecha ASC
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ytd_importe_total,
        LAG(importe_total, 1) OVER (ORDER BY fecha ASC) AS prev_importe_total
    FROM base_salaries
),

with_comparisons AS (
    SELECT
        cur.*,
        LAG(cur.media_movil_12m, 1) OVER (ORDER BY cur.fecha ASC) AS prev_media_movil_12m,
        prev_m.importe_total AS prev_year_importe_total,
        prev_m.media_movil_12m AS yoy_prev_media_movil_12m,
        prev_m.ytd_importe_total AS pytd_importe_total,
        prev_yr.annual_salary_total AS prev_full_year_salary
    FROM with_windows cur
    LEFT JOIN with_windows prev_m
        ON prev_m.year = cur.year - 1
       AND prev_m.month = cur.month
    LEFT JOIN (
        SELECT
            year,
            ROUND(SUM(importe_total), 2) AS annual_salary_total
        FROM base_salaries
        GROUP BY year
    ) prev_yr
        ON prev_yr.year = cur.year - 1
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
    prev_importe_total,
    prev_year_importe_total,
    media_movil_12m,
    prev_media_movil_12m,
    yoy_prev_media_movil_12m,
    ytd_months_with_data,
    ytd_importe_nomina,
    ytd_importe_prestacion,
    ytd_importe_total,
    pytd_importe_total,
    ROUND((ytd_importe_total / NULLIF(ytd_months_with_data, 0)) * 12.0, 2) AS run_rate_annual_salary,
    prev_full_year_salary,
    ROUND(
        (importe_total - prev_importe_total) / NULLIF(prev_importe_total, 0),
        4
    ) AS mom_pct,
    ROUND(
        (importe_total - prev_year_importe_total) / NULLIF(prev_year_importe_total, 0),
        4
    ) AS yoy_pct,
    ROUND(
        (ytd_importe_total - pytd_importe_total) / NULLIF(pytd_importe_total, 0),
        4
    ) AS ytd_yoy_pct,
    {{ latest_month_flags('fecha') }}
FROM with_comparisons
ORDER BY fecha DESC
