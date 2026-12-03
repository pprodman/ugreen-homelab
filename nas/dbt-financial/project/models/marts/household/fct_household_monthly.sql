{{ config(
    tags = ['mart', 'finance', 'household']
) }}

WITH tx AS (
    SELECT * FROM {{ ref('fct_transactions') }}
),

monthly_household AS (
    SELECT
        accrual_month AS year_month,
        EXTRACT(YEAR FROM accrual_month)::INT AS year,
        EXTRACT(MONTH FROM accrual_month)::INT AS month,

        -- Gasto total compartido (100% hogar, en positivo)
        ROUND(-1 * SUM(CASE
            WHEN is_shared = TRUE AND movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
                THEN amount
            ELSE 0.00
        END), 2) AS household_total_expense,

        ROUND(-1 * SUM(CASE
            WHEN is_shared = TRUE
                 AND movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
                 AND group_name IN ('Gastos Fijos', 'Gastos Compartidos')
                THEN amount
            ELSE 0.00
        END), 2) AS household_fixed_expense,

        ROUND(-1 * SUM(CASE
            WHEN is_shared = TRUE
                 AND movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
                 AND group_name IN ('Gastos Variables', 'Gastos Financieros')
                THEN amount
            ELSE 0.00
        END), 2) AS household_variable_expense,

        -- Hipoteca (100% y parte personal)
        ROUND(-1 * SUM(CASE
            WHEN category_id = 'FIX_HIPOTECA'
                THEN amount
            ELSE 0.00
        END), 2) AS mortgage_household_amount,

        ROUND(-1 * SUM(CASE
            WHEN category_id = 'FIX_HIPOTECA'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS mortgage_personal_amount,

        -- Parte personal del gasto compartido (incluye compensaciones de pareja)
        ROUND(-1 * SUM(CASE
            WHEN is_shared = TRUE
                 AND (movement_type IN ('EXPENSE', 'EXPENSE_REFUND') OR category_id = 'PAREJA_COMPENSA')
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_shared_expense,

        -- Aportaciones (fondeos) a la cuenta común por titular
        ROUND(SUM(CASE
            WHEN category_id = 'MOV_FONDEO_COMUN' AND participant_name = 'Pablo Rodríguez'
                THEN amount
            ELSE 0.00
        END), 2) AS pablo_funding_common,

        ROUND(SUM(CASE
            WHEN category_id = 'MOV_FONDEO_COMUN' AND participant_name = 'Lledó Amorós'
                THEN amount
            ELSE 0.00
        END), 2) AS lledo_funding_common,

        -- Compensaciones directas entre pareja en cuenta personal (+ recibe Pablo / - paga Pablo)
        ROUND(SUM(CASE
            WHEN category_id = 'PAREJA_COMPENSA'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS partner_compensation_net

    FROM tx
    GROUP BY accrual_month
    HAVING SUM(CASE WHEN is_shared = TRUE OR category_id IN ('MOV_FONDEO_COMUN', 'PAREJA_COMPENSA') THEN 1 ELSE 0 END) > 0
)

SELECT
    year_month,
    year,
    month,
    household_total_expense,
    household_fixed_expense,
    household_variable_expense,
    mortgage_household_amount,
    mortgage_personal_amount,
    personal_shared_expense,
    pablo_funding_common,
    lledo_funding_common,
    ROUND(pablo_funding_common - lledo_funding_common, 2) AS net_funding_diff_monthly,
    partner_compensation_net,

    -- Acumulados históricos de fondeo a la cuenta común
    ROUND(SUM(pablo_funding_common) OVER (ORDER BY year_month ASC), 2) AS cum_pablo_funding,
    ROUND(SUM(lledo_funding_common) OVER (ORDER BY year_month ASC), 2) AS cum_lledo_funding,
    ROUND(SUM(pablo_funding_common - lledo_funding_common) OVER (ORDER BY year_month ASC), 2) AS cum_funding_diff,

    -- Media móvil 12M del coste total del hogar
    ROUND(
        AVG(household_total_expense) OVER (
            ORDER BY year_month ASC
            ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
        ), 2
    ) AS household_expense_ma_12m,

    -- Flags para KPIs de último mes en Looker Studio
    {{ latest_month_flags('year_month') }}

FROM monthly_household
ORDER BY year_month DESC
