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

        -- Tasa de ahorro real (escala decimal: 0.2540 -> 25,40% en Metabase)
        CASE
            WHEN SUM(CASE 
                WHEN is_pnl = TRUE 
                     AND movement_type = 'INCOME'
                     AND category_id NOT IN ('PAREJA_COMPENSA', 'ING_BIZUM', 'ING_TRANSFERENCIAS')
                    THEN personal_amount 
                ELSE 0.00 
            END) > 0
            THEN ROUND(
                SUM(CASE WHEN is_pnl = TRUE THEN personal_amount ELSE 0.00 END)
                / SUM(CASE 
                    WHEN is_pnl = TRUE 
                         AND movement_type = 'INCOME'
                         AND category_id NOT IN ('PAREJA_COMPENSA', 'ING_BIZUM', 'ING_TRANSFERENCIAS')
                        THEN personal_amount 
                    ELSE 0.00 
                END),
                4
            )
            ELSE 0.0000
        END AS savings_rate_pct,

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

with_window_metrics AS (
    SELECT
        *,

        -- Medias móviles 12M (listas para Metabase sin CTEs)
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

        -- Valores del mes anterior
        LAG(personal_income, 1) OVER (ORDER BY year_month ASC) AS prev_personal_income,
        LAG(personal_expense, 1) OVER (ORDER BY year_month ASC) AS prev_personal_expense,
        LAG(personal_net_savings, 1) OVER (ORDER BY year_month ASC) AS prev_personal_net_savings,
        LAG(savings_rate_pct, 1) OVER (ORDER BY year_month ASC) AS prev_savings_rate_pct,
        LAG(household_total_cost, 1) OVER (ORDER BY year_month ASC) AS prev_household_total_cost,

        -- Variaciones porcentuales intermensuales (escala decimal para Metabase)
        ROUND(
            ((personal_income - LAG(personal_income, 1) OVER (ORDER BY year_month ASC)) 
            / NULLIF(LAG(personal_income, 1) OVER (ORDER BY year_month ASC), 0)),
            4
        ) AS personal_income_mom_pct,

        ROUND(
            ((personal_expense - LAG(personal_expense, 1) OVER (ORDER BY year_month ASC)) 
            / NULLIF(LAG(personal_expense, 1) OVER (ORDER BY year_month ASC), 0)),
            4
        ) AS personal_expense_mom_pct,

        ROUND(
            ((household_total_cost - LAG(household_total_cost, 1) OVER (ORDER BY year_month ASC)) 
            / NULLIF(LAG(household_total_cost, 1) OVER (ORDER BY year_month ASC), 0)),
            4
        ) AS household_cost_mom_pct

    FROM monthly_pnl
)

SELECT * FROM with_window_metrics
ORDER BY year_month DESC