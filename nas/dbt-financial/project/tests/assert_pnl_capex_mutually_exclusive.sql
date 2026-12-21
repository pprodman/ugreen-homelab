-- Test singular de integridad contable:
-- Verifica que ninguna transacción en fct_transactions tenga solapamiento entre
-- P&L Operativo (is_pnl), CAPEX (is_capex) e Inversión Financiera (is_financial_investment).
-- El test pasa cuando devuelve 0 filas.

SELECT
    source_hash,
    value_date,
    category_id,
    group_name,
    is_pnl,
    is_capex,
    is_financial_investment,
    cashflow_scope
FROM {{ ref('fct_transactions') }}
WHERE (is_pnl AND is_capex)
   OR (is_pnl AND is_financial_investment)
   OR (is_capex AND is_financial_investment)
   OR (is_capex_outflow AND NOT is_capex)
