{% macro normalize_text(column_expr) %}
    LOWER(
        TRANSLATE(
            REGEXP_REPLACE(
                REPLACE({{ column_expr }}, CHR(160), ' '),
                '[^a-zA-Z0-9]+', ' ', 'g'
            ),
            'ÁÉÍÓÚáéíóú', 'AEIOUaeiou'
        )
    )
{% endmacro %}
