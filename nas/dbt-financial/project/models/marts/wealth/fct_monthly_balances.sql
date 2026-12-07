{{ config(
    tags = ['mart', 'finance', 'balances', 'wealth']
) }}

WITH liquid_tx AS (
    SELECT
        bank_year_month AS year_month,
        value_date,
        source_row_id,
        account_id,
        account_name,
        bank,
        account_type,
        account_ownership,
        amount,
        balance
    FROM {{ ref('fct_transactions') }}
    -- Excluir tarjetas de crédito: sus extractos solo contienen cargos y no liquidaciones
    WHERE account_type IN ('bank_account', 'cash')
),

accounts AS (
    SELECT
        account_id,
        MAX(account_name) AS account_name,
        MAX(bank) AS bank,
        MAX(account_type) AS account_type,
        MAX(account_ownership) AS account_ownership,
        MIN(year_month) AS first_tx_month
    FROM liquid_tx
    GROUP BY account_id
),

max_available_month AS (
    -- Fuente de verdad: último mes con movimientos reales en fct_transactions (no CURRENT_DATE)
    SELECT MAX(year_month) AS max_month
    FROM liquid_tx
),

calendar AS (
    SELECT DISTINCT
        c.start_of_month,
        c.end_of_month AS month_end_date,
        c.year_month AS year_month_str
    FROM {{ ref('dim_calendar') }} c
    CROSS JOIN max_available_month m
    WHERE c.start_of_month <= m.max_month
),

account_months AS (
    SELECT
        c.start_of_month,
        c.month_end_date,
        c.year_month_str,
        a.account_id,
        a.account_name,
        a.bank,
        a.account_type,
        a.account_ownership
    FROM calendar c
    INNER JOIN accounts a
        ON c.start_of_month >= a.first_tx_month
),

monthly_cashflow AS (
    SELECT
        year_month,
        account_id,
        ROUND(SUM(amount), 2) AS net_monthly_flow,
        COUNT(*) AS tx_count
    FROM liquid_tx
    GROUP BY 1, 2
),

last_reported_balance AS (
    SELECT DISTINCT ON (year_month, account_id)
        year_month,
        account_id,
        balance AS reported_month_balance
    FROM liquid_tx
    WHERE balance IS NOT NULL
    ORDER BY year_month, account_id, value_date DESC, source_row_id DESC
),

combined AS (
    SELECT
        am.start_of_month,
        am.month_end_date,
        am.year_month_str AS year_month,
        am.account_id,
        am.account_name,
        am.bank,
        am.account_type,
        am.account_ownership,
        COALESCE(mc.tx_count, 0) AS tx_count,
        COALESCE(mc.net_monthly_flow, 0.00) AS net_monthly_flow,
        lrb.reported_month_balance
    FROM account_months am
    LEFT JOIN monthly_cashflow mc
        ON am.start_of_month = mc.year_month
       AND am.account_id = mc.account_id
    LEFT JOIN last_reported_balance lrb
        ON am.start_of_month = lrb.year_month
       AND am.account_id = lrb.account_id
),

with_running_balance AS (
    SELECT
        *,
        ROUND(
            SUM(net_monthly_flow) OVER (
                PARTITION BY account_id
                ORDER BY month_end_date
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ), 2
        ) AS ending_balance
    FROM combined
)

SELECT
    start_of_month,
    month_end_date,
    year_month,
    account_id,
    account_name,
    bank,
    account_type,
    account_ownership,

    -- Clasificación "Dinero Trabajando vs Parado" (configurable en dbt_project.yml)
    CASE
        WHEN account_id IN (
            {%- for acc in var('remunerated_accounts') -%}
                '{{ acc }}'{{ "," if not loop.last }}
            {%- endfor -%}
        ) THEN 'Remunerado / Inversión'
        WHEN account_type = 'cash' THEN 'Efectivo'
        ELSE 'Cuenta Corriente'
    END AS liquidity_bucket,

    tx_count,
    net_monthly_flow,
    CASE
        WHEN account_ownership = 'common' THEN ROUND(net_monthly_flow * 0.50, 2)
        ELSE net_monthly_flow
    END AS personal_net_monthly_flow,
    ending_balance,
    CASE
        WHEN account_ownership = 'common' THEN ROUND(ending_balance * 0.50, 2)
        ELSE ending_balance
    END AS personal_ending_balance,
    reported_month_balance,
    CASE
        WHEN reported_month_balance IS NOT NULL
            THEN ROUND(ending_balance - reported_month_balance, 2)
    END AS balance_diff,
    {{ latest_month_flags('start_of_month') }}
FROM with_running_balance
ORDER BY account_id, month_end_date
