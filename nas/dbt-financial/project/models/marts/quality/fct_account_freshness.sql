{{ config(
    tags = ['mart', 'quality']
) }}

WITH active_accounts AS (
    SELECT
        account_id,
        account_name,
        bank,
        account_type,
        owner AS account_ownership
    FROM {{ source('stg', 'dim_account') }}
    WHERE COALESCE(LOWER(is_active::TEXT), 'true') IN ('true', 't', '1')
),

tx_stats AS (
    SELECT
        account_id,
        COUNT(*) AS tx_count,
        MIN(value_date) AS first_tx_date,
        MAX(value_date) AS last_tx_date,
        MAX(loaded_at) AS last_loaded_at,
        SUM(CASE WHEN category_id = 'GAS_OTROS' OR group_name IS NULL THEN 1 ELSE 0 END) AS unclassified_count,
        SUM(CASE WHEN merchant = 'No Identificado' THEN 1 ELSE 0 END) AS unidentified_merchant_count,
        SUM(CASE
            WHEN category_id = 'GAS_OTROS' OR group_name IS NULL OR merchant = 'No Identificado'
                THEN 1
            ELSE 0
        END) AS quality_issue_count,
        SUM(CASE WHEN adjustment_type IS NOT NULL THEN 1 ELSE 0 END) AS manual_adjustment_count,
        ROUND(SUM(CASE WHEN adjustment_type IS NOT NULL THEN ABS(amount) ELSE 0.00 END), 2) AS manual_adjustment_volume
    FROM {{ ref('fct_transactions') }}
    GROUP BY account_id
),

latest_balances AS (
    SELECT
        account_id,
        ending_balance AS latest_ending_balance,
        reported_month_balance AS latest_reported_balance,
        balance_diff AS latest_balance_diff
    FROM {{ ref('fct_monthly_balances') }}
    WHERE is_latest_month = TRUE
)

SELECT
    a.account_id,
    a.account_name,
    a.bank,
    a.account_type,
    a.account_ownership,
    COALESCE(s.tx_count, 0) AS tx_count,
    s.first_tx_date,
    s.last_tx_date,
    s.last_loaded_at,
    CASE
        WHEN s.last_tx_date IS NOT NULL
            THEN (CURRENT_DATE - s.last_tx_date)::INT
    END AS days_since_last_tx,
    CASE
        WHEN s.last_tx_date IS NULL THEN 'NO_DATA'
        WHEN a.account_type = 'cash' AND (CURRENT_DATE - s.last_tx_date)::INT > 60 THEN 'INFO_INACTIVE'
        WHEN (CURRENT_DATE - s.last_tx_date)::INT <= 14 THEN 'OK'
        WHEN (CURRENT_DATE - s.last_tx_date)::INT <= 35 THEN 'WARN'
        ELSE 'STALE'
    END AS freshness_status,
    COALESCE(s.unclassified_count, 0) AS unclassified_count,
    COALESCE(s.unidentified_merchant_count, 0) AS unidentified_merchant_count,
    COALESCE(s.quality_issue_count, 0) AS quality_issue_count,
    COALESCE(
        ROUND(
            1.0 - (COALESCE(s.quality_issue_count, 0)::NUMERIC / NULLIF(COALESCE(s.tx_count, 0), 0)),
            4
        ),
        1.0000
    ) AS classification_coverage_pct,
    COALESCE(s.manual_adjustment_count, 0) AS manual_adjustment_count,
    COALESCE(s.manual_adjustment_volume, 0.00) AS manual_adjustment_volume,
    lb.latest_ending_balance,
    lb.latest_reported_balance,
    lb.latest_balance_diff
FROM active_accounts a
LEFT JOIN tx_stats s
    ON a.account_id = s.account_id
LEFT JOIN latest_balances lb
    ON a.account_id = lb.account_id
ORDER BY days_since_last_tx DESC NULLS FIRST, a.account_id
