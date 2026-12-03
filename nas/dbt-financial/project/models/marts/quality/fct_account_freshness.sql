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
        SUM(CASE WHEN category_id = 'VAR_OTROS' OR group_name IS NULL THEN 1 ELSE 0 END) AS unclassified_count,
        SUM(CASE WHEN merchant = 'No Identificado' THEN 1 ELSE 0 END) AS unidentified_merchant_count
    FROM {{ ref('fct_transactions') }}
    GROUP BY account_id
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
    COALESCE(s.unclassified_count, 0) AS unclassified_count,
    COALESCE(s.unidentified_merchant_count, 0) AS unidentified_merchant_count
FROM active_accounts a
LEFT JOIN tx_stats s
    ON a.account_id = s.account_id
ORDER BY days_since_last_tx DESC NULLS FIRST, a.account_id
