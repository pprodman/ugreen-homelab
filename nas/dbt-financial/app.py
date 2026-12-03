import os
import subprocess
import threading
from datetime import datetime, timezone

from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

from bq_sync import sync_marts_to_bigquery


app = FastAPI(
    title="DWH Financial dbt Runner",
    version="1.2.0"
)


# -------------------------------------------------------------------
# Estado de ejecución
# -------------------------------------------------------------------

execution_lock = threading.Lock()

execution_state = {
    "status": "idle",
    "task": None,
    "started_at": None,
    "finished_at": None,
    "command": None,
    "return_code": None,
    "output": None,
    "sync_result": None,
}


# -------------------------------------------------------------------
# Request models
# -------------------------------------------------------------------

class RunRequest(BaseModel):
    select: str = "staging"
    full_refresh: bool = False
    run_tests: bool = False
    sync_bigquery: bool = False
    bq_tables: list[str] | None = None


class SyncBigQueryRequest(BaseModel):
    tables: list[str] | None = None


# -------------------------------------------------------------------
# Configuración
# -------------------------------------------------------------------

ALLOWED_SELECTS = {
    "staging",
    "intermediate",
    "marts",
    "marts.core",
    "marts.pnl",
    "marts.household",
    "marts.wealth",
    "marts.capex",
    "marts.quality",
    "staging+",
    "intermediate+",
    "marts+",
    "tag:mart",
    "*",
}


# -------------------------------------------------------------------
# Helpers
# -------------------------------------------------------------------

def utc_now():
    return datetime.now(timezone.utc).isoformat()


def validate_select(select: str):
    """
    Permite uno o varios selectores dbt separados por espacios.

    Ejemplos válidos:
        staging
        intermediate
        staging intermediate
        staging intermediate marts
        staging+ intermediate+
        *
    """

    selectors = select.split()

    if not selectors:
        raise HTTPException(
            status_code=400,
            detail="Select cannot be empty."
        )

    invalid = [
        selector
        for selector in selectors
        if selector not in ALLOWED_SELECTS
    ]

    if invalid:
        raise HTTPException(
            status_code=400,
            detail=f"Invalid select(s): {', '.join(invalid)}"
        )


def run_dbt(
    select: str,
    full_refresh: bool,
    run_tests: bool = False,
    sync_bigquery: bool = False,
    bq_tables: list[str] | None = None,
):
    global execution_state

    dbt_subcommand = "build" if run_tests else "run"
    command = [
        "dbt",
        dbt_subcommand,
        "--select",
        *select.split(),
    ]

    if full_refresh:
        command.append("--full-refresh")

    task_base = "dbt_build" if run_tests else "dbt_run"
    execution_state = {
        "status": "running",
        "task": f"{task_base}_and_sync" if sync_bigquery else task_base,
        "started_at": utc_now(),
        "finished_at": None,
        "command": command,
        "return_code": None,
        "output": None,
        "sync_result": None,
    }

    try:
        result = subprocess.run(
            command,
            cwd="/workspace",
            capture_output=True,
            text=True,
            env=os.environ.copy(),
        )

        output = ""

        if result.stdout:
            output += result.stdout

        if result.stderr:
            output += "\n" + result.stderr

        if result.returncode != 0:
            execution_state.update({
                "status": "error",
                "finished_at": utc_now(),
                "return_code": result.returncode,
                "output": output,
            })
            return

        sync_result = None
        if sync_bigquery:
            execution_state["output"] = output
            sync_result = sync_marts_to_bigquery(tables=bq_tables)

        execution_state.update({
            "status": "success",
            "finished_at": utc_now(),
            "return_code": result.returncode,
            "output": output,
            "sync_result": sync_result,
        })

    except Exception as exc:
        existing_output = execution_state.get("output") or ""
        prefix = "\n[ERROR] " if existing_output else "[ERROR] "
        execution_state.update({
            "status": "error",
            "finished_at": utc_now(),
            "return_code": -1,
            "output": f"{existing_output}{prefix}{exc}",
        })

    finally:
        execution_lock.release()


def run_bigquery_sync(tables: list[str] | None = None):
    global execution_state

    execution_state = {
        "status": "running",
        "task": "bigquery_sync",
        "started_at": utc_now(),
        "finished_at": None,
        "command": None,
        "return_code": None,
        "output": None,
        "sync_result": None,
    }

    try:
        sync_result = sync_marts_to_bigquery(tables=tables)
        execution_state.update({
            "status": "success",
            "finished_at": utc_now(),
            "return_code": 0,
            "output": f"Synced {sync_result['tables_synced']} table(s) to BigQuery dataset '{sync_result['dataset']}'.",
            "sync_result": sync_result,
        })

    except Exception as exc:
        execution_state.update({
            "status": "error",
            "finished_at": utc_now(),
            "return_code": -1,
            "output": str(exc),
        })

    finally:
        execution_lock.release()


# -------------------------------------------------------------------
# Endpoints
# -------------------------------------------------------------------

@app.get("/health")
def health():
    has_creds = bool(
        os.getenv("BQ_CREDENTIALS_B64", "").strip()
        or os.getenv("GOOGLE_APPLICATION_CREDENTIALS", "").strip()
    )
    return {
        "status": "ok",
        "service": "dbt-runner",
        "bigquery_configured": has_creds,
    }


@app.get("/status")
def status():
    return execution_state


@app.post("/run")
def run(request: RunRequest):

    validate_select(request.select)

    if not execution_lock.acquire(blocking=False):
        raise HTTPException(
            status_code=409,
            detail="A dbt or BigQuery sync execution is already running."
        )

    thread = threading.Thread(
        target=run_dbt,
        args=(
            request.select,
            request.full_refresh,
            request.run_tests,
            request.sync_bigquery,
            request.bq_tables,
        ),
        daemon=True,
    )

    thread.start()

    task_base = "dbt_build" if request.run_tests else "dbt_run"
    return {
        "status": "started",
        "task": f"{task_base}_and_sync" if request.sync_bigquery else task_base,
        "select": request.select,
        "full_refresh": request.full_refresh,
        "run_tests": request.run_tests,
        "sync_bigquery": request.sync_bigquery,
        "bq_tables": request.bq_tables,
    }


@app.post("/sync-bigquery")
def sync_bigquery(request: SyncBigQueryRequest | None = None):

    tables = request.tables if request else None

    if not execution_lock.acquire(blocking=False):
        raise HTTPException(
            status_code=409,
            detail="A dbt or BigQuery sync execution is already running."
        )

    thread = threading.Thread(
        target=run_bigquery_sync,
        args=(tables,),
        daemon=True,
    )

    thread.start()

    return {
        "status": "started",
        "task": "bigquery_sync",
        "tables": tables or "all_marts",
    }
