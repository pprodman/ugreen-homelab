{{ config(
    tags = ['mart', 'finance', 'pnl']
) }}

WITH tx AS (
    SELECT * FROM {{ ref('fct_transactions') }}
),

monthly_pnl AS (
    SELECT
        accrual_month AS year_month,
        EXTRACT(YEAR FROM accrual_month)::INT AS year,
        EXTRACT(MONTH FROM accrual_month)::INT AS month,

        -- ================================================================
        -- 1. P&L PERSONAL (Gastos en positivo; compensaciones netean gasto)
        -- ================================================================
        -- Ingresos reales (excluye compensaciones de gastos)
        ROUND(SUM(CASE
            WHEN is_pnl = TRUE
                 AND movement_type = 'INCOME'
                 AND category_id NOT IN ('PAREJA_COMPENSA', 'ING_BIZUM', 'ING_TRANSFERENCIAS')
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_income,

        -- Gasto neto personal (devoluciones y compensaciones restan gasto)
        ROUND(-1 * SUM(CASE
            WHEN is_pnl = TRUE
                 AND (
                     movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
                     OR category_id IN ('PAREJA_COMPENSA', 'ING_BIZUM', 'ING_TRANSFERENCIAS')
                 )
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_expense,

        -- Gasto fijo neto (PAREJA_COMPENSA netea Gastos Compartidos)
        ROUND(-1 * SUM(CASE
            WHEN is_pnl = TRUE
                 AND (
                     (movement_type IN ('EXPENSE', 'EXPENSE_REFUND') AND group_name IN ('Gastos Fijos', 'Gastos Compartidos'))
                     OR category_id = 'PAREJA_COMPENSA'
                 )
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_fixed_expenses,

        -- Gasto variable neto (Bizum y Transferencias de reembolso netean ocio/variable)
        ROUND(-1 * SUM(CASE
            WHEN is_pnl = TRUE
                 AND (
                     (movement_type IN ('EXPENSE', 'EXPENSE_REFUND') AND group_name IN ('Gastos Variables', 'Gastos Financieros'))
                     OR category_id IN ('ING_BIZUM', 'ING_TRANSFERENCIAS')
                 )
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_variable_expenses,

        -- Ahorro neto conserva su signo real (+ superávit / - déficit)
        ROUND(SUM(CASE
            WHEN is_pnl = TRUE
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_net_savings,

        -- ================================================================
        -- 2. ECONOMÍA DEL HOGAR (100% de la vivienda, en positivo)
        -- ================================================================
        ROUND(-1 * SUM(CASE
            WHEN is_shared = TRUE AND movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
                THEN amount
            ELSE 0.00
        END), 2) AS household_total_cost,

        ROUND(-1 * SUM(CASE
            WHEN category_id = 'FIX_HIPOTECA'
                THEN amount
            ELSE 0.00
        END), 2) AS mortgage_household_amount,

        ROUND(-1 * SUM(CASE
            WHEN category_id = 'FIX_HIPOTECA'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS mortgage_personal_amount

    FROM tx
    GROUP BY accrual_month
),

with_ratios_and_lags AS (
    SELECT
        *,

        -- Tasa de ahorro real (escala decimal: 0.2540 -> 25,40% en Looker Studio)
        CASE
            WHEN personal_income > 0
                THEN ROUND(personal_net_savings / personal_income, 4)
            ELSE 0.0000
        END AS savings_rate_pct,

        -- Medias móviles 12M
        ROUND(
            AVG(personal_expense) OVER (
                ORDER BY year_month ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            ), 2
        ) AS personal_expense_ma_12m,

        ROUND(
            AVG(personal_income) OVER (
                ORDER BY year_month ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            ), 2
        ) AS personal_income_ma_12m,

        -- Acumulados anuales (YTD)
        ROUND(
            SUM(personal_income) OVER (
                PARTITION BY year
                ORDER BY year_month ASC
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ytd_personal_income,

        ROUND(
            SUM(personal_expense) OVER (
                PARTITION BY year
                ORDER BY year_month ASC
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ytd_personal_expense,

        ROUND(
            SUM(personal_net_savings) OVER (
                PARTITION BY year
                ORDER BY year_month ASC
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ytd_personal_net_savings,

        -- Valores del mes anterior (M-1)
        LAG(personal_income, 1) OVER (ORDER BY year_month ASC) AS prev_personal_income,
        LAG(personal_expense, 1) OVER (ORDER BY year_month ASC) AS prev_personal_expense,
        LAG(personal_net_savings, 1) OVER (ORDER BY year_month ASC) AS prev_personal_net_savings,
        LAG(household_total_cost, 1) OVER (ORDER BY year_month ASC) AS prev_household_total_cost,

        -- Valores del mismo mes del año anterior (M-12)
        LAG(personal_income, 12) OVER (ORDER BY year_month ASC) AS yoy_prev_personal_income,
        LAG(personal_expense, 12) OVER (ORDER BY year_month ASC) AS yoy_prev_personal_expense

    FROM monthly_pnl
)

SELECT
    year_month,
    year,
    month,
    personal_income,
    personal_expense,
    personal_fixed_expenses,
    personal_variable_expenses,
    personal_net_savings,
    savings_rate_pct,
    household_total_cost,
    mortgage_household_amount,
    mortgage_personal_amount,
    personal_expense_ma_12m,
    personal_income_ma_12m,
    ytd_personal_income,
    ytd_personal_expense,
    ytd_personal_net_savings,
    prev_personal_income,
    prev_personal_expense,
    prev_personal_net_savings,
    LAG(savings_rate_pct, 1) OVER (ORDER BY year_month ASC) AS prev_savings_rate_pct,
    prev_household_total_cost,

    -- Variaciones porcentuales intermensuales (MoM)
    ROUND(
        (personal_income - prev_personal_income) / NULLIF(prev_personal_income, 0),
        4
    ) AS personal_income_mom_pct,

    ROUND(
        (personal_expense - prev_personal_expense) / NULLIF(prev_personal_expense, 0),
        4
    ) AS personal_expense_mom_pct,

    ROUND(
        (household_total_cost - prev_household_total_cost) / NULLIF(prev_household_total_cost, 0),
        4
    ) AS household_cost_mom_pct,

    -- Variaciones porcentuales interanuales (YoY)
    ROUND(
        (personal_income - yoy_prev_personal_income) / NULLIF(yoy_prev_personal_income, 0),
        4
    ) AS personal_income_yoy_pct,

    ROUND(
        (personal_expense - yoy_prev_personal_expense) / NULLIF(yoy_prev_personal_expense, 0),
        4
    ) AS personal_expense_yoy_pct,

    -- Flags para KPIs de último mes en Looker Studio
    {{ latest_month_flags('year_month') }}

FROM with_ratios_and_lags
ORDER BY year_month DESC
