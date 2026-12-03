-- Test singular de reconciliación contable:
-- Verifica que el ahorro neto mensual de fct_monthly_pnl coincide al céntimo
-- con la suma de personal_amount (is_pnl = TRUE) en fct_transactions.
-- El test pasa cuando devuelve 0 filas.

WITH tx_pnl AS (
    SELECT
        accrual_month AS year_month,
        ROUND(SUM(personal_amount), 2) AS tx_net_savings
    FROM {{ ref('fct_transactions') }}
    WHERE is_pnl = TRUE
    GROUP BY accrual_month
),

mart_pnl AS (
    SELECT
        year_month,
        personal_net_savings
    FROM {{ ref('fct_monthly_pnl') }}
)

SELECT
    COALESCE(t.year_month, m.year_month) AS year_month,
    COALESCE(t.tx_net_savings, 0.00) AS tx_net_savings,
    COALESCE(m.personal_net_savings, 0.00) AS mart_net_savings,
    ABS(COALESCE(t.tx_net_savings, 0.00) - COALESCE(m.personal_net_savings, 0.00)) AS diff
FROM tx_pnl t
FULL OUTER JOIN mart_pnl m
    ON t.year_month = m.year_month
WHERE ABS(COALESCE(t.tx_net_savings, 0.00) - COALESCE(m.personal_net_savings, 0.00)) > 0.02
