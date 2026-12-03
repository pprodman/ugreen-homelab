SELECT
    -- Identificación de la cuenta
    'TRADE_REPUBLIC'::VARCHAR(50)           AS account_id,

    -- Fechas
    fecha::DATE                             AS value_date,
    fecha::DATE                             AS booking_date,

    -- Movimiento
    TRIM(descripcion)::TEXT                 AS description,
    importe::NUMERIC(18,2)                  AS amount,
    saldo::NUMERIC(18,2)                    AS balance,

    -- Clasificación original
    TRIM(tipo)::VARCHAR(50)                 AS raw_transaction_type,

    -- Trazabilidad
    source_row_id::BIGINT                   AS source_row_id,
    source_hash::VARCHAR(64)                AS source_hash,
    loaded_at::TIMESTAMPTZ                  AS loaded_at,
    updated_at::TIMESTAMPTZ                 AS updated_at

FROM {{ source('raw', 'trade_republic') }}
