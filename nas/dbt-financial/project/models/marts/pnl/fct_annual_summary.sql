{{ config(
    tags = ['mart', 'finance', 'pnl', 'annual']
) }}

WITH pnl_annual AS (
    SELECT
        year,
        COUNT(*) AS months_with_data,
        ROUND(SUM(personal_income), 2) AS annual_income,
        ROUND(SUM(personal_expense), 2) AS annual_expense,
        ROUND(SUM(personal_fixed_expenses), 2) AS annual_fixed_expense,
        ROUND(SUM(personal_variable_expenses), 2) AS annual_variable_expense,
        ROUND(SUM(personal_net_savings), 2) AS annual_net_savings,
        ROUND(AVG(personal_income), 2) AS avg_monthly_income,
        ROUND(AVG(personal_expense), 2) AS avg_monthly_expense,
        ROUND(AVG(personal_net_savings), 2) AS avg_monthly_savings
    FROM {{ ref('fct_monthly_pnl') }}
    GROUP BY year
),

salaries_annual AS (
    SELECT
        year,
        COUNT(*) FILTER (WHERE importe_total > 0) AS salary_months,
        ROUND(SUM(importe_nomina), 2) AS annual_nomina,
        ROUND(SUM(importe_prestacion), 2) AS annual_prestacion,
        ROUND(SUM(importe_total), 2) AS annual_salary_total
    FROM {{ ref('fct_salaries_monthly') }}
    GROUP BY year
),

capex_annual AS (
    SELECT
        EXTRACT(YEAR FROM year_month)::INT AS year,
        ROUND(SUM(total_project_investment), 2) AS annual_capex_investment,
        ROUND(SUM(personal_project_investment), 2) AS annual_personal_capex_investment,
        ROUND(SUM(personal_own_funds_monthly), 2) AS annual_personal_capex_own_funds
    FROM {{ ref('fct_capex_summary') }}
    GROUP BY 1
),

year_end_liquidity AS (
    SELECT DISTINCT ON (year)
        year,
        personal_liquid_net_worth AS year_end_personal_liquidity,
        total_family_liquidity AS year_end_family_liquidity
    FROM {{ ref('fct_executive_kpi_monthly') }}
    ORDER BY year, year_month DESC
),

combined AS (
    SELECT
        p.year,
        p.months_with_data,
        p.annual_income,
        p.annual_expense,
        p.annual_fixed_expense,
        p.annual_variable_expense,
        p.annual_net_savings,

        -- Tasa de ahorro anual real (evita promediar porcentajes mensuales en Looker Studio)
        CASE
            WHEN p.annual_income > 0
                THEN ROUND(p.annual_net_savings / p.annual_income, 4)
            ELSE 0.0000
        END AS annual_savings_rate_pct,

        p.avg_monthly_income,
        p.avg_monthly_expense,
        p.avg_monthly_savings,
        COALESCE(s.salary_months, 0) AS salary_months,
        COALESCE(s.annual_nomina, 0.00) AS annual_nomina,
        COALESCE(s.annual_prestacion, 0.00) AS annual_prestacion,
        COALESCE(s.annual_salary_total, 0.00) AS annual_salary_total,
        ROUND(COALESCE(s.annual_salary_total, 0.00) / NULLIF(s.salary_months, 0), 2) AS avg_monthly_salary,
        COALESCE(c.annual_capex_investment, 0.00) AS annual_capex_investment,
        COALESCE(c.annual_personal_capex_investment, 0.00) AS annual_personal_capex_investment,
        COALESCE(c.annual_personal_capex_own_funds, 0.00) AS annual_personal_capex_own_funds,
        ROUND(p.annual_net_savings - COALESCE(c.annual_personal_capex_own_funds, 0.00), 2) AS annual_personal_free_cash_flow,
        COALESCE(l.year_end_personal_liquidity, 0.00) AS year_end_personal_liquidity,
        COALESCE(l.year_end_family_liquidity, 0.00) AS year_end_family_liquidity,

        LAG(p.annual_income, 1) OVER (ORDER BY p.year ASC) AS prev_annual_income,
        LAG(p.annual_expense, 1) OVER (ORDER BY p.year ASC) AS prev_annual_expense,
        LAG(p.annual_net_savings, 1) OVER (ORDER BY p.year ASC) AS prev_annual_savings,
        LAG(COALESCE(s.annual_salary_total, 0.00), 1) OVER (ORDER BY p.year ASC) AS prev_annual_salary

    FROM pnl_annual p
    LEFT JOIN salaries_annual s ON p.year = s.year
    LEFT JOIN capex_annual c ON p.year = c.year
    LEFT JOIN year_end_liquidity l ON p.year = l.year
)

SELECT
    year,
    months_with_data,
    annual_income,
    annual_expense,
    annual_fixed_expense,
    annual_variable_expense,
    annual_net_savings,
    annual_savings_rate_pct,
    avg_monthly_income,
    avg_monthly_expense,
    avg_monthly_savings,
    salary_months,
    annual_nomina,
    annual_prestacion,
    annual_salary_total,
    avg_monthly_salary,
    annual_capex_investment,
    annual_personal_capex_investment,
    annual_personal_capex_own_funds,
    annual_personal_free_cash_flow,
    year_end_personal_liquidity,
    year_end_family_liquidity,

    -- Variaciones interanuales (YoY)
    ROUND((annual_income - prev_annual_income) / NULLIF(prev_annual_income, 0), 4) AS income_yoy_pct,
    ROUND((annual_expense - prev_annual_expense) / NULLIF(prev_annual_expense, 0), 4) AS expense_yoy_pct,
    ROUND((annual_net_savings - prev_annual_savings) / NULLIF(ABS(prev_annual_savings), 0), 4) AS savings_yoy_pct,
    ROUND((annual_salary_total - prev_annual_salary) / NULLIF(prev_annual_salary, 0), 4) AS salary_yoy_pct,

    COALESCE(year = MAX(year) OVER (), FALSE) AS is_latest_year

FROM combined
ORDER BY year DESC
