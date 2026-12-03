import base64
import binascii
import json
import os
import tempfile
import time
from datetime import date, datetime, time as dt_time, timezone
from decimal import Decimal
from typing import Any
from uuid import UUID

import psycopg2
from psycopg2 import sql
from google.api_core.exceptions import NotFound
from google.cloud import bigquery
from google.oauth2 import service_account


# Mapeo explícito de tipos PostgreSQL -> BigQuery para evitar pérdidas de precisión
PG_TO_BQ_TYPE: dict[str, str] = {
    "smallint": "INT64",
    "integer": "INT64",
    "bigint": "INT64",
    "numeric": "NUMERIC",
    "decimal": "NUMERIC",
    "real": "FLOAT64",
    "double precision": "FLOAT64",
    "boolean": "BOOL",
    "date": "DATE",
    "timestamp with time zone": "TIMESTAMP",
    "timestamp without time zone": "DATETIME",
    "time without time zone": "TIME",
    "time with time zone": "TIME",
    "json": "JSON",
    "jsonb": "JSON",
    "character varying": "STRING",
    "character": "STRING",
    "text": "STRING",
    "uuid": "STRING",
}

# Optimizaciones de BigQuery por tabla (particionado y clustering para Looker Studio)
TABLE_OPTIMIZATIONS: dict[str, dict[str, Any]] = {
    "fct_transactions": {
        "partition_field": "accrual_month",
        "partition_type": bigquery.TimePartitioningType.MONTH,
        "clustering_fields": ["group_name", "category_id", "account_id"],
    },
}

FETCH_BATCH_SIZE = 1000


def _get_pg_connection():
    return psycopg2.connect(
        host=os.environ["DBT_HOST"],
        port=int(os.environ.get("DBT_PORT", "5432")),
        dbname=os.environ["DBT_DATABASE"],
        user=os.environ["DBT_USER"],
        password=os.environ["DBT_PASSWORD"],
    )


def _load_bq_credentials_and_project() -> tuple[service_account.Credentials | None, str]:
    """
    Carga credenciales desde BQ_CREDENTIALS_B64 (recomendado en Dockhand)
    o hace fallback a un archivo en GOOGLE_APPLICATION_CREDENTIALS.
    """
    project_id = os.environ.get("BQ_PROJECT_ID", "").strip()
    creds_b64 = os.environ.get("BQ_CREDENTIALS_B64", "").strip()

    if creds_b64:
        try:
            raw_json = base64.b64decode(creds_b64).decode("utf-8")
            info = json.loads(raw_json)
        except (binascii.Error, UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise ValueError(
                f"BQ_CREDENTIALS_B64 no es un Base64/JSON válido: {exc}"
            ) from exc

        credentials = service_account.Credentials.from_service_account_info(info)
        resolved_project = project_id or str(info.get("project_id", "")).strip()
        if not resolved_project:
            raise ValueError(
                "BQ_PROJECT_ID no está configurado y el JSON de credenciales no incluye 'project_id'."
            )
        return credentials, resolved_project

    creds_path = os.environ.get("GOOGLE_APPLICATION_CREDENTIALS", "").strip()
    if creds_path:
        if not os.path.isfile(creds_path):
            raise FileNotFoundError(
                f"No se encontró el archivo de credenciales de BigQuery en: {creds_path}"
            )
        credentials = service_account.Credentials.from_service_account_file(creds_path)
        resolved_project = project_id or (credentials.project_id or "").strip()
        if not resolved_project:
            raise ValueError("BQ_PROJECT_ID no está configurado en las variables de entorno.")
        return credentials, resolved_project

    raise ValueError(
        "No hay credenciales de BigQuery configuradas. Define BQ_CREDENTIALS_B64 en Dockhand "
        "(o GOOGLE_APPLICATION_CREDENTIALS para uso local con archivo)."
    )


def _get_bq_config() -> dict[str, Any]:
    credentials, project_id = _load_bq_credentials_and_project()
    dataset_id = os.environ.get("BQ_DATASET", "dwh_financial_marts").strip()
    location = os.environ.get("BQ_LOCATION", "europe-southwest1").strip()
    source_schema = os.environ.get("BQ_SOURCE_SCHEMA", "marts").strip()

    return {
        "credentials": credentials,
        "project_id": project_id,
        "dataset_id": dataset_id,
        "location": location,
        "source_schema": source_schema,
    }


def _discover_tables(conn, schema: str) -> list[str]:
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT table_name
            FROM information_schema.tables
            WHERE table_schema = %s
              AND table_type = 'BASE TABLE'
            ORDER BY table_name
            """,
            (schema,),
        )
        return [row[0] for row in cur.fetchall()]


def _get_table_schema(conn, schema: str, table: str) -> list[tuple[str, bigquery.SchemaField]]:
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT column_name, data_type, is_nullable
            FROM information_schema.columns
            WHERE table_schema = %s
              AND table_name = %s
            ORDER BY ordinal_position
            """,
            (schema, table),
        )
        rows = cur.fetchall()

    if not rows:
        raise ValueError(f"La tabla '{schema}.{table}' no tiene columnas o no existe.")

    columns: list[tuple[str, bigquery.SchemaField]] = []
    for col_name, data_type, _ in rows:
        bq_type = PG_TO_BQ_TYPE.get(data_type.lower(), "STRING")
        columns.append((col_name, bigquery.SchemaField(col_name, bq_type, mode="NULLABLE")))

    return columns


