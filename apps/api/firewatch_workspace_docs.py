"""Workspace document sync API: per-owner, per-account JSON documents with monotonic revisions.

Every document lives in the ``workspace_documents`` table, keyed by (owner, account, doc_key).
Values are stored as JSON strings and returned as their original JSON types. Writes are atomic
upserts that increment ``revision`` in SQL so concurrent clients never lose updates.
"""

import json
import re
from datetime import datetime, timezone
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request
from starlette.concurrency import run_in_threadpool

from firewatch_accounts import account_exists
from firewatch_http import LOCAL_ORIGIN, body_for
from firewatch_schemas import OkResponse, WorkspaceDocResponse, WorkspaceDocsListResponse

router = APIRouter(prefix="/api/workspace-docs")
DOC_KEY_RE = re.compile(r"^[A-Za-z0-9_.:-]{1,160}$")
MAX_DOC_BYTES = 1_500_000


class WorkspaceDocsStore:
    """Idempotent owner-scoped document store on the shared tracking connection."""

    def __init__(self, db):
        self.db = db
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS workspace_documents (
                owner TEXT NOT NULL,
                account TEXT NOT NULL,
                doc_key TEXT NOT NULL,
                value TEXT NOT NULL,
                revision INTEGER NOT NULL,
                updated_at TEXT NOT NULL,
                PRIMARY KEY (owner, account, doc_key)
            );
        """)

    def list(self, owner, account):
        rows = self.db.execute(
            "SELECT doc_key, value, revision, updated_at FROM workspace_documents "
            "WHERE owner=? AND account=? ORDER BY doc_key",
            (owner, account)).fetchall()
        return [{"key": row["doc_key"], "value": json.loads(row["value"]), "revision": row["revision"],
                 "updated_at": row["updated_at"]} for row in rows]

    def get(self, owner, account, key):
        row = self.db.execute(
            "SELECT value, revision, updated_at FROM workspace_documents WHERE owner=? AND account=? AND doc_key=?",
            (owner, account, key)).fetchone()
        if row is None:
            return {"key": key, "value": None, "revision": 0, "updated_at": None}
        return {"key": key, "value": json.loads(row["value"]), "revision": row["revision"],
                "updated_at": row["updated_at"]}

    def put(self, owner, account, key, value):
        encoded = json.dumps(value, ensure_ascii=False)
        if len(encoded.encode("utf-8")) > MAX_DOC_BYTES:
            raise HTTPException(413, "工作区数据过大")
        stamp = datetime.now(timezone.utc).isoformat()
        with self.db:
            self.db.execute(
                """INSERT INTO workspace_documents(owner,account,doc_key,value,revision,updated_at)
                VALUES(?,?,?,?,1,?)
                ON CONFLICT(owner,account,doc_key) DO UPDATE SET
                    value=excluded.value, revision=revision+1, updated_at=excluded.updated_at""",
                (owner, account, key, encoded, stamp))
            revision = self.db.execute(
                "SELECT revision FROM workspace_documents WHERE owner=? AND account=? AND doc_key=?",
                (owner, account, key)).fetchone()["revision"]
        return {"key": key, "value": value, "revision": revision, "updated_at": stamp}

    def delete(self, owner, account, key):
        with self.db:
            self.db.execute("DELETE FROM workspace_documents WHERE owner=? AND account=? AND doc_key=?",
                            (owner, account, key))
        return {"ok": True}


def _check_key(key):
    if not DOC_KEY_RE.fullmatch(key):
        raise HTTPException(422, "文档标识只能包含字母、数字、下划线、点、冒号和连字符，且长度不超过 160")


def _owner(request, account):
    identity = request.app.state.identity
    user = identity.current(request)
    registered = account_exists(identity.db, account)
    if user is not None:
        client_hdr = request.headers.get("x-firewatch-client")
        if client_hdr and client_hdr != "user:" + user["id"]:
            raise HTTPException(409, "登录用户已变化，请刷新工作台")
        if registered:
            identity.owned(user["id"], account)
        return "user:" + user["id"]
    origin = request.headers.get("origin")
    if origin and not LOCAL_ORIGIN.fullmatch(origin):
        raise HTTPException(403, "仅接受本地工作台的工作区请求")
    if registered:
        raise HTTPException(401, "请重新登录")
    raw_client = request.headers.get("x-firewatch-client", "").strip()
    if raw_client == "local-workspace":
        return "guest:local-workspace"
    client = raw_client.lower()
    try:
        valid_uuid = bool(client) and str(UUID(client, version=4)) == client
    except ValueError:
        valid_uuid = False
    if valid_uuid:
        return "guest:" + client
    raise HTTPException(400, "工作区空间标识无效")


@router.get("", response_model=WorkspaceDocsListResponse)
def list_documents(request: Request, account: str = "default"):
    owner = _owner(request, account)
    return {"documents": request.app.state.workspace_docs.list(owner, account)}


@router.get("/{doc_key}", response_model=WorkspaceDocResponse)
def get_document(request: Request, doc_key: str, account: str = "default"):
    _check_key(doc_key)
    owner = _owner(request, account)
    return request.app.state.workspace_docs.get(owner, account, doc_key)


@router.put("/{doc_key}", response_model=WorkspaceDocResponse)
async def put_document(request: Request, doc_key: str, account: str = "default"):
    _check_key(doc_key)
    owner = _owner(request, account)
    body = await body_for(request, "工作区文档")
    if "value" not in body:
        raise HTTPException(422, "缺少 value 字段")
    store = request.app.state.workspace_docs
    return await run_in_threadpool(store.put, owner, account, doc_key, body["value"])


@router.delete("/{doc_key}", response_model=OkResponse)
def delete_document(request: Request, doc_key: str, account: str = "default"):
    _check_key(doc_key)
    owner = _owner(request, account)
    return request.app.state.workspace_docs.delete(owner, account, doc_key)
