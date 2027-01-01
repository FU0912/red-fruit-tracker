from __future__ import annotations

import json
import os
import sqlite3
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from fastapi import FastAPI, Header, HTTPException, Query
from pydantic import BaseModel, Field


APP_NAME = "漫剧记录服务器"
DATA_DIR = Path(os.environ.get("RFT_DATA_DIR", "/var/lib/redfruittracker"))
DATABASE_PATH = DATA_DIR / "redfruittracker.sqlite3"
SERVER_TOKEN = os.environ.get("RFT_SERVER_TOKEN", "")

app = FastAPI(title=APP_NAME, version="0.1.0")


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def connect() -> sqlite3.Connection:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    connection = sqlite3.connect(DATABASE_PATH)
    connection.row_factory = sqlite3.Row
    connection.execute("PRAGMA journal_mode=WAL")
    connection.execute("PRAGMA foreign_keys=ON")
    return connection


def initialize_database() -> None:
    with connect() as connection:
        connection.executescript(
            """
            CREATE TABLE IF NOT EXISTS records (
                id TEXT PRIMARY KEY,
                record_type TEXT NOT NULL,
                payload TEXT NOT NULL,
                revision INTEGER NOT NULL,
                updated_at TEXT NOT NULL,
                deleted INTEGER NOT NULL DEFAULT 0
            );

            CREATE INDEX IF NOT EXISTS records_updated_at_index
                ON records(updated_at);

            CREATE TABLE IF NOT EXISTS analysis_jobs (
                id TEXT PRIMARY KEY,
                status TEXT NOT NULL,
                request_payload TEXT NOT NULL,
                result_payload TEXT,
                error TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            """
        )


def require_token(api_key: str | None) -> None:
    if SERVER_TOKEN and api_key != SERVER_TOKEN:
        raise HTTPException(status_code=401, detail="invalid api key")


class RecordRequest(BaseModel):
    id: str | None = None
    record_type: str = Field(min_length=1, max_length=80)
    payload: dict[str, Any]
    revision: int | None = None


class AnalysisJobRequest(BaseModel):
    source_type: str = Field(min_length=1, max_length=40)
    source_reference: str | None = None
    instruction: str = Field(min_length=1, max_length=20_000)
    options: dict[str, Any] = Field(default_factory=dict)


class SyncSnapshotRequest(BaseModel):
    schema_version: int = Field(default=1, alias="schemaVersion")
    exported_at: str = Field(alias="exportedAt")
    series: list[dict[str, Any]] = Field(default_factory=list)
    seasons: list[dict[str, Any]] = Field(default_factory=list)
    episodes: list[dict[str, Any]] = Field(default_factory=list)
    personal_records: list[dict[str, Any]] = Field(default_factory=list, alias="personalRecords")
    official_snapshots: list[dict[str, Any]] = Field(default_factory=list, alias="officialSnapshots")
    import_inbox_items: list[dict[str, Any]] = Field(default_factory=list, alias="importInboxItems")
    update_notifications: list[dict[str, Any]] = Field(default_factory=list, alias="updateNotifications")

    model_config = {"populate_by_name": True}


@app.on_event("startup")
def startup() -> None:
    initialize_database()


@app.get("/health")
def health() -> dict[str, Any]:
    return {
        "ok": True,
        "service": APP_NAME,
        "version": app.version,
        "database": str(DATABASE_PATH),
        "time": utc_now(),
    }


@app.get("/api/v1/records")
def list_records(
    since: str | None = Query(default=None),
    x_api_key: str | None = Header(default=None),
) -> dict[str, Any]:
    require_token(x_api_key)
    with connect() as connection:
        if since:
            rows = connection.execute(
                """
                SELECT id, record_type, payload, revision, updated_at, deleted
                FROM records
                WHERE updated_at > ?
                ORDER BY updated_at, id
                """,
                (since,),
            ).fetchall()
        else:
            rows = connection.execute(
                """
                SELECT id, record_type, payload, revision, updated_at, deleted
                FROM records
                ORDER BY updated_at, id
                """
            ).fetchall()

    return {
        "records": [
            {
                "id": row["id"],
                "recordType": row["record_type"],
                "payload": json.loads(row["payload"]),
                "revision": row["revision"],
                "updatedAt": row["updated_at"],
                "deleted": bool(row["deleted"]),
            }
            for row in rows
        ]
    }


