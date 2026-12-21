WITH normalized_base AS (
    SELECT
        *,
        {{ normalize_text('description') }} AS norm_description
    FROM {{ ref('int_transactions_unioned') }}
),

normalized_participants AS (
    SELECT
        person_name,
        LENGTH(keyword) AS keyword_len,
        '%' || {{ normalize_text('keyword') }} || '%' AS keyword_pattern
    FROM {{ source('stg', 'master_participants') }}
    WHERE NULLIF(TRIM(keyword), '') IS NOT NULL
),

normalized_rules AS (
    SELECT
        category_id,
        NULLIF(TRIM(merchant_name), '') AS rule_merchant,
        priority,
        LENGTH(keyword) AS keyword_len,
        '%' || {{ normalize_text('keyword') }} || '%' AS keyword_pattern
    FROM {{ source('stg', 'rules_mapping') }}
    WHERE NULLIF(TRIM(keyword), '') IS NOT NULL
),

/* ================================================================
   1. PARTICIPANTES
   Detección pre-normalizada (evita recalcular regex por cada par).
   ================================================================ */
with_participant AS (
    SELECT DISTINCT ON (b.source_hash)
        b.*,
        p.person_name AS participant_name
    FROM normalized_base b
    LEFT JOIN normalized_participants p
        ON b.norm_description LIKE p.keyword_pattern
    ORDER BY
        b.source_hash,
        p.keyword_len DESC NULLS LAST
),

/* ================================================================
   2. REGLAS COMERCIALES (rules_mapping)
   ================================================================ */
with_mapping AS (
    SELECT
        p.*,
        r.category_id AS rule_category_id,
        r.rule_merchant,
        r.priority,
        r.keyword_len AS rule_keyword_len
    FROM with_participant p
    LEFT JOIN normalized_rules r
        ON p.norm_description LIKE r.keyword_pattern
),

mapping_ranked AS (
    SELECT
        *,
        ROW_NUMBER() OVER (
            PARTITION BY source_hash
            ORDER BY priority DESC NULLS LAST, rule_keyword_len DESC NULLS LAST
        ) AS mapping_rank
    FROM with_mapping
),

/* ================================================================
   3. REGLAS Y AJUSTES MANUALES (master_adjustments)
   ================================================================ */
with_adjustments AS (
    SELECT
        m.*,
        a.category_id_override,
        a.merchant_override,
        a.adjustment_type,
        a.adjustment_amount,
        a.reason AS adjustment_reason
    FROM mapping_ranked m
    LEFT JOIN {{ source('stg', 'master_adjustments') }} a
        ON m.source_hash = a.source_hash
    WHERE m.mapping_rank = 1
),

/* ================================================================
   4. RESOLUCIÓN FINAL DE CATEGORÍA, COMERCIO Y PARTICIPANTE
   ================================================================ */
