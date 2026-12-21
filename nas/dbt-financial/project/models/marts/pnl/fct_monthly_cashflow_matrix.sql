{{ config(
    tags = ['mart', 'finance', 'pnl', 'cashflow']
) }}

WITH base_tx AS (
    SELECT
        accrual_month AS year_month,
        EXTRACT(YEAR FROM accrual_month)::INT AS year,
        EXTRACT(MONTH FROM accrual_month)::INT AS month,
        group_name,
        sub_block,
        category_id,
        category_name,
        subcategory_name,
        is_pnl,
        is_capex,
        is_capex_outflow,
        is_financial_investment,
        cashflow_scope,
        amount,
        personal_amount
    FROM {{ ref('fct_transactions') }}
    -- Incluye todo el P&L + CAPEX + Inversión Financiera (filtrable en Looker Studio por cashflow_scope o is_pnl / is_capex)
    WHERE is_pnl = TRUE
       OR is_capex = TRUE
       OR is_financial_investment = TRUE
),

classified AS (
    SELECT
        year_month,
        year,
        month,
        group_name,
        COALESCE(sub_block, '99. Sin Bloque') AS sub_block,
        category_id,
        is_pnl,
        is_capex,
        is_capex_outflow,
        is_financial_investment,
        cashflow_scope,
        amount,
        personal_amount,

        CASE LEFT(COALESCE(sub_block, ''), 2)
            WHEN '01' THEN 1
            WHEN '02' THEN 2
            WHEN '03' THEN 3
            WHEN '04' THEN 4
            WHEN '05' THEN 5
            WHEN '06' THEN 6
            WHEN '07' THEN 7
            ELSE 9
        END AS section_order,

        CASE LEFT(COALESCE(sub_block, ''), 2)
            WHEN '01' THEN '01. Ingresos'
            WHEN '02' THEN '02. Gastos Fijos'
            WHEN '03' THEN '03. Gastos Variables'
            WHEN '04' THEN '04. Compensaciones P2P'
            WHEN '05' THEN '05. Gastos Financieros'
            WHEN '06' THEN '06. CAPEX / Obra'
            WHEN '07' THEN '07. Inversión Financiera'
            ELSE '99. Otros'
        END AS cashflow_section,

        COALESCE(category_name, 'Sin Categoría') AS cashflow_category,
        COALESCE(subcategory_name, 'Sin Subcategoría') AS cashflow_subcategory

    FROM base_tx
),

aggregated AS (
    SELECT
        TO_CHAR(year_month, 'YYYY-MM')
            || '|' || section_order::TEXT
            || '|' || category_id
            || '|' || is_pnl::TEXT AS cashflow_matrix_key,
        year_month,
        TO_CHAR(year_month, 'YYYY-MM') AS year_month_label,
        year,
        month,
        section_order,
        cashflow_section,
        sub_block,
        cashflow_category,
        cashflow_subcategory,
        group_name,
        category_id,
        is_pnl,
        is_capex,
        is_capex_outflow,
        is_financial_investment,
        cashflow_scope,
        COUNT(*) AS tx_count,
        ROUND(SUM(personal_amount), 2) AS personal_amount,
        ROUND(SUM(amount), 2) AS gross_amount
    FROM classified
    GROUP BY 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17
)

SELECT
    *,
    {{ latest_month_flags('year_month') }}
FROM aggregated
ORDER BY year_month DESC, section_order ASC, sub_block ASC, cashflow_category ASC, cashflow_subcategory ASC
