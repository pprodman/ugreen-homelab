{{ config(
    tags = ['mart', 'finance', 'capex']
) }}

WITH capex_tx AS (
    SELECT * FROM {{ ref('fct_transactions') }}
    WHERE group_name = 'CAPEX'
       OR category_id IN ('CPX_DISPOSICION', 'CPX_CONSTRUCTORA', 'CPX_TECNICOS', 'CPX_TRAMITES')
),

monthly_capex AS (
    SELECT
        accrual_month AS year_month,

        -- Salidas / Inversión en Obra (en positivo para BI; devoluciones restan)
        ROUND(-1 * SUM(CASE WHEN category_id = 'CPX_CONSTRUCTORA' THEN amount ELSE 0.00 END), 2) AS cost_constructora,
        ROUND(-1 * SUM(CASE WHEN category_id = 'CPX_TECNICOS' THEN amount ELSE 0.00 END), 2) AS cost_tecnicos_arquitecto,
        ROUND(-1 * SUM(CASE WHEN category_id = 'CPX_TRAMITES' THEN amount ELSE 0.00 END), 2) AS cost_tramites_notaria,

        -- Inversión total mensual en vivienda (100% y Personal)
        ROUND(-1 * SUM(CASE
            WHEN category_id IN ('CPX_CONSTRUCTORA', 'CPX_TECNICOS', 'CPX_TRAMITES')
                THEN amount
            ELSE 0.00
        END), 2) AS total_project_investment,

        ROUND(-1 * SUM(CASE
            WHEN category_id IN ('CPX_CONSTRUCTORA', 'CPX_TECNICOS', 'CPX_TRAMITES')
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_project_investment,

        -- Entradas de Financiación (Disposiciones del préstamo de obra, en positivo)
        ROUND(SUM(CASE WHEN category_id = 'CPX_DISPOSICION' THEN amount ELSE 0.00 END), 2) AS loan_disbursements,
        ROUND(SUM(CASE WHEN category_id = 'CPX_DISPOSICION' THEN personal_amount ELSE 0.00 END), 2) AS personal_loan_disbursements,

        -- Flujo neto mensual de tesorería en obra (+ sobra disposición / - adelanto fondos propios)
        ROUND(SUM(CASE
            WHEN category_id IN ('CPX_DISPOSICION', 'CPX_CONSTRUCTORA', 'CPX_TECNICOS', 'CPX_TRAMITES')
                THEN amount
            ELSE 0.00
        END), 2) AS net_capex_cash_flow

    FROM capex_tx
    GROUP BY accrual_month
),

with_cum AS (
    SELECT
        *,
        ROUND(SUM(total_project_investment) OVER (ORDER BY year_month ASC), 2) AS cum_project_investment,
        ROUND(SUM(personal_project_investment) OVER (ORDER BY year_month ASC), 2) AS cum_personal_investment,
        ROUND(SUM(loan_disbursements) OVER (ORDER BY year_month ASC), 2) AS cum_loan_disbursements,
        ROUND(SUM(personal_loan_disbursements) OVER (ORDER BY year_month ASC), 2) AS cum_personal_loan_disbursements,
        ROUND(
            SUM(total_project_investment - loan_disbursements) OVER (ORDER BY year_month ASC),
            2
        ) AS cum_own_funds,
        ROUND(
            SUM(personal_project_investment - personal_loan_disbursements) OVER (ORDER BY year_month ASC),
            2
        ) AS cum_personal_own_funds
    FROM monthly_capex
)

SELECT
    *,
    ROUND(cum_loan_disbursements / NULLIF(cum_project_investment, 0), 4) AS pct_loan_financed,
    {{ latest_month_flags('year_month') }}
FROM with_cum
ORDER BY year_month DESC