resolved AS (
    SELECT
        a.*,

        -- A. RESOLUCIÓN DE CATEGORÍA
        COALESCE(
            -- 1. Override manual
            a.category_id_override,

            -- 2. EXCEPCIÓN: Retirada de efectivo en ventanilla/cajero propio (excluyendo comisiones)
            CASE
                WHEN a.description ~* '\m(CAJA|CAJERO)\M'
                    AND a.description !~* 'COMISI'
                    AND a.amount < 0
                    THEN 'GAS_CAJERO'
            END,

            -- 3. CASUÍSTICA ESPECÍFICA LLEDÓ AMORÓS
            CASE
                WHEN a.participant_name = 'Lledó Amorós' AND a.account_ownership = 'personal'
                    THEN 'P2P_PAREJA'
                WHEN a.participant_name = 'Lledó Amorós' AND a.account_ownership = 'common' AND a.amount > 0
                    THEN 'MOV_FONDEO_COMUN'
                WHEN a.participant_name = 'Lledó Amorós' AND a.account_ownership = 'common' AND a.amount < 0
                    THEN 'MOV_TRASPASO'
            END,

            -- 4. CASUÍSTICA ESPECÍFICA PABLO RODRÍGUEZ (Transferencias y fondeos propios)
            CASE
                WHEN a.participant_name = 'Pablo Rodríguez' AND a.account_ownership = 'common' AND a.amount > 0
                    THEN 'MOV_FONDEO_COMUN'
                WHEN a.participant_name = 'Pablo Rodríguez'
                    THEN 'MOV_TRASPASO'
            END,

            -- 5. Regla comercial de rules_mapping
            a.rule_category_id,

            -- 6. Fallback por naturaleza bancaria intrínseca
            CASE
                WHEN a.transaction_nature = 'PARTNER_CONTRIBUTION' AND a.amount > 0 THEN 'MOV_FONDEO_COMUN'
                WHEN a.transaction_nature = 'PARTNER_CONTRIBUTION' AND a.amount < 0 THEN 'MOV_TRASPASO'
                WHEN a.transaction_nature = 'INTERNAL_TRANSFER'    THEN 'MOV_TRASPASO'
                WHEN a.transaction_nature = 'CARD_SETTLEMENT'      THEN 'MOV_LIQ_TARJETA'
                WHEN a.transaction_nature = 'MORTGAGE_PAYMENT'     THEN 'GAS_HIPOTECA'
                WHEN a.transaction_nature = 'LOAN_DISBURSEMENT'    THEN 'CPX_DISPOSICION'
                WHEN a.transaction_nature = 'SALARY'               THEN 'ING_NOMINA'
                WHEN a.transaction_nature = 'EXPENSE_REFUND'       THEN 'GAS_DEVOLUCION'
                WHEN a.transaction_nature = 'REWARD'               THEN 'ING_RENDIMIENTOS'
                WHEN a.transaction_nature = 'BIZUM' AND a.amount > 0 THEN 'P2P_BIZUM_IN'
                WHEN a.transaction_nature = 'BIZUM' AND a.amount < 0 THEN 'P2P_BIZUM_OUT'
                WHEN a.amount > 0                                  THEN 'P2P_TRANSF_IN'
                WHEN a.participant_name IS NOT NULL                THEN 'P2P_TRANSF_OUT'
                ELSE 'GAS_OTROS'
            END
        ) AS final_category_id,

        -- B. RESOLUCIÓN DE PARTICIPANTE (Evitar vincular a Pablo si es cajero, excluyendo comisiones)
        CASE
            WHEN a.description ~* '\m(CAJA|CAJERO)\M'
                 AND a.description !~* 'COMISI'
                 AND a.amount < 0
                THEN NULL
            ELSE a.participant_name
        END AS final_participant_name,

        -- C. RESOLUCIÓN DE COMERCIO
        COALESCE(
            NULLIF(TRIM(a.merchant_override), ''),
            NULLIF(TRIM(a.rule_merchant), ''),

            -- Si es retirada en ventanilla o cajero (excluyendo comisiones)
            CASE
                WHEN a.description ~* '\m(CAJA|CAJERO)\M'
                     AND a.description !~* 'COMISI'
                     AND a.amount < 0
                    THEN 'Cajero'
            END,

            -- Intereses o recompensas bancarias (ej. Trade Republic)
            CASE
                WHEN a.transaction_nature = 'REWARD' AND NULLIF(TRIM(a.bank), '') IS NOT NULL
                    THEN a.bank
            END,

            -- Movimientos internos de pareja o propios: neutral '-'
            CASE
                WHEN a.participant_name IN ('Lledó Amorós', 'Pablo Rodríguez')
                    THEN '-'
            END,

            NULLIF(TRIM(a.participant_name), ''),

            -- Heurísticas habituales
            CASE
                WHEN a.description ~* 'BIZUM'
                THEN INITCAP(TRIM(
                    REGEXP_REPLACE(
                        REGEXP_REPLACE(
                            REGEXP_REPLACE(REPLACE(a.description, CHR(160), ' '), '^(DEV\s+)?(PAGO\s+)?BIZUM\s+(A|DE|PARA)\s+', '', 'i'),
                            '[;#$_/\\-]+', ' ', 'g'
                        ),
                        '\s+', ' ', 'g'
                    )
                ))
            END,

            CASE
                WHEN a.description ~* '^(TRA\s*NS|TRANSF|TRANSFERENCIA)'
                THEN INITCAP(TRIM(
                    REGEXP_REPLACE(
                        REGEXP_REPLACE(
                            REGEXP_REPLACE(
                                REPLACE(a.description, CHR(160), ' '),
                                '^(TRA\s*NS\s*F?|TRANSF?)\s*(INTERNA|OTR[AS]*\s+ENTID|OTR[AS]*|I|NOMI[A-Z]*|\/)?\s*(\/|\:)?\s*|^(TRANSFERENCIA\s+(DE|A|FAVOR DE))\s*',
                                '',
                                'i'
                            ),
                            '[;#$_/\\-]+', ' ', 'g'
                        ),
                        '\s+', ' ', 'g'
                    )
                ))
            END,

            CASE
                WHEN a.account_type = 'card' AND a.description LIKE '%,%'
                    THEN TRIM(SPLIT_PART(a.description, ',', 1))
                WHEN a.account_type = 'card' AND LENGTH(TRIM(a.description)) > 0
                    THEN INITCAP(TRIM(a.description))
            END,

            CASE
                WHEN a.description ~* '^(RECIBO|RECIB)\s*\/?'
                THEN TRIM(REGEXP_REPLACE(a.description, '^(RECIBO|RECIB)\s*\/?\s*', '', 'i'))
            END,

            'No Identificado'
        ) AS final_merchant

    FROM with_adjustments a
),

