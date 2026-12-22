{{ config(
    tags = ['mart', 'finance', 'pnl', 'p2p']
) }}

WITH max_ref AS (
    -- Anclamos las ventanas 12M y YTD al último mes real disponible en fct_transactions
    SELECT
        MAX(accrual_month) AS max_month,
        EXTRACT(YEAR FROM MAX(accrual_month))::INT AS latest_year
    FROM {{ ref('fct_transactions') }}
),

p2p_tx AS (
    SELECT
        COALESCE(
            NULLIF(TRIM(t.participant_name), ''),
            NULLIF(TRIM(t.merchant), ''),
            'Sin Identificar'
        ) AS contact_name,
        COALESCE(t.sub_block, '04B. Compensaciones Terceros') AS sub_block,
        t.value_date,
        t.accrual_month,
        EXTRACT(YEAR FROM t.accrual_month)::INT AS accrual_year,
        t.personal_amount,
        m.max_month,
        m.latest_year
    FROM {{ ref('fct_transactions') }} t
    CROSS JOIN max_ref m
    WHERE t.is_pnl = TRUE
      AND LEFT(COALESCE(t.sub_block, ''), 2) = '04'
),

aggregated AS (
    SELECT
        contact_name || '|' || sub_block AS p2p_contact_key,
        contact_name,
        sub_block,
        (LEFT(sub_block, 3) = '04A') AS is_partner,
        MIN(value_date) AS first_tx_date,
        MAX(value_date) AS last_tx_date,

        -- Histórico total (total_in y total_out en positivo; net_p2p con signo real)
        COUNT(*) AS tx_count_all,
        ROUND(COALESCE(SUM(personal_amount) FILTER (WHERE personal_amount > 0), 0.00), 2) AS total_in_all,
        ROUND(COALESCE(-1 * SUM(personal_amount) FILTER (WHERE personal_amount < 0), 0.00), 2) AS total_out_all,
        ROUND(SUM(personal_amount), 2) AS net_p2p_all,

        -- Ventana móvil de los últimos 12 meses reales
        COUNT(*) FILTER (
            WHERE accrual_month > (max_month - INTERVAL '12 months')::DATE
        ) AS tx_count_12m,
        ROUND(COALESCE(SUM(personal_amount) FILTER (
            WHERE accrual_month > (max_month - INTERVAL '12 months')::DATE
              AND personal_amount > 0
        ), 0.00), 2) AS total_in_12m,
        ROUND(COALESCE(-1 * SUM(personal_amount) FILTER (
            WHERE accrual_month > (max_month - INTERVAL '12 months')::DATE
              AND personal_amount < 0
        ), 0.00), 2) AS total_out_12m,
        ROUND(COALESCE(SUM(personal_amount) FILTER (
            WHERE accrual_month > (max_month - INTERVAL '12 months')::DATE
        ), 0.00), 2) AS net_p2p_12m,

        -- Año en curso (YTD del último año con datos)
        COUNT(*) FILTER (
            WHERE accrual_year = latest_year
        ) AS tx_count_ytd,
        ROUND(COALESCE(SUM(personal_amount) FILTER (
            WHERE accrual_year = latest_year
              AND personal_amount > 0
        ), 0.00), 2) AS total_in_ytd,
        ROUND(COALESCE(-1 * SUM(personal_amount) FILTER (
            WHERE accrual_year = latest_year
              AND personal_amount < 0
        ), 0.00), 2) AS total_out_ytd,
        ROUND(COALESCE(SUM(personal_amount) FILTER (
            WHERE accrual_year = latest_year
        ), 0.00), 2) AS net_p2p_ytd

    FROM p2p_tx
    GROUP BY 1, 2, 3, 4
)

SELECT
    *,
    CASE
        WHEN ABS(net_p2p_12m) <= 20.00 THEN 'Equilibrado (±20€)'
        WHEN net_p2p_12m > 20.00 THEN 'Saldo a Favor (+)'
        ELSE 'Gasto Neto (-)'
    END AS p2p_status_12m,
    CASE
        WHEN ABS(net_p2p_all) <= 20.00 THEN 'Equilibrado (±20€)'
        WHEN net_p2p_all > 20.00 THEN 'Saldo a Favor (+)'
        ELSE 'Gasto Neto (-)'
    END AS p2p_status_all
FROM aggregated
ORDER BY ABS(net_p2p_12m) DESC, ABS(net_p2p_all) DESC
