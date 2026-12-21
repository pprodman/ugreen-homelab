{{ config(
    tags = ['mart', 'finance', 'core', 'executive']
) }}

WITH pnl AS (
    SELECT * FROM {{ ref('fct_monthly_pnl') }}
),

capex_monthly AS (
    SELECT
        year_month,
        personal_project_investment,
        personal_loan_disbursements,
        personal_own_funds_monthly,
        personal_net_capex_cash_flow
    FROM {{ ref('fct_capex_summary') }}
),

balances_monthly AS (
    SELECT
        start_of_month AS year_month,
        ROUND(SUM(CASE WHEN account_ownership = 'personal' THEN ending_balance ELSE 0.00 END), 2) AS personal_accounts_balance,
        ROUND(SUM(CASE WHEN account_ownership = 'common' THEN ending_balance ELSE 0.00 END), 2) AS common_accounts_balance,
        ROUND(SUM(ending_balance), 2) AS total_family_liquidity,
        ROUND(SUM(personal_ending_balance), 2) AS personal_liquid_net_worth,
        ROUND(SUM(CASE WHEN liquidity_bucket = 'Remunerado / Inversión' THEN personal_ending_balance ELSE 0.00 END), 2) AS remunerated_liquidity,
        ROUND(SUM(CASE WHEN liquidity_bucket != 'Remunerado / Inversión' THEN personal_ending_balance ELSE 0.00 END), 2) AS idle_liquidity
    FROM {{ ref('fct_monthly_balances') }}
    GROUP BY start_of_month
),

joined AS (
    SELECT
        p.year_month,
        p.year,
        p.month,

        -- P&L Personal
        p.personal_income,
        p.personal_expense,
        p.personal_fixed_expenses,
        p.personal_variable_expenses,
        p.personal_net_savings,
        p.savings_rate_pct,

        -- CAPEX y Puente hacia Liquidez (Flujo de Caja Libre)
        COALESCE(c.personal_project_investment, 0.00) AS personal_capex_investment,
        COALESCE(c.personal_loan_disbursements, 0.00) AS personal_capex_loan_disbursements,
        COALESCE(c.personal_own_funds_monthly, 0.00) AS personal_capex_own_funds,
        ROUND(p.personal_net_savings - COALESCE(c.personal_own_funds_monthly, 0.00), 2) AS personal_free_cash_flow,

        -- Regla 50 / 30 / 20 real (% sobre ingresos del mes)
        CASE
            WHEN p.personal_income > 0
                THEN ROUND(p.personal_fixed_expenses / p.personal_income, 4)
            ELSE 0.0000
        END AS fixed_expense_pct_of_income,

        CASE
            WHEN p.personal_income > 0
                THEN ROUND(p.personal_variable_expenses / p.personal_income, 4)
            ELSE 0.0000
        END AS variable_expense_pct_of_income,

        -- Esfuerzo hipotecario personal (% sobre ingresos)
        p.mortgage_personal_amount,
        CASE
            WHEN p.personal_income > 0
                THEN ROUND(p.mortgage_personal_amount / p.personal_income, 4)
            ELSE 0.0000
        END AS mortgage_effort_pct,

        -- Hogar
        p.household_total_cost,

        -- Tendencias y acumulados YTD
        p.personal_expense_ma_12m,
        p.personal_income_ma_12m,
        ROUND(
            AVG(p.personal_fixed_expenses) OVER (
                ORDER BY p.year_month ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            ), 2
        ) AS personal_fixed_expense_ma_12m,

        p.ytd_personal_income,
        p.ytd_personal_expense,
        p.ytd_personal_net_savings,
        CASE
            WHEN p.ytd_personal_income > 0
                THEN ROUND(p.ytd_personal_net_savings / p.ytd_personal_income, 4)
            ELSE 0.0000
        END AS ytd_savings_rate_pct,

        -- Variaciones MoM y YoY
        p.personal_income_mom_pct,
        p.personal_expense_mom_pct,
        p.personal_income_yoy_pct,
        p.personal_expense_yoy_pct,

        -- Patrimonio Líquido (sin Data Blends en Looker Studio)
        COALESCE(b.personal_accounts_balance, 0.00) AS personal_accounts_balance,
        COALESCE(b.common_accounts_balance, 0.00) AS common_accounts_balance,
        COALESCE(b.total_family_liquidity, 0.00) AS total_family_liquidity,
        COALESCE(b.personal_liquid_net_worth, 0.00) AS personal_liquid_net_worth,
        COALESCE(b.remunerated_liquidity, 0.00) AS remunerated_liquidity,
        COALESCE(b.idle_liquidity, 0.00) AS idle_liquidity,
        CASE
            WHEN COALESCE(b.personal_liquid_net_worth, 0) > 0
                THEN ROUND(COALESCE(b.remunerated_liquidity, 0.00) / b.personal_liquid_net_worth, 4)
            ELSE 0.0000
        END AS remunerated_liquidity_pct

    FROM pnl p
    LEFT JOIN capex_monthly c
        ON p.year_month = c.year_month
    LEFT JOIN balances_monthly b
        ON p.year_month = b.year_month
)

SELECT
    *,

    -- Acumulados YTD y totales de CAPEX / Free Cash Flow (puente P&L vs Liquidez)
    ROUND(
        SUM(personal_capex_own_funds) OVER (
            PARTITION BY year
            ORDER BY year_month ASC
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ), 2
    ) AS ytd_personal_capex_own_funds,

    ROUND(
        SUM(personal_free_cash_flow) OVER (
            PARTITION BY year
            ORDER BY year_month ASC
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ), 2
    ) AS ytd_personal_free_cash_flow,

    ROUND(
        SUM(personal_net_savings) OVER (
            ORDER BY year_month ASC
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ), 2
    ) AS cum_personal_net_savings,

    ROUND(
        SUM(personal_free_cash_flow) OVER (
            ORDER BY year_month ASC
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ), 2
    ) AS cum_personal_free_cash_flow,

    -- Fondo de emergencia / Runway (meses cubiertos con tu patrimonio líquido personal)
    ROUND(
        personal_liquid_net_worth / NULLIF(personal_expense_ma_12m, 0),
        1
    ) AS emergency_runway_months,

    ROUND(
        personal_liquid_net_worth / NULLIF(personal_fixed_expense_ma_12m, 0),
        1
    ) AS fixed_expense_runway_months,

    -- Flags para Scorecards de último mes en Looker Studio
    {{ latest_month_flags('year_month') }}

FROM joined
ORDER BY year_month DESC