def _serialize_value(value: Any, bq_type: str) -> Any:
    if value is None:
        return None

    if isinstance(value, Decimal):
        return str(value)

    if isinstance(value, datetime):
        if bq_type == "TIMESTAMP":
            if value.tzinfo is None:
                return value.replace(tzinfo=timezone.utc).isoformat()
            return value.astimezone(timezone.utc).isoformat()
        return value.replace(tzinfo=None).isoformat()

    if isinstance(value, date):
        return value.isoformat()

    if isinstance(value, dt_time):
        return value.isoformat()

    if isinstance(value, UUID):
        return str(value)

    if bq_type == "JSON" and isinstance(value, (dict, list)):
        return json.dumps(value, ensure_ascii=False)

    return value


def _ensure_dataset(
    client: bigquery.Client,
    project_id: str,
    dataset_id: str,
    default_location: str,
) -> str:
    """
    Devuelve la región real del dataset si ya existe en BigQuery,
    o lo crea con default_location si todavía no existe.
    """
    dataset_ref = f"{project_id}.{dataset_id}"
    try:
        existing = client.get_dataset(dataset_ref)
        return existing.location or default_location
    except NotFound:
        dataset = bigquery.Dataset(dataset_ref)
        dataset.location = default_location
        created = client.create_dataset(dataset, exists_ok=True)
        return created.location or default_location


def _recreate_if_layout_changed(
    bq_client: bigquery.Client,
    table_id: str,
    job_config: bigquery.LoadJobConfig,
) -> None:
    """
    BigQuery no permite cambiar el particionado o clustering de una tabla existente
    mediante WRITE_TRUNCATE. Si la especificación cambió, eliminamos la tabla para recrearla.
    """
    try:
        existing = bq_client.get_table(table_id)
    except NotFound:
        return

    cur_tp = (
        (existing.time_partitioning.type_, existing.time_partitioning.field)
        if existing.time_partitioning
        else None
    )
    new_tp = (
        (job_config.time_partitioning.type_, job_config.time_partitioning.field)
        if job_config.time_partitioning
        else None
    )
    cur_cluster = list(existing.clustering_fields or [])
    new_cluster = list(job_config.clustering_fields or [])

    if cur_tp != new_tp or cur_cluster != new_cluster:
        bq_client.delete_table(table_id, not_found_ok=True)


