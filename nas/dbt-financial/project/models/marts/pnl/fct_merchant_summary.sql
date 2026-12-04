{{ config(
    tags = ['mart', 'finance', 'pnl', 'merchants']
) }}

WITH max_ref AS (
    -- Anclamos las ventanas 12M y YTD al último mes real disponible en fct_transactions
    SELECT
        MAX(accrual_month) AS max_month,
        EXTRACT(YEAR FROM MAX(accrual_month))::INT AS latest_year
    FROM {{ ref('fct_transactions') }}
),

expense_tx AS (
    SELECT
        t.accrual_month,
        t.value_date,
        EXTRACT(YEAR FROM t.accrual_month)::INT AS accrual_year,
        t.merchant,
        t.group_name,
        t.category_id,
        t.category_name,
        t.subcategory_name,
        t.personal_amount,
        m.max_month,
        m.latest_year
    FROM {{ ref('fct_transactions') }} t
    CROSS JOIN max_ref m
    WHERE t.is_pnl = TRUE
      AND t.movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
      AND NULLIF(TRIM(t.merchant), '') IS NOT NULL
      AND t.merchant != '-'
),

aggregated AS (
    SELECT
        merchant || '|' || category_id AS merchant_category_key,
        merchant,
        group_name,
        category_id,
        category_name,
        subcategory_name,

        -- Histórico total
        MIN(value_date) AS first_tx_date,
        MAX(value_date) AS last_tx_date,
        COUNT(*) AS tx_count_all,
        ROUND(-1 * SUM(personal_amount), 2) AS total_spend_all,

        -- Ventana móvil de los últimos 12 meses reales
        COUNT(*) FILTER (
            WHERE accrual_month > (max_month - INTERVAL '12 months')::DATE
        ) AS tx_count_12m,

        COUNT(DISTINCT accrual_month) FILTER (
            WHERE accrual_month > (max_month - INTERVAL '12 months')::DATE
        ) AS months_active_12m,

        ROUND(COALESCE(-1 * SUM(personal_amount) FILTER (
            WHERE accrual_month > (max_month - INTERVAL '12 months')::DATE
        ), 0.00), 2) AS total_spend_12m,

        -- Año en curso (YTD del último año con datos)
        COUNT(*) FILTER (
            WHERE accrual_year = latest_year
        ) AS tx_count_ytd,

        ROUND(COALESCE(-1 * SUM(personal_amount) FILTER (
            WHERE accrual_year = latest_year
        ), 0.00), 2) AS total_spend_ytd

    FROM expense_tx
    GROUP BY 1, 2, 3, 4, 5, 6
    HAVING ROUND(-1 * SUM(personal_amount), 2) > 0
),

enriched AS (
    SELECT
        *,
        ROUND(total_spend_12m / 12.0, 2) AS avg_monthly_spend,
        CASE
            WHEN tx_count_12m > 0
                THEN ROUND(total_spend_12m / tx_count_12m, 2)
            ELSE ROUND(total_spend_all / NULLIF(tx_count_all, 0), 2)
        END AS avg_ticket
    FROM aggregated
)

SELECT
    merchant_category_key,
    merchant,
    group_name,
    category_id,
    category_name,
    subcategory_name,
    first_tx_date,
    last_tx_date,
    tx_count_all,
    total_spend_all,
    tx_count_12m,
    months_active_12m,
    total_spend_12m,
    avg_monthly_spend,
    avg_ticket,
    tx_count_ytd,
    total_spend_ytd,

    -- Suscripciones / gastos recurrentes (presente en >= 6 de los últimos 12 meses)
    (months_active_12m >= 6) AS is_recurring,

    -- Gasto hormiga (alta frecuencia >= 12 veces/año y ticket medio <= 15 EUR)
    (tx_count_12m >= 12 AND avg_ticket > 0 AND avg_ticket <= 15.00) AS is_ant_expense,

    CASE
        WHEN months_active_12m >= 6 AND avg_ticket <= 15.00 AND tx_count_12m >= 12 THEN 'Gasto Hormiga Recurrente'
        WHEN months_active_12m >= 6 THEN 'Recurrente / Suscripción'
        WHEN tx_count_12m >= 12 AND avg_ticket <= 15.00 THEN 'Gasto Hormiga'
        WHEN tx_count_12m >= 3 THEN 'Consumo Habitual'
        ELSE 'Compra Puntual'
    END AS spend_segment

FROM enriched
ORDER BY total_spend_12m DESC, total_spend_all DESC