@app.post("/api/v1/records")
def upsert_record(
    request: RecordRequest,
    x_api_key: str | None = Header(default=None),
) -> dict[str, Any]:
    require_token(x_api_key)
    record_id = request.id or str(uuid.uuid4())
    now = utc_now()

    with connect() as connection:
        existing = connection.execute(
            "SELECT revision FROM records WHERE id = ?", (record_id,)
        ).fetchone()
        current_revision = existing["revision"] if existing else 0
        if request.revision is not None and request.revision != current_revision:
            raise HTTPException(
                status_code=409,
                detail={
                    "reason": "revision_conflict",
                    "currentRevision": current_revision,
                },
            )

        next_revision = current_revision + 1
        connection.execute(
            """
            INSERT INTO records (id, record_type, payload, revision, updated_at, deleted)
            VALUES (?, ?, ?, ?, ?, 0)
            ON CONFLICT(id) DO UPDATE SET
                record_type = excluded.record_type,
                payload = excluded.payload,
                revision = excluded.revision,
                updated_at = excluded.updated_at,
                deleted = 0
            """,
            (
                record_id,
                request.record_type,
                json.dumps(request.payload, ensure_ascii=False),
                next_revision,
                now,
            ),
        )

    return {
        "id": record_id,
        "revision": next_revision,
        "updatedAt": now,
    }


@app.delete("/api/v1/records/{record_id}")
def delete_record(
    record_id: str,
    x_api_key: str | None = Header(default=None),
) -> dict[str, Any]:
    require_token(x_api_key)
    now = utc_now()
    with connect() as connection:
        existing = connection.execute(
            "SELECT revision FROM records WHERE id = ?", (record_id,)
        ).fetchone()
        if existing is None:
            raise HTTPException(status_code=404, detail="record not found")
        revision = existing["revision"] + 1
        connection.execute(
            """
            UPDATE records
            SET revision = ?, updated_at = ?, deleted = 1
            WHERE id = ?
            """,
            (revision, now, record_id),
        )
    return {"id": record_id, "revision": revision, "updatedAt": now}


@app.post("/api/v1/analysis/jobs", status_code=202)
def create_analysis_job(
    request: AnalysisJobRequest,
    x_api_key: str | None = Header(default=None),
) -> dict[str, Any]:
    require_token(x_api_key)
    job_id = str(uuid.uuid4())
    now = utc_now()
    with connect() as connection:
        connection.execute(
            """
            INSERT INTO analysis_jobs
                (id, status, request_payload, created_at, updated_at)
            VALUES (?, 'queued', ?, ?, ?)
            """,
            (
                job_id,
                json.dumps(request.model_dump(), ensure_ascii=False),
                now,
                now,
            ),
        )
    return {"id": job_id, "status": "queued", "createdAt": now}


@app.get("/api/v1/analysis/jobs/{job_id}")
def get_analysis_job(
    job_id: str,
    x_api_key: str | None = Header(default=None),
) -> dict[str, Any]:
    require_token(x_api_key)
    with connect() as connection:
        row = connection.execute(
            "SELECT * FROM analysis_jobs WHERE id = ?", (job_id,)
        ).fetchone()
    if row is None:
        raise HTTPException(status_code=404, detail="analysis job not found")
    return {
        "id": row["id"],
        "status": row["status"],
        "request": json.loads(row["request_payload"]),
        "result": json.loads(row["result_payload"])
        if row["result_payload"]
        else None,
        "error": row["error"],
        "createdAt": row["created_at"],
        "updatedAt": row["updated_at"],
    }


@app.get("/api/v1/sync/snapshot")
def get_sync_snapshot(
    x_api_key: str | None = Header(default=None),
) -> dict[str, Any]:
    require_token(x_api_key)
    with connect() as connection:
        row = connection.execute(
            "SELECT payload, updated_at FROM records WHERE id = ? AND record_type = ?",
            ("library-snapshot", "librarySnapshot"),
        ).fetchone()
    if row is None:
        return {"snapshot": None, "updatedAt": None}
    return {"snapshot": json.loads(row["payload"]), "updatedAt": row["updated_at"]}


@app.put("/api/v1/sync/snapshot")
def put_sync_snapshot(
    request: SyncSnapshotRequest,
    x_api_key: str | None = Header(default=None),
) -> dict[str, Any]:
    require_token(x_api_key)
    if request.schema_version != 1:
        raise HTTPException(status_code=400, detail="unsupported snapshot schema")

    now = utc_now()
    payload = request.model_dump(by_alias=True, exclude_none=True)
    with connect() as connection:
        existing = connection.execute(
            "SELECT revision FROM records WHERE id = ?", ("library-snapshot",)
        ).fetchone()
        next_revision = (existing["revision"] if existing else 0) + 1
        connection.execute(
            """
            INSERT INTO records (id, record_type, payload, revision, updated_at, deleted)
            VALUES (?, ?, ?, ?, ?, 0)
            ON CONFLICT(id) DO UPDATE SET
                payload = excluded.payload,
                revision = excluded.revision,
                updated_at = excluded.updated_at,
                deleted = 0
            """,
            (
                "library-snapshot",
                "librarySnapshot",
                json.dumps(payload, ensure_ascii=False),
                next_revision,
                now,
            ),
        )
    return {"revision": next_revision, "updatedAt": now}
