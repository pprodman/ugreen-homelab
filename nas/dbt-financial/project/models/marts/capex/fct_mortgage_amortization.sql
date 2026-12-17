{{ config(
    tags = ['mart', 'finance', 'capex', 'mortgage']
) }}

WITH RECURSIVE disbursements AS (
    SELECT
        value_date,
        amount,
        personal_amount
    FROM {{ ref('fct_transactions') }}
    WHERE category_id = 'CPX_DISPOSICION'
),

loan_totals AS (
    SELECT
        COALESCE(ROUND(SUM(amount), 2), 0.00)::NUMERIC(18, 2) AS total_loan_disbursed,
        COALESCE(ROUND(SUM(personal_amount), 2), 0.00)::NUMERIC(18, 2) AS personal_loan_disbursed
    FROM disbursements
),

paid_installments AS (
    SELECT
        ROW_NUMBER() OVER (ORDER BY value_date ASC, source_hash ASC)::INT AS installment_number,
        value_date AS payment_date,
        accrual_month AS year_month,
        ROUND(-1 * amount, 2)::NUMERIC(18, 2) AS installment_amount,
        ROUND(-1 * personal_amount, 2)::NUMERIC(18, 2) AS personal_installment_amount
    FROM {{ ref('fct_transactions') }}
    WHERE category_id = 'GAS_HIPOTECA'
),

paid_summary AS (
    SELECT
        COUNT(*)::INT AS installments_paid,
        MAX(payment_date) AS last_payment_date,
        COALESCE((ARRAY_AGG(installment_amount ORDER BY installment_number DESC))[1], 0.00)::NUMERIC(18, 2) AS last_installment_amount,
        COALESCE((ARRAY_AGG(personal_installment_amount ORDER BY installment_number DESC))[1], 0.00)::NUMERIC(18, 2) AS last_personal_installment_amount,
        COALESCE(ROUND(SUM(installment_amount), 2), 0.00)::NUMERIC(18, 2) AS total_paid_to_date,
        COALESCE(ROUND(SUM(personal_installment_amount), 2), 0.00)::NUMERIC(18, 2) AS personal_paid_to_date
    FROM paid_installments
),

all_installments AS (
    SELECT
        installment_number,
        payment_date,
        year_month,
        installment_amount,
        personal_installment_amount,
        TRUE AS is_paid,
        'Pagada'::TEXT AS payment_status
    FROM paid_installments

    UNION ALL

    SELECT
        gs::INT AS installment_number,
        (ps.last_payment_date + ((gs - ps.installments_paid) * INTERVAL '1 month'))::DATE AS payment_date,
        DATE_TRUNC('month', (ps.last_payment_date + ((gs - ps.installments_paid) * INTERVAL '1 month'))::DATE)::DATE AS year_month,
        ps.last_installment_amount AS installment_amount,
        ps.last_personal_installment_amount AS personal_installment_amount,
        FALSE AS is_paid,
        'Pendiente'::TEXT AS payment_status
    FROM paid_summary ps
    CROSS JOIN generate_series(
        ps.installments_paid + 1,
        {{ var('mortgage_total_installments', 360) }}
    ) AS gs
    WHERE ps.installments_paid > 0
      AND ps.installments_paid < {{ var('mortgage_total_installments', 360) }}
),

with_drawn_capital AS (
    SELECT
        ai.installment_number,
        ai.payment_date,
        ai.year_month,
        ai.installment_amount,
        ai.personal_installment_amount,
        ai.is_paid,
        ai.payment_status,
        COALESCE(
            (
                SELECT ROUND(SUM(d.amount), 2)
                FROM disbursements d
                WHERE d.value_date <= ai.payment_date
            ),
            lt.total_loan_disbursed
        )::NUMERIC(18, 2) AS drawn_principal_to_date
    FROM all_installments ai
    CROSS JOIN loan_totals lt
),

