{{ config(
    tags = ['mart', 'finance', 'pnl', 'cashflow']
) }}

WITH base_tx AS (
    SELECT
        accrual_month AS year_month,
        EXTRACT(YEAR FROM accrual_month)::INT AS year,
        EXTRACT(MONTH FROM accrual_month)::INT AS month,
        group_name,
        category_id,
        category_name,
        subcategory_name,
        participant_name,
        is_pnl,
        movement_type,
        amount,
        personal_amount
    FROM {{ ref('fct_transactions') }}
    -- Incluye todo el P&L + CAPEX (filtrable en Looker Studio por is_pnl = TRUE)
    WHERE is_pnl = TRUE
       OR group_name = 'CAPEX'
),

classified AS (
    SELECT
        year_month,
        year,
        month,
        group_name,
        category_id,
        is_pnl,
        amount,
        personal_amount,

        -- Esquema contable estilo Estado de Flujos de Caja (Personas P2P separadas de Comercios)
        CASE
            WHEN group_name = 'CAPEX' THEN 6
            WHEN category_id IN ('PAREJA_COMPENSA', 'ING_BIZUM', 'VAR_BIZUM', 'ING_TRANSFERENCIAS')
                 OR (category_id = 'VAR_OTROS' AND participant_name IS NOT NULL)
                THEN 4
            WHEN movement_type = 'INCOME' THEN 1
            WHEN group_name = 'Gastos Fijos' THEN 2
            WHEN group_name = 'Gastos Financieros' THEN 5
            ELSE 3
        END AS section_order,

        CASE
            WHEN group_name = 'CAPEX' THEN '06. CAPEX / Obra'
            WHEN category_id IN ('PAREJA_COMPENSA', 'ING_BIZUM', 'VAR_BIZUM', 'ING_TRANSFERENCIAS')
                 OR (category_id = 'VAR_OTROS' AND participant_name IS NOT NULL)
                THEN '04. Liquidaciones y Reembolsos P2P'
            WHEN movement_type = 'INCOME' THEN '01. Ingresos Reales'
            WHEN group_name = 'Gastos Fijos' THEN '02. Gastos Fijos'
            WHEN group_name = 'Gastos Financieros' THEN '05. Gastos Financieros'
            ELSE '03. Gastos Variables'
        END AS cashflow_section,

        -- Etiquetas limpias para distinguir Transferencias/Bizum P2P frente a Comercios
        CASE
            WHEN category_id IN ('ING_BIZUM', 'VAR_BIZUM') THEN 'Bizum P2P'
            WHEN category_id = 'ING_TRANSFERENCIAS'
                 OR (category_id = 'VAR_OTROS' AND participant_name IS NOT NULL)
                THEN 'Transferencias P2P'
            WHEN category_id = 'PAREJA_COMPENSA' THEN 'Compensación Pareja'
            ELSE COALESCE(category_name, 'Sin Categoría')
        END AS cashflow_category,

        CASE
            WHEN category_id = 'VAR_OTROS' AND participant_name IS NOT NULL
                THEN 'Transferencias Enviadas a Personas'
            WHEN category_id = 'ING_TRANSFERENCIAS'
                THEN 'Transferencias Recibidas de Personas'
            ELSE COALESCE(subcategory_name, 'Sin Subcategoría')
        END AS cashflow_subcategory

    FROM base_tx
),

aggregated AS (
    SELECT
        TO_CHAR(year_month, 'YYYY-MM')
            || '|' || section_order::TEXT
            || '|' || category_id
            || '|' || cashflow_subcategory
            || '|' || is_pnl::TEXT AS cashflow_matrix_key,
        year_month,
        TO_CHAR(year_month, 'YYYY-MM') AS year_month_label,
        year,
        month,
        section_order,
        cashflow_section,
        cashflow_category,
        cashflow_subcategory,
        group_name,
        category_id,
        is_pnl,
        COUNT(*) AS tx_count,
        ROUND(SUM(personal_amount), 2) AS personal_amount,
        ROUND(SUM(amount), 2) AS gross_amount
    FROM classified
    GROUP BY 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
)

SELECT
    *,
    {{ latest_month_flags('year_month') }}
FROM aggregated
ORDER BY year_month DESC, section_order ASC, cashflow_category ASC, cashflow_subcategory ASC
