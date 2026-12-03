WITH base AS (
    SELECT
        t.source_hash,
        t.account_id,
        t.value_date,
        t.booking_date,
        t.description,
        t.amount,
        t.balance,
        t.raw_transaction_type,
        t.source_row_id,
        t.loaded_at,
        da.account_name,
        da.bank,
        da.account_type,
        da.owner AS account_ownership
    FROM {{ ref('stg_trade_republic') }} t
    LEFT JOIN {{ source('stg', 'dim_account') }} da
        ON t.account_id = da.account_id
),

classified_nature AS (
    SELECT
        *,
        CASE
            -- 1. Intereses, dividendos, saveback y recompensas
            WHEN raw_transaction_type ~* '^inter[eé]s|dividendo|recompensa|cashback|saveback'
                 OR description ~* 'interest payment|saveback|cashback'
                THEN 'REWARD'
            -- 2. Transferencias propias de entrada o salida
            WHEN raw_transaction_type ~* '^transfer'
                 AND description ~* 'pablo rodriguez|incoming transfer|outgoing transfer'
                THEN 'INTERNAL_TRANSFER'
            -- 3. Devoluciones comerciales
            WHEN description ~* '\yANUL|refund|reembolso' AND amount > 0
                THEN 'EXPENSE_REFUND'
            -- 4. Resto de operaciones
            ELSE 'REGULAR'
        END AS transaction_nature
    FROM base
)

SELECT
    -- Fechas
    value_date,
    booking_date,

    -- Transacción
    description,
    amount,
    balance,
    amount AS personal_amount,

    -- Clasificación analítica derivada
    transaction_nature,

    CASE
        WHEN transaction_nature = 'INTERNAL_TRANSFER' THEN 'TRANSFER'
        WHEN transaction_nature = 'EXPENSE_REFUND' THEN 'EXPENSE'
        WHEN amount > 0 THEN 'INCOME'
        WHEN amount < 0 THEN 'EXPENSE'
        ELSE 'NEUTRAL'
    END AS movement_type,

    (transaction_nature != 'INTERNAL_TRANSFER') AS is_pnl,

    -- Identificadores y dimensiones de cuenta
    account_id,
    account_name,
    bank,
    account_type,
    account_ownership,
    source_hash,

    -- Auditoría
    source_row_id,
    loaded_at

FROM classified_nature