amortization_schedule AS (
    -- Ancla: cuota #1 (carencia de solo intereses durante obra)
    SELECT
        cur.installment_number,
        cur.payment_date,
        cur.year_month,
        cur.installment_amount,
        cur.personal_installment_amount,
        cur.is_paid,
        cur.payment_status,
        CASE
            WHEN cur.installment_number <= {{ var('mortgage_grace_period_installments', 24) }}
                THEN 'Carencia'::TEXT
            ELSE 'Amortización'::TEXT
        END AS payment_phase,
        cur.drawn_principal_to_date,
        cur.drawn_principal_to_date AS opening_principal_balance,
        CASE
            WHEN cur.installment_number <= {{ var('mortgage_grace_period_installments', 24) }}
                THEN cur.installment_amount
            ELSE ROUND(cur.drawn_principal_to_date * ({{ var('mortgage_annual_interest_rate', 0.0135) }}::NUMERIC / 12.0), 2)
        END::NUMERIC(18, 2) AS interest_amount,
        CASE
            WHEN cur.installment_number <= {{ var('mortgage_grace_period_installments', 24) }}
                THEN 0.00::NUMERIC(18, 2)
            ELSE LEAST(
                cur.drawn_principal_to_date,
                GREATEST(
                    0.00::NUMERIC,
                    cur.installment_amount - ROUND(cur.drawn_principal_to_date * ({{ var('mortgage_annual_interest_rate', 0.0135) }}::NUMERIC / 12.0), 2)
                )
            )::NUMERIC(18, 2)
        END AS principal_amount,
        CASE
            WHEN cur.installment_number <= {{ var('mortgage_grace_period_installments', 24) }}
                THEN cur.drawn_principal_to_date
            ELSE GREATEST(
                0.00::NUMERIC,
                ROUND(
                    cur.drawn_principal_to_date - LEAST(
                        cur.drawn_principal_to_date,
                        GREATEST(
                            0.00::NUMERIC,
                            cur.installment_amount - ROUND(cur.drawn_principal_to_date * ({{ var('mortgage_annual_interest_rate', 0.0135) }}::NUMERIC / 12.0), 2)
                        )
                    ),
                    2
                )
            )::NUMERIC(18, 2)
        END AS ending_principal_balance
    FROM with_drawn_capital cur
    WHERE cur.installment_number = 1

    UNION ALL

    -- Cuotas #2..#360: carencia hasta fin de disposiciones, luego sistema francés
    SELECT
        cur.installment_number,
        cur.payment_date,
        cur.year_month,
        cur.installment_amount,
        cur.personal_installment_amount,
        cur.is_paid,
        cur.payment_status,
        CASE
            WHEN cur.installment_number <= {{ var('mortgage_grace_period_installments', 24) }}
                THEN 'Carencia'::TEXT
            ELSE 'Amortización'::TEXT
        END AS payment_phase,
        cur.drawn_principal_to_date,
        CASE
            WHEN cur.installment_number <= {{ var('mortgage_grace_period_installments', 24) }}
                THEN cur.drawn_principal_to_date
            ELSE prev.ending_principal_balance
        END::NUMERIC(18, 2) AS opening_principal_balance,
        CASE
            WHEN cur.installment_number <= {{ var('mortgage_grace_period_installments', 24) }}
                THEN cur.installment_amount
            WHEN prev.ending_principal_balance <= 0
                THEN 0.00::NUMERIC(18, 2)
            ELSE ROUND(prev.ending_principal_balance * ({{ var('mortgage_annual_interest_rate', 0.0135) }}::NUMERIC / 12.0), 2)::NUMERIC(18, 2)
        END AS interest_amount,
        CASE
            WHEN cur.installment_number <= {{ var('mortgage_grace_period_installments', 24) }}
                THEN 0.00::NUMERIC(18, 2)
            WHEN prev.ending_principal_balance <= 0
                THEN 0.00::NUMERIC(18, 2)
            ELSE LEAST(
                prev.ending_principal_balance,
                GREATEST(
                    0.00::NUMERIC,
                    cur.installment_amount - ROUND(prev.ending_principal_balance * ({{ var('mortgage_annual_interest_rate', 0.0135) }}::NUMERIC / 12.0), 2)
                )
            )::NUMERIC(18, 2)
        END AS principal_amount,
        CASE
            WHEN cur.installment_number <= {{ var('mortgage_grace_period_installments', 24) }}
                THEN cur.drawn_principal_to_date
            ELSE GREATEST(
                0.00::NUMERIC,
                ROUND(
                    prev.ending_principal_balance - LEAST(
                        prev.ending_principal_balance,
                        GREATEST(
                            0.00::NUMERIC,
                            cur.installment_amount - ROUND(prev.ending_principal_balance * ({{ var('mortgage_annual_interest_rate', 0.0135) }}::NUMERIC / 12.0), 2)
                        )
                    ),
                    2
                )
            )::NUMERIC(18, 2)
        END AS ending_principal_balance
    FROM amortization_schedule prev
    INNER JOIN with_drawn_capital cur
        ON cur.installment_number = prev.installment_number + 1
),

