from __future__ import annotations

import json
import os
import secrets
import sqlite3
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

from fastapi import FastAPI, Header, HTTPException, Query
from pydantic import BaseModel, Field


APP_NAME = "漫剧记录服务器"
DATA_DIR = Path(os.environ.get("RFT_DATA_DIR", "/var/lib/redfruittracker"))
DATABASE_PATH = DATA_DIR / "redfruittracker.sqlite3"
SERVER_TOKEN = os.environ.get("RFT_SERVER_TOKEN", "")
SNAPSHOT_ID = "library-snapshot"
SYNC_RECORD_KEYS = {
    "series": ("sourceSeriesID",),
    "seasons": ("sourceSeasonKey",),
    "episodes": ("sourceVid",),
    "personalRecords": ("sourceSeriesID",),
    "officialSnapshots": ("sourceSeriesID", "capturedAt"),
    "importInboxItems": ("originalURL",),
    "updateNotifications": ("id",),
}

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

            CREATE TABLE IF NOT EXISTS sync_trash (
                id TEXT PRIMARY KEY,
                source_series_id TEXT NOT NULL,
                payload TEXT NOT NULL,
                deleted_at TEXT NOT NULL,
                expires_at TEXT NOT NULL,
                restored_at TEXT
            );

            CREATE INDEX IF NOT EXISTS sync_trash_active_index
                ON sync_trash(restored_at, expires_at);
            """
        )
        connection.execute(
            "DELETE FROM sync_trash WHERE restored_at IS NULL AND expires_at <= ?",
            (utc_now(),),
        )


def require_token(api_key: str | None) -> None:
    if not SERVER_TOKEN or not secrets.compare_digest(
        api_key.encode("utf-8") if api_key is not None else b"",
        SERVER_TOKEN.encode("utf-8"),
    ):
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


class SyncChangesRequest(BaseModel):
    base_revision: int = Field(alias="baseRevision", ge=0)
    changes: SyncSnapshotRequest


class TrashSeriesRequest(BaseModel):
    base_revision: int = Field(alias="baseRevision", ge=0)
    source_series_id: str = Field(alias="sourceSeriesID", min_length=1, max_length=500)

    model_config = {"populate_by_name": True}


class SyncMutationRequest(BaseModel):
    action: str = Field(min_length=1, max_length=40)
    base_revision: int | None = Field(default=None, alias="baseRevision", ge=0)
    source_series_id: str | None = Field(default=None, alias="sourceSeriesID", max_length=500)
    trash_id: str | None = Field(default=None, alias="trashID", max_length=80)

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
    if record_id == SNAPSHOT_ID:
        raise HTTPException(status_code=400, detail="reserved record id")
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
    if record_id == SNAPSHOT_ID:
        raise HTTPException(status_code=400, detail="reserved record id")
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
    protocol: int = Query(default=1, ge=1, le=2),
    since_revision: int | None = Query(default=None, alias="sinceRevision", ge=0),
    trash: bool = Query(default=False),
) -> dict[str, Any]:
    require_token(x_api_key)
    if trash:
        return list_sync_trash(x_api_key)
    with connect() as connection:
        row = library_snapshot_row(connection)
    revision = row["revision"] if row else 0
    unchanged = protocol == 2 and since_revision == revision
    payload = json.loads(row["payload"]) if row and not unchanged else None
    if payload is not None:
        payload.pop("_syncProtocol", None)
    result = {"snapshot": payload, "updatedAt": row["updated_at"] if row else None}
    if protocol == 2:
        result.update(protocol=2, revision=revision, unchanged=unchanged)
    return result


@app.post("/api/v1/sync/snapshot")
def mutate_sync_snapshot(
    request: SyncMutationRequest,
    x_api_key: str | None = Header(default=None),
) -> dict[str, Any]:
    require_token(x_api_key)
    if request.action == "trashSeries":
        if request.base_revision is None or not request.source_series_id:
            raise HTTPException(status_code=422, detail="trashSeries requires baseRevision and sourceSeriesID")
        return trash_sync_series(
            TrashSeriesRequest(
                baseRevision=request.base_revision,
                sourceSeriesID=request.source_series_id,
            ),
            x_api_key,
        )
    if request.action == "restoreTrash":
        if not request.trash_id:
            raise HTTPException(status_code=422, detail="restoreTrash requires trashID")
        return restore_sync_trash(request.trash_id, x_api_key)
    raise HTTPException(status_code=400, detail="unsupported sync mutation")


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
    payload["_syncProtocol"] = 2
    with connect() as connection:
        connection.execute("BEGIN IMMEDIATE")
        existing = library_snapshot_row(connection)
        next_revision = (existing["revision"] if existing else 0) + 1
        write_library_snapshot(connection, payload, next_revision, now)
    return {"revision": next_revision, "updatedAt": now}


@app.patch("/api/v1/sync/snapshot")
def patch_sync_snapshot(
    request: SyncChangesRequest,
    x_api_key: str | None = Header(default=None),
) -> dict[str, Any]:
    require_token(x_api_key)
    if request.changes.schema_version != 1:
        raise HTTPException(status_code=400, detail="unsupported snapshot schema")
    changes = request.changes.model_dump(by_alias=True, exclude_none=True)
    with connect() as connection:
        connection.execute("BEGIN IMMEDIATE")
        existing = library_snapshot_row(connection)
        revision = existing["revision"] if existing else 0
        if request.base_revision != revision:
            raise HTTPException(status_code=409, detail="snapshot revision changed")
        payload = json.loads(existing["payload"]) if existing else {
            "schemaVersion": 1,
        }
        changed = False
        for collection, keys in SYNC_RECORD_KEYS.items():
            if not changes[collection]:
                continue
            records = payload.setdefault(collection, [])
            index: dict[tuple[str, ...], list[int]] = {}
            for position, record in enumerate(records):
                index.setdefault(sync_record_key(record, keys), []).append(position)
            seen = set()
            for record in changes[collection]:
                key = sync_record_key(record, keys)
                if key in seen:
                    raise HTTPException(status_code=422, detail="duplicate change")
                seen.add(key)
                positions = index.get(key, [])
                if not positions:
                    records.append(record)
                    changed = True
                elif any(records[position] != record for position in positions):
                    if any(records[position] != records[positions[0]] for position in positions):
                        raise HTTPException(status_code=409, detail="ambiguous existing record")
                    for position in positions:
                        records[position] = record
                    changed = True
        if not changed:
            return {"revision": revision, "updatedAt": existing["updated_at"] if existing else None}
        now = utc_now()
        payload.update(exportedAt=changes["exportedAt"], _syncProtocol=2)
        for collection in SYNC_RECORD_KEYS:
            payload.setdefault(collection, [])
        write_library_snapshot(connection, payload, revision + 1, now)
    return {"revision": revision + 1, "updatedAt": now}


@app.post("/api/v1/sync/trash/series")
def trash_sync_series(
    request: TrashSeriesRequest,
    x_api_key: str | None = Header(default=None),
) -> dict[str, Any]:
    require_token(x_api_key)
    with connect() as connection:
        connection.execute("BEGIN IMMEDIATE")
        existing = library_snapshot_row(connection)
        revision = existing["revision"] if existing else 0
        if request.base_revision != revision:
            raise HTTPException(status_code=409, detail="snapshot revision changed")
        if existing is None:
            raise HTTPException(status_code=404, detail="library snapshot not found")

        payload = json.loads(existing["payload"])
        removed = snapshot_series_payload(payload, request.source_series_id)
        if not removed["series"]:
            raise HTTPException(status_code=404, detail="series not found")

        now = utc_now()
        expires_at = (datetime.now(timezone.utc) + timedelta(days=90)).isoformat()
        trash_id = str(uuid.uuid4())
        connection.execute(
            """
            INSERT INTO sync_trash
                (id, source_series_id, payload, deleted_at, expires_at, restored_at)
            VALUES (?, ?, ?, ?, ?, NULL)
            """,
            (
                trash_id,
                request.source_series_id,
                json.dumps(removed, ensure_ascii=False),
                now,
                expires_at,
            ),
        )
        for collection in SYNC_RECORD_KEYS:
            payload[collection] = [
                value
                for value in payload.get(collection, [])
                if value not in removed[collection]
            ]
        payload["exportedAt"] = now
        payload["_syncProtocol"] = 2
        write_library_snapshot(connection, payload, revision + 1, now)
    return {
        "trashID": trash_id,
        "revision": revision + 1,
        "updatedAt": now,
        "expiresAt": expires_at,
    }


@app.get("/api/v1/sync/trash")
def list_sync_trash(
    x_api_key: str | None = Header(default=None),
) -> dict[str, Any]:
    require_token(x_api_key)
    now = utc_now()
    with connect() as connection:
        rows = connection.execute(
            """
            SELECT id, source_series_id, deleted_at, expires_at
            FROM sync_trash
            WHERE restored_at IS NULL AND expires_at > ?
            ORDER BY deleted_at DESC
            """,
            (now,),
        ).fetchall()
    return {
        "items": [
            {
                "id": row["id"],
                "sourceSeriesID": row["source_series_id"],
                "deletedAt": row["deleted_at"],
                "expiresAt": row["expires_at"],
            }
            for row in rows
        ]
    }


@app.post("/api/v1/sync/trash/{trash_id}/restore")
def restore_sync_trash(
    trash_id: str,
    x_api_key: str | None = Header(default=None),
) -> dict[str, Any]:
    require_token(x_api_key)
    now = utc_now()
    with connect() as connection:
        connection.execute("BEGIN IMMEDIATE")
        trash = connection.execute(
            """
            SELECT payload, expires_at
            FROM sync_trash
            WHERE id = ? AND restored_at IS NULL
            """,
            (trash_id,),
        ).fetchone()
        if trash is None:
            raise HTTPException(status_code=404, detail="trash item not found")
        if trash["expires_at"] <= now:
            raise HTTPException(status_code=410, detail="trash item expired")
        existing = library_snapshot_row(connection)
        revision = existing["revision"] if existing else 0
        payload = json.loads(existing["payload"]) if existing else {
            "schemaVersion": 1,
            "exportedAt": now,
        }
        restored = json.loads(trash["payload"])
        for collection, keys in SYNC_RECORD_KEYS.items():
            merge_snapshot_records(payload.setdefault(collection, []), restored.get(collection, []), keys)
        payload["exportedAt"] = now
        payload["_syncProtocol"] = 2
        write_library_snapshot(connection, payload, revision + 1, now)
        connection.execute(
            "UPDATE sync_trash SET restored_at = ? WHERE id = ?",
            (now, trash_id),
        )
    return {"revision": revision + 1, "updatedAt": now}


def sync_record_key(record: dict[str, Any], keys: tuple[str, ...]) -> tuple[str, ...]:
    values = tuple(record.get(key) for key in keys)
    if any(not isinstance(value, str) or not value for value in values):
        raise HTTPException(status_code=422, detail="missing record identifier")
    return values


def snapshot_series_payload(payload: dict[str, Any], source_series_id: str) -> dict[str, list[dict[str, Any]]]:
    removed: dict[str, list[dict[str, Any]]] = {
        collection: [] for collection in SYNC_RECORD_KEYS
    }
    for collection in SYNC_RECORD_KEYS:
        for value in payload.get(collection, []):
            if value.get("sourceSeriesID") == source_series_id:
                removed[collection].append(value)
    return removed


def merge_snapshot_records(
    target: list[dict[str, Any]],
    restored: list[dict[str, Any]],
    keys: tuple[str, ...],
) -> None:
    indexes: dict[tuple[str, ...], list[int]] = {}
    for index, value in enumerate(target):
        indexes.setdefault(sync_record_key(value, keys), []).append(index)
    for value in restored:
        key = sync_record_key(value, keys)
        positions = indexes.get(key, [])
        if not positions:
            target.append(value)
            indexes[key] = [len(target) - 1]
        else:
            for index in positions:
                target[index] = value


def library_snapshot_row(connection: sqlite3.Connection) -> sqlite3.Row | None:
    return connection.execute(
        "SELECT payload, revision, updated_at FROM records WHERE id = ? AND record_type = ?",
        (SNAPSHOT_ID, "librarySnapshot"),
    ).fetchone()


def write_library_snapshot(
    connection: sqlite3.Connection, payload: dict[str, Any], revision: int, now: str
) -> None:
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
            SNAPSHOT_ID,
            "librarySnapshot",
            json.dumps(payload, ensure_ascii=False),
            revision,
            now,
        ),
    )
