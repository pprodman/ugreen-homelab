{{ config(
    tags = ['mart', 'quality']
) }}

WITH tx AS (
    SELECT * FROM {{ ref('fct_transactions') }}
)

SELECT
    source_hash,
    value_date,
    accrual_month,
    account_id,
    account_name,
    bank,
    description,
    amount,
    personal_amount,
    movement_type,
    category_id,
    group_name,
    merchant,
    CASE
        WHEN group_name IS NULL THEN 'MISSING_CATEGORY_DIM'
        WHEN category_id = 'VAR_OTROS' THEN 'UNCLASSIFIED_CATEGORY'
        WHEN merchant = 'No Identificado' THEN 'UNIDENTIFIED_MERCHANT'
        ELSE 'OTHER'
    END AS issue_type,
    loaded_at
FROM tx
WHERE group_name IS NULL
   OR category_id = 'VAR_OTROS'
   OR merchant = 'No Identificado'
ORDER BY value_date DESC