/* ================================================================
   5. CRUCE DIMENSIONAL CON CATEGORÍAS
   ================================================================ */
with_category AS (
    SELECT
        r.*,
        c.group_name,
        c.category_name,
        c.subcategory_name,
        c.sub_block,
        COALESCE(c.is_pnl, FALSE) AS category_is_pnl,
        CASE
            WHEN r.final_category_id = 'P2P_PAREJA' AND r.amount > 0 THEN 'INCOME'
            WHEN r.final_category_id = 'P2P_PAREJA' AND r.amount < 0 THEN 'EXPENSE'
            WHEN r.amount > 0 AND c.movement_type = 'EXPENSE' THEN 'EXPENSE_REFUND'
            ELSE COALESCE(c.movement_type, r.movement_type)
        END AS resolved_movement_type
    FROM resolved r
    LEFT JOIN {{ source('stg', 'dim_categories') }} c
        ON r.final_category_id = c.category_id
),

/* ================================================================
   6. CÁLCULOS FINANCIEROS Y AUDITORÍA
   ================================================================ */
final AS (
    SELECT
        -- Identificadores y cuentas
        source_hash,
        account_id,
        account_name,
        bank,
        account_type,
        account_ownership,

        -- Fechas (base económica en value_date)
        value_date,
        booking_date,
        DATE_TRUNC('month', value_date)::DATE AS year_month,
        EXTRACT(YEAR FROM value_date)::INTEGER AS year,
        EXTRACT(MONTH FROM value_date)::INTEGER AS month,

        -- Textos y clasificación
        description,
        amount,
        balance,

        transaction_nature,
        resolved_movement_type AS movement_type,
        final_category_id AS category_id,
        group_name,
        category_name,
        subcategory_name,
        sub_block,

        -- Beneficiario / Contacto
        final_merchant AS merchant,
        final_participant_name AS participant_name,

        -- Reparto económico personal
        CASE
            -- 1. Ajustes manuales explícitos
            WHEN adjustment_type = 'PARTNER_EXPENSE' THEN 0.00
            WHEN adjustment_type = 'MY_EXPENSE'      THEN ROUND(amount, 2)
            WHEN adjustment_type = 'PARTIAL_EXPENSE'
                THEN -ROUND((ABS(amount) - ABS(COALESCE(adjustment_amount, 0))) * 0.50, 2)

            -- 2. Cuentas individuales: 100% tuyo (incluye ingresos, gastos y traspasos internos)
            WHEN account_ownership = 'personal'
                THEN ROUND(amount, 2)

            -- 3. Fondeos a cuenta común: el tuyo entra al 100% en tu patrimonio, el de Lledó al 0%
            WHEN final_category_id = 'MOV_FONDEO_COMUN' AND final_participant_name = 'Pablo Rodríguez'
                THEN ROUND(amount, 2)
            WHEN final_category_id = 'MOV_FONDEO_COMUN'
                THEN 0.00

            -- 4. Cuenta/tarjeta común: 50% en ingresos, gastos, devoluciones y CAPEX
            WHEN account_ownership = 'common'
                 AND (resolved_movement_type IN ('EXPENSE', 'INCOME', 'EXPENSE_REFUND')
                      OR group_name = 'CAPEX'
                      OR final_category_id LIKE 'CPX_%'
                      OR transaction_nature = 'CARD_SETTLEMENT')
                THEN ROUND(amount * 0.50, 2)

            ELSE 0.00
        END AS personal_amount,

        -- Porcentaje de atribución coherente con personal_amount
        CASE
            WHEN adjustment_type = 'PARTNER_EXPENSE' THEN 0.0000
            WHEN adjustment_type = 'MY_EXPENSE'      THEN 1.0000
            WHEN adjustment_type = 'PARTIAL_EXPENSE'
                THEN COALESCE(
                    ROUND(
                        ((ABS(amount) - ABS(COALESCE(adjustment_amount, 0))) * 0.50)
                        / NULLIF(ABS(amount), 0),
                        4
                    ),
                    0.0000
                )
            WHEN final_category_id = 'MOV_FONDEO_COMUN' AND final_participant_name = 'Pablo Rodríguez' THEN 1.0000
            WHEN final_category_id = 'MOV_FONDEO_COMUN' THEN 0.0000
            WHEN account_ownership = 'personal' THEN 1.0000
            WHEN account_ownership = 'common'
                 AND (resolved_movement_type IN ('EXPENSE', 'INCOME', 'EXPENSE_REFUND')
                      OR group_name = 'CAPEX'
                      OR final_category_id LIKE 'CPX_%'
                      OR transaction_nature = 'CARD_SETTLEMENT')
                THEN 0.5000
            ELSE 0.0000
        END AS personal_share_pct,

        -- P&L RIGUROSO (Excluye transferencias, CAPEX y gastos ajenos)
        CASE
            -- 1. Gastos o abonos exclusivos del socio (ej. 100% Lledó en tarjeta común)
            WHEN adjustment_type = 'PARTNER_EXPENSE' THEN FALSE

            -- 2. Categorías intrínsecamente no P&L (CAPEX, Fondeos, Préstamos, Traspasos)
            WHEN category_is_pnl = FALSE THEN FALSE
            WHEN group_name = 'CAPEX' OR final_category_id LIKE 'CPX_%' THEN FALSE

            -- 3. Movimientos operativos que nunca son P&L
            WHEN resolved_movement_type = 'TRANSFER' THEN FALSE
            WHEN transaction_nature IN ('INTERNAL_TRANSFER', 'PARTNER_CONTRIBUTION') THEN FALSE

            -- 4. Liquidaciones de tarjeta (CARD_SETTLEMENT):
            --    Solo son P&L si se les ha forzado una categoría manual de gasto (meses sin extracto)
            WHEN transaction_nature = 'CARD_SETTLEMENT' AND category_id_override IS NULL THEN FALSE

            ELSE TRUE
        END AS is_pnl,

        -- CAPEX / OBRA (vivienda y financiación de obra; excluye gastos exclusivos del socio)
        (
            COALESCE(adjustment_type, '') != 'PARTNER_EXPENSE'
            AND (COALESCE(group_name, '') = 'CAPEX' OR COALESCE(final_category_id, '') LIKE 'CPX_%')
        ) AS is_capex,

        -- CAPEX SALIDAS DE INVERSIÓN (excluye disposiciones del préstamo hipotecario)
        (
            COALESCE(adjustment_type, '') != 'PARTNER_EXPENSE'
            AND (COALESCE(group_name, '') = 'CAPEX' OR COALESCE(final_category_id, '') LIKE 'CPX_%')
            AND COALESCE(final_category_id, '') != 'CPX_DISPOSICION'
        ) AS is_capex_outflow,

        -- INVERSIÓN FINANCIERA / AHORRO A LARGO PLAZO (no P&L y no CAPEX)
        (
            COALESCE(adjustment_type, '') != 'PARTNER_EXPENSE'
            AND category_is_pnl = FALSE
            AND COALESCE(group_name, '') = 'Ahorro e Inversión'
            AND NOT (COALESCE(final_category_id, '') LIKE 'CPX_%')
        ) AS is_financial_investment,

        -- GASTO COMPARTIDO (is_shared)
        CASE
            -- Si no computa en P&L, no puede ser gasto compartido operativo
            WHEN category_is_pnl = FALSE THEN FALSE
            WHEN group_name = 'CAPEX' OR final_category_id LIKE 'CPX_%' THEN FALSE
            WHEN resolved_movement_type = 'TRANSFER' THEN FALSE
            WHEN adjustment_type = 'PARTNER_EXPENSE' THEN FALSE

            -- Ajustes manuales explícitos
            WHEN adjustment_type = 'MY_EXPENSE'      THEN FALSE
            WHEN adjustment_type = 'PARTIAL_EXPENSE' THEN TRUE

            -- Gastos en cuenta o tarjeta común
            WHEN account_ownership = 'common' AND transaction_nature != 'CARD_SETTLEMENT' THEN TRUE
            WHEN account_ownership = 'common' AND transaction_nature = 'CARD_SETTLEMENT'
                 AND category_id_override IS NOT NULL THEN TRUE

            -- Compensaciones mutuas de pareja en cuenta personal
            WHEN final_category_id = 'P2P_PAREJA' THEN TRUE

            ELSE FALSE
        END AS is_shared,

        -- Auditoría
        adjustment_type,
        adjustment_amount,
        adjustment_reason,
        source_row_id,
        loaded_at

    FROM with_category
),

with_scope AS (
    SELECT
        *,
        CASE
            WHEN is_pnl THEN '01. P&L Operativo'
            WHEN is_capex THEN '02. CAPEX / Vivienda'
            WHEN is_financial_investment THEN '03. Inversión Financiera'
            ELSE '04. Internos / Ajenos'
        END AS cashflow_scope
    FROM final
)

SELECT * FROM with_scope
