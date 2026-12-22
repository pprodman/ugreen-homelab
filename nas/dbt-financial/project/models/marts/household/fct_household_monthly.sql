{{ config(
    tags = ['mart', 'finance', 'household']
) }}

WITH tx AS (
    SELECT * FROM {{ ref('fct_transactions') }}
),

monthly_household AS (
    SELECT
        accrual_month AS year_month,
        EXTRACT(YEAR FROM accrual_month)::INT AS year,
        EXTRACT(MONTH FROM accrual_month)::INT AS month,

        -- Gasto total compartido (100% hogar, en positivo)
        ROUND(-1 * SUM(CASE
            WHEN is_shared = TRUE AND movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
                THEN amount
            ELSE 0.00
        END), 2) AS household_total_expense,

        ROUND(-1 * SUM(CASE
            WHEN is_shared = TRUE
                 AND movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
                 AND (group_name = 'Gastos Fijos' OR category_id = 'P2P_PAREJA')
                THEN amount
            ELSE 0.00
        END), 2) AS household_fixed_expense,

        ROUND(-1 * SUM(CASE
            WHEN is_shared = TRUE
                 AND movement_type IN ('EXPENSE', 'EXPENSE_REFUND')
                 AND group_name IN ('Gastos Variables', 'Gastos Financieros')
                THEN amount
            ELSE 0.00
        END), 2) AS household_variable_expense,

        -- Hipoteca (100% y parte personal)
        ROUND(-1 * SUM(CASE
            WHEN category_id = 'GAS_HIPOTECA'
                THEN amount
            ELSE 0.00
        END), 2) AS mortgage_household_amount,

        ROUND(-1 * SUM(CASE
            WHEN category_id = 'GAS_HIPOTECA'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS mortgage_personal_amount,

        -- Parte personal del gasto compartido (incluye compensaciones de pareja)
        ROUND(-1 * SUM(CASE
            WHEN is_shared = TRUE
                 AND (movement_type IN ('EXPENSE', 'EXPENSE_REFUND') OR category_id = 'P2P_PAREJA')
                THEN personal_amount
            ELSE 0.00
        END), 2) AS personal_shared_expense,

        -- Aportaciones (fondeos) a la cuenta común por titular
        ROUND(SUM(CASE
            WHEN category_id = 'MOV_FONDEO_COMUN' AND participant_name = 'Pablo Rodríguez'
                THEN amount
            ELSE 0.00
        END), 2) AS pablo_funding_common,

        ROUND(SUM(CASE
            WHEN category_id = 'MOV_FONDEO_COMUN' AND participant_name = 'Lledó Amorós'
                THEN amount
            ELSE 0.00
        END), 2) AS lledo_funding_common,

        -- Compensaciones directas entre pareja en cuenta personal (+ recibe Pablo / - paga Pablo)
        ROUND(SUM(CASE
            WHEN category_id = 'P2P_PAREJA'
                THEN personal_amount
            ELSE 0.00
        END), 2) AS partner_compensation_net

    FROM tx
    GROUP BY accrual_month
    HAVING SUM(CASE WHEN is_shared = TRUE OR category_id IN ('MOV_FONDEO_COMUN', 'P2P_PAREJA') THEN 1 ELSE 0 END) > 0
),

with_windows AS (
    SELECT
        year_month,
        year,
        month,
        household_total_expense,
        household_fixed_expense,
        household_variable_expense,
        mortgage_household_amount,
        mortgage_personal_amount,
        personal_shared_expense,
        pablo_funding_common,
        lledo_funding_common,
        ROUND(pablo_funding_common + lledo_funding_common, 2) AS total_common_funding,
        ROUND(pablo_funding_common - lledo_funding_common, 2) AS net_funding_diff_monthly,
        partner_compensation_net,

        -- Suficiencia mensual de la cuenta común (aportaciones conjuntas vs. gasto total del hogar)
        ROUND((pablo_funding_common + lledo_funding_common) - household_total_expense, 2) AS common_monthly_surplus_deficit,
        CASE
            WHEN household_total_expense > 0
                THEN ROUND((pablo_funding_common + lledo_funding_common) / household_total_expense, 4)
            ELSE 0.0000
        END AS common_funding_coverage_pct,

        -- Acumulados YTD (hogar y fondeos)
        ROUND(
            SUM(household_total_expense) OVER (
                PARTITION BY year
                ORDER BY year_month ASC
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ytd_household_total_expense,

        ROUND(
            SUM(pablo_funding_common + lledo_funding_common) OVER (
                PARTITION BY year
                ORDER BY year_month ASC
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ytd_total_common_funding,

        -- Suficiencia móvil 12M y cuota mensual recomendada por titular (MA 12M / 2)
        ROUND(
            SUM(pablo_funding_common + lledo_funding_common) OVER (
                ORDER BY year_month ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            ), 2
        ) AS common_funding_12m,

        ROUND(
            SUM(household_total_expense) OVER (
                ORDER BY year_month ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            ), 2
        ) AS household_expense_12m,

        ROUND(
            SUM(pablo_funding_common + lledo_funding_common) OVER (
                ORDER BY year_month ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            )
            / NULLIF(
                SUM(household_total_expense) OVER (
                    ORDER BY year_month ASC
                    ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
                ),
                0
            ),
            4
        ) AS common_funding_coverage_12m_pct,

        -- Acumulados históricos de fondeo a la cuenta común
        ROUND(SUM(pablo_funding_common) OVER (ORDER BY year_month ASC), 2) AS cum_pablo_funding,
        ROUND(SUM(lledo_funding_common) OVER (ORDER BY year_month ASC), 2) AS cum_lledo_funding,
        ROUND(SUM(pablo_funding_common - lledo_funding_common) OVER (ORDER BY year_month ASC), 2) AS cum_funding_diff,

        -- Media móvil 12M del coste total del hogar y cuota recomendada por titular
        ROUND(
            AVG(household_total_expense) OVER (
                ORDER BY year_month ASC
                ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
            ), 2
        ) AS household_expense_ma_12m,

        ROUND(
            (
                AVG(household_total_expense) OVER (
                    ORDER BY year_month ASC
                    ROWS BETWEEN 11 PRECEDING AND CURRENT ROW
                )
            ) / 2.0,
            2
        ) AS recommended_monthly_quota_per_partner,

        -- Comparativas mes anterior (M-1)
        LAG(household_total_expense, 1) OVER (ORDER BY year_month ASC) AS prev_household_total_expense,
        LAG(personal_shared_expense, 1) OVER (ORDER BY year_month ASC) AS prev_personal_shared_expense

    FROM monthly_household
),

with_comparisons AS (
    SELECT
        cur.*,
        prev_m.household_total_expense AS yoy_prev_household_total_expense,
        prev_m.personal_shared_expense AS yoy_prev_personal_shared_expense,
        prev_m.ytd_household_total_expense AS pytd_household_total_expense,
        prev_m.ytd_total_common_funding AS pytd_total_common_funding,
        prev_m.household_expense_ma_12m AS yoy_prev_household_expense_ma_12m,
        prev_m.recommended_monthly_quota_per_partner AS yoy_prev_recommended_quota
    FROM with_windows cur
    LEFT JOIN with_windows prev_m
        ON prev_m.year = cur.year - 1
       AND prev_m.month = cur.month
)

SELECT
    *,
    -- Flags para KPIs de último mes en Looker Studio
    {{ latest_month_flags('year_month') }}
FROM with_comparisons
ORDER BY year_month DESC
