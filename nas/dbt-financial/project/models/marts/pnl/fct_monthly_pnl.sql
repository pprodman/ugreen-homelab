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
        -- Ingresos reales (excluye compensaciones P2P que netean gasto)
        ROUND(SUM(CASE
            WHEN is_pnl = TRUE
                 AND movement_type = 'INCOME'
                 AND category_id NOT IN ('P2P_PAREJA', 'P2P_BIZUM_IN', 'P2P_TRANSF_IN')
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_income,

        -- Desglose de ingresos por calidad (01A Laborales / 01B Capital / 01C Extraordinarios)
        ROUND(SUM(CASE
            WHEN is_pnl = TRUE
                 AND movement_type = 'INCOME'
                 AND category_id NOT IN ('P2P_PAREJA', 'P2P_BIZUM_IN', 'P2P_TRANSF_IN')
                 AND LEFT(COALESCE(sub_block, ''), 3) = '01A'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_recurring_income,

        ROUND(SUM(CASE
            WHEN is_pnl = TRUE
                 AND movement_type = 'INCOME'
                 AND category_id NOT IN ('P2P_PAREJA', 'P2P_BIZUM_IN', 'P2P_TRANSF_IN')
                 AND LEFT(COALESCE(sub_block, ''), 3) = '01B'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_capital_income,

        ROUND(SUM(CASE
            WHEN is_pnl = TRUE
                 AND movement_type = 'INCOME'
                 AND category_id NOT IN ('P2P_PAREJA', 'P2P_BIZUM_IN', 'P2P_TRANSF_IN')
                 AND LEFT(COALESCE(sub_block, ''), 3) = '01C'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_extraordinary_income,

        -- Gasto neto personal (devoluciones y compensaciones P2P restan gasto)
        ROUND(-1 * SUM(CASE
            WHEN is_pnl = TRUE
                 AND (
                     movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
                     OR category_id IN ('P2P_PAREJA', 'P2P_BIZUM_IN', 'P2P_TRANSF_IN')
                 )
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_expense,

        -- Gasto fijo neto (P2P_PAREJA tiene carácter semi-fijo de hogar)
        ROUND(-1 * SUM(CASE
            WHEN is_pnl = TRUE
                 AND (
                     group_name = 'Gastos Fijos'
                     OR category_id = 'P2P_PAREJA'
                 )
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_fixed_expenses,

        -- Gasto variable neto (incluye financieros y compensaciones P2P con terceros)
        ROUND(-1 * SUM(CASE
            WHEN is_pnl = TRUE
                 AND (
                     group_name IN ('Gastos Variables', 'Gastos Financieros')
                     OR category_id IN ('P2P_BIZUM_IN', 'P2P_BIZUM_OUT', 'P2P_TRANSF_IN', 'P2P_TRANSF_OUT')
                 )
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_variable_expenses,

        -- Desglose de gasto OPEX por rigidez (sub_block 02A, 02B, 03A, 03B)
        ROUND(-1 * SUM(CASE
            WHEN is_pnl = TRUE AND LEFT(COALESCE(sub_block, ''), 3) = '02A'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_structural_fixed_expenses,

        ROUND(-1 * SUM(CASE
            WHEN is_pnl = TRUE AND LEFT(COALESCE(sub_block, ''), 3) = '02B'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_essential_fixed_expenses,

        ROUND(-1 * SUM(CASE
            WHEN is_pnl = TRUE AND LEFT(COALESCE(sub_block, ''), 3) = '03A'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_recurring_variable_expenses,

        ROUND(-1 * SUM(CASE
            WHEN is_pnl = TRUE AND LEFT(COALESCE(sub_block, ''), 3) = '03B'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_discretionary_expenses,

        -- Carga personal compartida vs. individual (sobre gasto neto personal)
        ROUND(-1 * SUM(CASE
            WHEN is_pnl = TRUE
                 AND is_shared = TRUE
                 AND (
                     movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
                     OR category_id IN ('P2P_PAREJA', 'P2P_BIZUM_IN', 'P2P_TRANSF_IN')
                 )
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_shared_expenses,

        ROUND(-1 * SUM(CASE
            WHEN is_pnl = TRUE
                 AND is_shared = FALSE
                 AND (
                     movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
                     OR category_id IN ('P2P_PAREJA', 'P2P_BIZUM_IN', 'P2P_TRANSF_IN')
                 )
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_individual_expenses,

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
            WHEN category_id = 'GAS_HIPOTECA'
                THEN amount
            ELSE 0.00
        END), 2) AS mortgage_household_amount,

        ROUND(-1 * SUM(CASE
            WHEN category_id = 'GAS_HIPOTECA'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS mortgage_personal_amount

    FROM tx
    GROUP BY accrual_month
),

with_ratios_and_lags AS (
    SELECT
        *,

        -- Gasto de vida excluyendo hipoteca (palanca real de control de lifestyle creep)
        ROUND(personal_expense - mortgage_personal_amount, 2) AS personal_non_mortgage_expense,

        -- Tasa de ahorro real (escala decimal: 0.2540 -> 25,40% en Looker Studio)
        CASE
            WHEN personal_income > 0
                THEN ROUND(personal_net_savings / personal_income, 4)
            ELSE 0.0000
        END AS savings_rate_pct,

        -- Tasa de ahorro estructural (solo ingresos laborales 01A frente a OPEX total)
        CASE
            WHEN personal_recurring_income > 0
                THEN ROUND((personal_recurring_income - personal_expense) / personal_recurring_income, 4)
            ELSE 0.0000
        END AS structural_savings_rate_pct,

        -- Índice de rigidez financiera ((02A + 02B) / 01A)
        CASE
            WHEN personal_recurring_income > 0
                THEN ROUND((personal_structural_fixed_expenses + personal_essential_fixed_expenses) / personal_recurring_income, 4)
            ELSE 0.0000
        END AS financial_rigidity_pct,

        -- Ratio de discrecionalidad (03B / OPEX total)
        CASE
            WHEN personal_expense > 0
                THEN ROUND(personal_discretionary_expenses / personal_expense, 4)
            ELSE 0.0000
        END AS discretionary_spend_pct,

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

        ROUND(
            AVG(personal_recurring_income) OVER (
                ORDER BY year_month ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            ), 2
        ) AS personal_recurring_income_ma_12m,

        ROUND(
            AVG(personal_expense - mortgage_personal_amount) OVER (
                ORDER BY year_month ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            ), 2
        ) AS personal_non_mortgage_expense_ma_12m,

        ROUND(
            AVG(personal_structural_fixed_expenses + personal_essential_fixed_expenses) OVER (
                ORDER BY year_month ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            ), 2
        ) AS personal_essential_expenses_ma_12m,

        -- Acumulados anuales (YTD)
        COUNT(*) OVER (
            PARTITION BY year
            ORDER BY year_month ASC
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        )::INT AS ytd_months_with_data,

        ROUND(
            SUM(personal_income) OVER (
                PARTITION BY year
                ORDER BY year_month ASC
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ytd_personal_income,

        ROUND(
            SUM(personal_recurring_income) OVER (
                PARTITION BY year
                ORDER BY year_month ASC
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ytd_personal_recurring_income,

        ROUND(
            SUM(personal_capital_income) OVER (
                PARTITION BY year
                ORDER BY year_month ASC
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ytd_personal_capital_income,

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
),

with_pytd AS (
    SELECT
        cur.*,
        prev.personal_income AS yoy_exact_prev_personal_income,
        prev.personal_expense AS yoy_exact_prev_personal_expense,
        prev.personal_net_savings AS yoy_prev_personal_net_savings,
        prev.savings_rate_pct AS yoy_prev_savings_rate_pct,
        prev.ytd_months_with_data AS pytd_months_with_data,
        prev.ytd_personal_income AS pytd_personal_income,
        prev.ytd_personal_recurring_income AS pytd_personal_recurring_income,
        prev.ytd_personal_expense AS pytd_personal_expense,
        prev.ytd_personal_net_savings AS pytd_personal_net_savings,
        prev_yr.annual_income AS prev_full_year_income,
        prev_yr.annual_expense AS prev_full_year_expense,
        prev_yr.annual_net_savings AS prev_full_year_savings
    FROM with_ratios_and_lags cur
    LEFT JOIN with_ratios_and_lags prev
        ON prev.year = cur.year - 1
       AND prev.month = cur.month
    LEFT JOIN (
        SELECT
            year,
            ROUND(SUM(personal_income), 2) AS annual_income,
            ROUND(SUM(personal_expense), 2) AS annual_expense,
            ROUND(SUM(personal_net_savings), 2) AS annual_net_savings
        FROM monthly_pnl
        GROUP BY year
    ) prev_yr
        ON prev_yr.year = cur.year - 1
)

SELECT
    year_month,
    year,
    month,
    personal_income,
    personal_recurring_income,
    personal_capital_income,
    personal_extraordinary_income,
    personal_expense,
    personal_fixed_expenses,
    personal_variable_expenses,
    personal_structural_fixed_expenses,
    personal_essential_fixed_expenses,
    personal_recurring_variable_expenses,
    personal_discretionary_expenses,
    personal_shared_expenses,
    personal_individual_expenses,
    personal_non_mortgage_expense,
    personal_net_savings,
    savings_rate_pct,
    structural_savings_rate_pct,
    financial_rigidity_pct,
    discretionary_spend_pct,
    household_total_cost,
    mortgage_household_amount,
    mortgage_personal_amount,
    personal_expense_ma_12m,
    personal_income_ma_12m,
    personal_recurring_income_ma_12m,
    personal_non_mortgage_expense_ma_12m,
    personal_essential_expenses_ma_12m,
    ytd_months_with_data,
    ytd_personal_income,
    ytd_personal_recurring_income,
    ytd_personal_capital_income,
    ytd_personal_expense,
    ytd_personal_net_savings,
    pytd_personal_income,
    pytd_personal_recurring_income,
    pytd_personal_expense,
    pytd_personal_net_savings,

    -- Variaciones YTD vs. PYTD (mismos meses del año anterior)
    ROUND(
        (ytd_personal_income - pytd_personal_income) / NULLIF(pytd_personal_income, 0),
        4
    ) AS ytd_income_yoy_pct,

    ROUND(
        (ytd_personal_expense - pytd_personal_expense) / NULLIF(pytd_personal_expense, 0),
        4
    ) AS ytd_expense_yoy_pct,

    ROUND(
        (ytd_personal_net_savings - pytd_personal_net_savings) / NULLIF(ABS(pytd_personal_net_savings), 0),
        4
    ) AS ytd_savings_yoy_pct,

    -- Run-Rate actual y comparativos (mismo mes año anterior + cierre real año anterior)
    ROUND((ytd_personal_income / NULLIF(ytd_months_with_data, 0)) * 12.0, 2) AS run_rate_annual_income,
    ROUND((ytd_personal_expense / NULLIF(ytd_months_with_data, 0)) * 12.0, 2) AS run_rate_annual_expense,
    ROUND((ytd_personal_net_savings / NULLIF(ytd_months_with_data, 0)) * 12.0, 2) AS run_rate_annual_savings,
    ROUND((pytd_personal_income / NULLIF(pytd_months_with_data, 0)) * 12.0, 2) AS pytd_run_rate_annual_income,
    ROUND((pytd_personal_expense / NULLIF(pytd_months_with_data, 0)) * 12.0, 2) AS pytd_run_rate_annual_expense,
    ROUND((pytd_personal_net_savings / NULLIF(pytd_months_with_data, 0)) * 12.0, 2) AS pytd_run_rate_annual_savings,
    prev_full_year_income,
    prev_full_year_expense,
    prev_full_year_savings,

    -- Valores brutos de comparación M-1 y M-12 (para "Comparar vs. métrica" en Scorecards de Looker Studio)
    prev_personal_income,
    prev_personal_expense,
    prev_personal_net_savings,
    LAG(savings_rate_pct, 1) OVER (ORDER BY year_month ASC) AS prev_savings_rate_pct,
    prev_household_total_cost,
    yoy_exact_prev_personal_income AS yoy_prev_personal_income,
    yoy_exact_prev_personal_expense AS yoy_prev_personal_expense,
    yoy_prev_personal_net_savings,
    yoy_prev_savings_rate_pct,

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

FROM with_pytd
ORDER BY year_month DESC