enriched AS (
    SELECT
        s.installment_number,
        s.payment_date,
        s.year_month,
        EXTRACT(YEAR FROM s.year_month)::INT AS year,
        s.is_paid,
        s.payment_status,
        s.payment_phase,
        (s.installment_number = ps.installments_paid) AS is_latest_paid_installment,

        -- Importes de la cuota (100% préstamo y 50% personal)
        s.installment_amount,
        s.personal_installment_amount,
        s.opening_principal_balance,
        s.principal_amount,
        s.interest_amount,
        s.ending_principal_balance,
        ROUND(s.principal_amount * COALESCE(s.personal_installment_amount / NULLIF(s.installment_amount, 0), 0.5), 2) AS personal_principal_amount,
        ROUND(s.interest_amount * COALESCE(s.personal_installment_amount / NULLIF(s.installment_amount, 0), 0.5), 2) AS personal_interest_amount,
        ROUND(s.ending_principal_balance * COALESCE(s.personal_installment_amount / NULLIF(s.installment_amount, 0), 0.5), 2) AS personal_ending_principal_balance,

        -- Acumulados históricos/proyectados a lo largo de las 360 cuotas
        ROUND(SUM(s.installment_amount) OVER (ORDER BY s.installment_number ASC), 2) AS cum_installment_payments,
        ROUND(SUM(s.principal_amount) OVER (ORDER BY s.installment_number ASC), 2) AS cum_principal_paid,
        ROUND(SUM(s.interest_amount) OVER (ORDER BY s.installment_number ASC), 2) AS cum_interest_paid,

        -- Snapshot ejecutivo (repetido en cada fila; filtrar is_latest_paid_installment = TRUE para Scorecards)
        {{ var('mortgage_total_installments', 360) }}::INT AS total_installments,
        ps.installments_paid,
        GREATEST(0, {{ var('mortgage_total_installments', 360) }} - ps.installments_paid)::INT AS installments_remaining,
        ROUND(
            ps.installments_paid::NUMERIC / NULLIF({{ var('mortgage_total_installments', 360) }}, 0),
            4
        ) AS pct_installments_paid,
        ps.last_installment_amount AS current_monthly_installment,
        ps.last_personal_installment_amount AS current_personal_monthly_installment,
        ps.total_paid_to_date,
        ps.personal_paid_to_date,
        ROUND(
            GREATEST(0, {{ var('mortgage_total_installments', 360) }} - ps.installments_paid)
            * ps.last_installment_amount,
            2
        ) AS remaining_gross_payments,
        ROUND(
            GREATEST(0, {{ var('mortgage_total_installments', 360) }} - ps.installments_paid)
            * ps.last_personal_installment_amount,
            2
        ) AS remaining_personal_payments,
        lt.total_loan_disbursed,
        lt.personal_loan_disbursed,
        COALESCE(
            MAX(CASE WHEN s.installment_number = ps.installments_paid THEN s.ending_principal_balance END) OVER (),
            lt.total_loan_disbursed
        ) AS current_estimated_remaining_principal,
        ROUND(
            COALESCE(
                MAX(CASE WHEN s.installment_number = ps.installments_paid THEN s.ending_principal_balance END) OVER (),
                lt.total_loan_disbursed
            ) * 0.5,
            2
        ) AS current_personal_remaining_principal,
        ROUND(SUM(CASE WHEN s.is_paid THEN s.principal_amount ELSE 0.00 END) OVER (), 2) AS total_principal_paid_to_date,
        ROUND(SUM(CASE WHEN s.is_paid THEN s.interest_amount ELSE 0.00 END) OVER (), 2) AS total_interest_paid_to_date

    FROM amortization_schedule s
    CROSS JOIN paid_summary ps
    CROSS JOIN loan_totals lt
)

SELECT
    *,
    ROUND(
        total_principal_paid_to_date / NULLIF(total_loan_disbursed, 0),
        4
    ) AS pct_principal_amortized
FROM enriched
ORDER BY installment_number ASC
