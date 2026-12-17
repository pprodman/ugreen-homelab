{{ config(
    tags = ['mart', 'finance', 'pnl', 'categories']
) }}

WITH expense_tx AS (
    SELECT
        accrual_month AS year_month,
        EXTRACT(YEAR FROM accrual_month)::INT AS year,
        EXTRACT(MONTH FROM accrual_month)::INT AS month,
        group_name,
        sub_block,
        category_id,
        category_name,
        subcategory_name,
        is_shared,
        amount,
        personal_amount
    FROM {{ ref('fct_transactions') }}
    WHERE is_pnl = TRUE
      AND (
          movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
          OR category_id IN ('P2P_PAREJA', 'P2P_BIZUM_IN', 'P2P_TRANSF_IN')
      )
),

monthly_cat AS (
    SELECT
        year_month,
        year,
        month,
        CASE month
            WHEN 1 THEN '01-Ene'
            WHEN 2 THEN '02-Feb'
            WHEN 3 THEN '03-Mar'
            WHEN 4 THEN '04-Abr'
            WHEN 5 THEN '05-May'
            WHEN 6 THEN '06-Jun'
            WHEN 7 THEN '07-Jul'
            WHEN 8 THEN '08-Ago'
            WHEN 9 THEN '09-Sep'
            WHEN 10 THEN '10-Oct'
            WHEN 11 THEN '11-Nov'
            WHEN 12 THEN '12-Dic'
        END AS month_label,
        group_name,
        sub_block,
        category_id,
        category_name,
        subcategory_name,
        is_shared,
        COUNT(*) AS tx_count,
        ROUND(-1 * SUM(personal_amount), 2) AS personal_spend,
        ROUND(-1 * SUM(amount), 2) AS gross_amount,
        ROUND(-1 * AVG(personal_amount), 2) AS avg_ticket
    FROM expense_tx
    GROUP BY 1, 2, 3, 4, 5, 6, 7, 8, 9, 10
),

pnl AS (
    SELECT
        year_month,
        personal_income,
        personal_expense
    FROM {{ ref('fct_monthly_pnl') }}
),

with_windows AS (
    SELECT
        TO_CHAR(mc.year_month, 'YYYY-MM') || '|' || mc.category_id || '|' || mc.is_shared::TEXT AS category_month_key,
        mc.year_month,
        mc.year,
        mc.month,
        mc.month_label,
        mc.group_name,
        mc.sub_block,
        mc.category_id,
        mc.category_name,
        mc.subcategory_name,
        mc.is_shared,
        mc.tx_count,
        mc.personal_spend,
        mc.gross_amount,
        mc.avg_ticket,

        -- Peso sobre ingresos y sobre gasto total del mes
        ROUND(
            mc.personal_spend / NULLIF(p.personal_income, 0),
            4
        ) AS pct_of_monthly_income,

        ROUND(
            mc.personal_spend / NULLIF(p.personal_expense, 0),
            4
        ) AS pct_of_monthly_spend,

        -- Medias móviles 3M y 12M por categoría
        ROUND(
            AVG(mc.personal_spend) OVER (
                PARTITION BY mc.category_id, mc.is_shared
                ORDER BY mc.year_month ASC
                ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
            ), 2
        ) AS personal_spend_ma_3m,

        ROUND(
            AVG(mc.personal_spend) OVER (
                PARTITION BY mc.category_id, mc.is_shared
                ORDER BY mc.year_month ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            ), 2
        ) AS personal_spend_ma_12m

    FROM monthly_cat mc
    LEFT JOIN pnl p
        ON mc.year_month = p.year_month
)

SELECT
    *,
    ROUND(
        (personal_spend - personal_spend_ma_3m) / NULLIF(personal_spend_ma_3m, 0),
        4
    ) AS deviation_vs_ma_3m_pct,
    ROUND(
        (personal_spend - personal_spend_ma_12m) / NULLIF(personal_spend_ma_12m, 0),
        4
    ) AS deviation_vs_ma_12m_pct,
    COALESCE(
        year_month >= (
            MAX(
                CASE
                    WHEN year_month < DATE_TRUNC('month', CURRENT_DATE)::DATE
                        THEN year_month
                END
            ) OVER () - INTERVAL '11 months'
        )::DATE
        AND year_month <= MAX(
            CASE
                WHEN year_month < DATE_TRUNC('month', CURRENT_DATE)::DATE
                    THEN year_month
            END
        ) OVER (),
        FALSE
    ) AS is_last_12_closed_months,
    {{ latest_month_flags('year_month') }}
FROM with_windows
ORDER BY year_month DESC, personal_spend DESC