def _sync_single_table(
    conn,
    bq_client: bigquery.Client,
    source_schema: str,
    table: str,
    project_id: str,
    dataset_id: str,
    location: str,
) -> dict[str, Any]:
    started = time.monotonic()
    col_defs = _get_table_schema(conn, source_schema, table)
    col_names = [name for name, _ in col_defs]
    bq_schema = [field for _, field in col_defs]
    bq_types = [field.field_type for field in bq_schema]

    rows_exported = 0
    query = sql.SQL("SELECT {cols} FROM {schema}.{table}").format(
        cols=sql.SQL(", ").join(sql.Identifier(c) for c in col_names),
        schema=sql.Identifier(source_schema),
        table=sql.Identifier(table),
    )

    with tempfile.NamedTemporaryFile(mode="w+b", suffix=f"_{table}.ndjson") as tmp:
        # Cursor nombrado (server-side) para volcar filas en streaming sin cargar la tabla en RAM
        with conn.cursor(name=f"bq_export_{table}") as cur:
            cur.itersize = FETCH_BATCH_SIZE
            cur.execute(query)

            while True:
                batch = cur.fetchmany(FETCH_BATCH_SIZE)
                if not batch:
                    break

                lines = []
                for row in batch:
                    record = {
                        col_names[i]: _serialize_value(row[i], bq_types[i])
                        for i in range(len(col_names))
                    }
                    lines.append(json.dumps(record, ensure_ascii=False))

                tmp.write(("\n".join(lines) + "\n").encode("utf-8"))
                rows_exported += len(batch)

        tmp.flush()
        tmp.seek(0)

        table_id = f"{project_id}.{dataset_id}.{table}"
        job_config = bigquery.LoadJobConfig(
            schema=bq_schema,
            source_format=bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
            write_disposition=bigquery.WriteDisposition.WRITE_TRUNCATE,
            create_disposition=bigquery.CreateDisposition.CREATE_IF_NEEDED,
        )

        # Aplicar particionado y clustering si está configurado y las columnas existen
        opt = TABLE_OPTIMIZATIONS.get(table)
        if opt:
            partition_field = opt.get("partition_field")
            if partition_field and partition_field in col_names:
                job_config.time_partitioning = bigquery.TimePartitioning(
                    type_=opt["partition_type"],
                    field=partition_field,
                )
            clustering_fields = [
                f for f in opt.get("clustering_fields", []) if f in col_names
            ]
            if clustering_fields:
                job_config.clustering_fields = clustering_fields

        if rows_exported == 0:
            # BigQuery rechaza archivos NDJSON vacíos en load jobs: recreamos la tabla vacía con su esquema
            bq_client.delete_table(table_id, not_found_ok=True)
            empty_table = bigquery.Table(table_id, schema=bq_schema)
            if job_config.time_partitioning:
                empty_table.time_partitioning = job_config.time_partitioning
            if job_config.clustering_fields:
                empty_table.clustering_fields = job_config.clustering_fields
            bq_client.create_table(empty_table)
        else:
            _recreate_if_layout_changed(bq_client, table_id, job_config)
            load_job = bq_client.load_table_from_file(
                tmp,
                table_id,
                location=location,
                job_config=job_config,
            )
            load_job.result()

        dest_table = bq_client.get_table(table_id)

    elapsed = round(time.monotonic() - started, 2)
    return {
        "table": table,
        "rows_exported": rows_exported,
        "bq_rows": dest_table.num_rows,
        "duration_seconds": elapsed,
    }


def sync_marts_to_bigquery(tables: list[str] | None = None) -> dict[str, Any]:
    """
    Exporta las tablas materializadas del esquema `marts` en PostgreSQL hacia BigQuery
    usando Batch Load Jobs (gratuitos) con WRITE_TRUNCATE.
    """
    started = time.monotonic()
    cfg = _get_bq_config()
    bq_client = bigquery.Client(
        project=cfg["project_id"],
        credentials=cfg["credentials"],
    )

    effective_location = _ensure_dataset(
        bq_client,
        cfg["project_id"],
        cfg["dataset_id"],
        cfg["location"],
    )

    conn = _get_pg_connection()
    try:
        # Necesario para usar cursores server-side en psycopg2 sin errores de transacción
        conn.set_session(readonly=True, autocommit=False)
        available_tables = _discover_tables(conn, cfg["source_schema"])

        if not available_tables:
            raise ValueError(
                f"No se encontraron tablas en el esquema '{cfg['source_schema']}' de PostgreSQL."
            )

        if tables:
            invalid = [t for t in tables if t not in available_tables]
            if invalid:
                raise ValueError(
                    f"Tabla(s) no encontrada(s) en '{cfg['source_schema']}': {', '.join(invalid)}. "
                    f"Disponibles: {', '.join(available_tables)}"
                )
            target_tables = tables
        else:
            target_tables = available_tables

        results = []
        for table in target_tables:
            result = _sync_single_table(
                conn=conn,
                bq_client=bq_client,
                source_schema=cfg["source_schema"],
                table=table,
                project_id=cfg["project_id"],
                dataset_id=cfg["dataset_id"],
                location=effective_location,
            )
            results.append(result)

        conn.commit()
    finally:
        conn.close()

    return {
        "project_id": cfg["project_id"],
        "dataset": cfg["dataset_id"],
        "location": effective_location,
        "source_schema": cfg["source_schema"],
        "tables_synced": len(results),
        "total_duration_seconds": round(time.monotonic() - started, 2),
        "tables": results,
    }
