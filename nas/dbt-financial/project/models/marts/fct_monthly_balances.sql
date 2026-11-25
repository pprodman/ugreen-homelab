{{ config(
    tags = ['mart', 'finance', 'balances']
) }}

WITH calendar AS (
    SELECT DISTINCT
        start_of_month,
        end_of_month AS month_end_date,
        year_month AS year_month_str
    FROM {{ ref('dim_calendar') }}
    WHERE date_key <= CURRENT_DATE
),

accounts AS (
    SELECT DISTINCT
        account_id,
        account_name,
        account_type
    FROM {{ source('stg', 'dim_account') }}
),

account_months AS (
    SELECT
        c.start_of_month,
        c.month_end_date,
        c.year_month_str,
        a.account_id,
        a.account_name,
        a.account_type
    FROM calendar c
    CROSS JOIN accounts a
),

monthly_cashflow AS (
    SELECT
        year_month,
        account_id,
        SUM(amount) AS net_monthly_flow
    FROM {{ ref('int_transactions') }}
    GROUP BY 1, 2
),

combined AS (
    SELECT
        am.start_of_month,
        am.month_end_date,
        am.year_month_str AS year_month,
        am.account_id,
        am.account_name,
        am.account_type,
        COALESCE(mc.net_monthly_flow, 0) AS net_monthly_flow
    FROM account_months am
    LEFT JOIN monthly_cashflow mc
        ON am.start_of_month = mc.year_month
       AND am.account_id = mc.account_id
)

SELECT
    start_of_month,
    month_end_date,
    year_month,
    account_id,
    account_name,
    account_type,
    net_monthly_flow,
    SUM(net_monthly_flow) OVER (
        PARTITION BY account_id 
        ORDER BY month_end_date 
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS ending_balance
FROM combined
ORDER BY account_id, month_end_date