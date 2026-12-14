-- Test singular de reconciliación contable de la Matriz de Cashflow:
-- Verifica que para cada mes la suma de personal_amount (is_pnl = TRUE)
-- en fct_monthly_cashflow_matrix coincide al céntimo con personal_net_savings en fct_monthly_pnl.
-- El test pasa cuando devuelve 0 filas.

WITH matrix_pnl AS (
    SELECT
        year_month,
        ROUND(SUM(personal_amount), 2) AS matrix_net_savings
    FROM {{ ref('fct_monthly_cashflow_matrix') }}
    WHERE is_pnl = TRUE
    GROUP BY year_month
),

mart_pnl AS (
    SELECT
        year_month,
        personal_net_savings
    FROM {{ ref('fct_monthly_pnl') }}
)

SELECT
    COALESCE(c.year_month, p.year_month) AS year_month,
    COALESCE(c.matrix_net_savings, 0.00) AS matrix_net_savings,
    COALESCE(p.personal_net_savings, 0.00) AS mart_net_savings,
    ABS(COALESCE(c.matrix_net_savings, 0.00) - COALESCE(p.personal_net_savings, 0.00)) AS diff
FROM matrix_pnl c
FULL OUTER JOIN mart_pnl p
    ON c.year_month = p.year_month
WHERE ABS(COALESCE(c.matrix_net_savings, 0.00) - COALESCE(p.personal_net_savings, 0.00)) > 0.02
