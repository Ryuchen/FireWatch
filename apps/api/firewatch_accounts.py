"""Local users, revocable browser sessions and user-owned brokerage accounts."""
from typing import Any

import hashlib
import hmac
import json
import re
import secrets
import sqlite3
import time
from decimal import Decimal
from uuid import uuid4

from fastapi import APIRouter, HTTPException, Request, Response
from firewatch_schemas import (AccountDetailResponse, AuthSessionResponse, OkResponse, PortfoliosResponse,
                               SessionWorkspaceResponse)
from firewatch_sources import normalize
from firewatch_http import LOCAL_ORIGIN, body_for
from starlette.concurrency import run_in_threadpool

router = APIRouter(prefix="/api/identity")


def brokerage_fee_rule(db, account_id):
    return db.execute("SELECT buy_bps,sell_bps,minimum FROM brokerage_accounts WHERE id=?", (account_id,)).fetchone()


def brokerage_fee_rule_for_user(db, account_id, user_id):
    return db.execute("SELECT buy_bps,sell_bps,minimum FROM brokerage_accounts WHERE id=? AND user=?",
                      (account_id, user_id)).fetchone()


def user_account_count(db, user_id):
    return db.execute("SELECT count(*) FROM brokerage_accounts WHERE user=?", (user_id,)).fetchone()[0]


def delete_brokerage_account(db, account_id, user_id):
    return db.execute("DELETE FROM brokerage_accounts WHERE id=? AND user=?", (account_id, user_id))


def account_exists(db, account_id):
    return db.execute("SELECT 1 FROM brokerage_accounts WHERE id=?", (account_id,)).fetchone()


def user_account_ids(db, user_id):
    return [row[0] for row in db.execute("SELECT id FROM brokerage_accounts WHERE user=?", (user_id,))]


COOKIE = "firewatch_session"
# Desktop clients cannot keep an httponly cookie, so the same token travels in a header.
SESSION_HEADER = "x-firewatch-session"
SESSION_SECONDS = 7 * 86400
WATCHLIST_LIMIT = 80


def session_token(request):
    return request.cookies.get(COOKIE) or request.headers.get(SESSION_HEADER, "")


def label(value, limit, what):
    if not isinstance(value, str) or not 1 <= len(value.strip()) <= limit:
        raise HTTPException(422, f"请填写{what}，最多 {limit} 个字符")
    return value.strip()


def password_hash(password, salt):
    return hashlib.scrypt(password.encode(), salt=salt, n=2**15, r=8, p=1, dklen=32, maxmem=64 * 1024 * 1024)


class Identity:
    def __init__(self, db):
        self.db = db
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS users (
                id TEXT PRIMARY KEY, username TEXT NOT NULL, login TEXT NOT NULL UNIQUE,
                salt BLOB NOT NULL, password BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS sessions (
                token BLOB PRIMARY KEY, user TEXT NOT NULL REFERENCES users(id), expires INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS brokerage_accounts (
                id TEXT PRIMARY KEY, user TEXT NOT NULL REFERENCES users(id), name TEXT NOT NULL COLLATE NOCASE,
                broker TEXT NOT NULL, buy_bps NUMERIC NOT NULL DEFAULT 0, sell_bps NUMERIC NOT NULL DEFAULT 0,
                minimum INTEGER NOT NULL DEFAULT 0, UNIQUE(user,name));
            CREATE TABLE IF NOT EXISTS brokerage_watch (
                account TEXT NOT NULL REFERENCES brokerage_accounts(id) ON DELETE CASCADE,
                symbol TEXT NOT NULL, name TEXT NOT NULL, sector TEXT NOT NULL, PRIMARY KEY(account,symbol));
            CREATE TABLE IF NOT EXISTS brokerage_reference (
                account TEXT PRIMARY KEY REFERENCES brokerage_accounts(id) ON DELETE CASCADE,
                payload TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS research_portfolios (
                owner TEXT NOT NULL, account TEXT NOT NULL, id TEXT NOT NULL,
                name TEXT NOT NULL, stocks TEXT NOT NULL,
                PRIMARY KEY (owner, account, id)
            );
        """)

    def current(self, request):
        token = session_token(request)
        if not token:
            return None
        return self.db.execute(
            """SELECT u.id,u.username FROM sessions s JOIN users u ON s.user=u.id
            WHERE s.token=? AND s.expires>?""",
            (hashlib.sha256(token.encode()).digest(), int(time.time())),
        ).fetchone()

    def owned(self, user, account):
        row = self.db.execute("SELECT * FROM brokerage_accounts WHERE user=? AND id=?", (user, account)).fetchone()
        if row is None:
            raise HTTPException(404, "找不到该证券账户")
        return row

    def watchlist(self, account):
        stocks = self.db.execute(
            "SELECT symbol,name,sector FROM brokerage_watch WHERE account=? ORDER BY rowid", (account,)
        )
        return [dict(stock) for stock in stocks]

    def describe(self, row):
        return {k: row[k] for k in ("id", "name", "broker", "buy_bps", "sell_bps", "minimum")} | {
            "stocks": self.watchlist(row["id"]),
            "has_reference": self.db.execute(
                "SELECT 1 FROM brokerage_reference WHERE account=?", (row["id"],)
            ).fetchone() is not None
        }

    def portfolios(self, owner, account):
        rows = self.db.execute(
            "SELECT id,name,stocks FROM research_portfolios WHERE owner=? AND account=? ORDER BY rowid",
            (owner, account),
        ).fetchall()
        return [{"id": row["id"], "name": row["name"], "stocks": json.loads(row["stocks"])} for row in rows]

    def replace_portfolios(self, owner, account, groups):
        if not isinstance(groups, list) or len(groups) > 40:
            raise ValueError("自建组合列表无效或超过 40 个上限")
        cleaned = []
        seen_ids = set()
        for group in groups:
            if not isinstance(group, dict):
                raise ValueError("组合条目格式无效")
            gid = group.get("id")
            if not isinstance(gid, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,80}", gid) or gid in seen_ids:
                raise ValueError("组合 ID 无效或重复")
            seen_ids.add(gid)
            name = label(group.get("name"), 80, "组合名称")
            if not name:
                raise ValueError("组合名称不能为空")
            raw_stocks = group.get("stocks", [])
            if not isinstance(raw_stocks, list) or len(raw_stocks) > 50:
                raise ValueError("单个组合股票数需在 0–50 只之间")
            stocks, seen_symbols = [], set()
            for item in raw_stocks:
                if not isinstance(item, dict):
                    raise ValueError("组合内股票格式无效")
                try:
                    symbol = normalize(item.get("symbol"))
                except ValueError as exc:
                    raise ValueError("组合内包含无效股票代码") from exc
                if symbol in seen_symbols:
                    continue
                seen_symbols.add(symbol)
                sname = item.get("name") if isinstance(item.get("name"), str) else symbol
                sector = item.get("sector") if isinstance(item.get("sector"), str) else ""
                stocks.append({"symbol": symbol, "name": (sname or symbol)[:120], "sector": sector[:64]})
            cleaned.append({"id": gid, "name": name, "stocks": stocks})
        with self.db as db:
            db.execute("BEGIN IMMEDIATE")
            db.execute("DELETE FROM research_portfolios WHERE owner=? AND account=?", (owner, account))
            db.executemany(
                "INSERT INTO research_portfolios (owner,account,id,name,stocks) VALUES(?,?,?,?,?)",
                [(owner, account, item["id"], item["name"], json.dumps(item["stocks"], ensure_ascii=False)) for item in cleaned],
            )
        return cleaned

    def workspace(self, user):
        accounts = self.db.execute("SELECT * FROM brokerage_accounts WHERE user=? ORDER BY rowid", (user["id"],))
        return {"user": dict(user), "accounts": [self.describe(row) for row in accounts]}

    def start_session(self, request, response, user):
        token = secrets.token_urlsafe(32)
        now = int(time.time())
        with self.db:
            self.db.execute("DELETE FROM sessions WHERE expires<=?", (now,))
            self.db.execute(
                "INSERT INTO sessions VALUES(?,?,?)",
                (hashlib.sha256(token.encode()).digest(), user, now + SESSION_SECONDS),
            )
        response.set_cookie(
            COOKIE,
            token,
            httponly=True,
            samesite="strict",
            secure=request.url.scheme == "https",
            max_age=SESSION_SECONDS,
            path="/",
        )
        return token


def guard(request):
    origin = request.headers.get("origin")
    if origin and (not LOCAL_ORIGIN.fullmatch(origin) or origin != str(request.base_url).rstrip("/")):
        raise HTTPException(403, "请在本地工作台发起此操作")


def research_preferences(connection, expected=None):
    state = connection.app.state
    if expected is None:
        supplied = connection.headers.get("x-firewatch-client", "")
        expected = supplied if supplied.startswith("user:") or supplied == "local-workspace" else None
    user = state.identity.current(connection)
    if user is None:
        if expected not in (None, "local-workspace") or session_token(connection):
            raise HTTPException(401, "请重新登录")
        return state.local_research
    if expected and expected != "user:" + user["id"]:
        raise HTTPException(409, "登录用户已变化，请刷新工作台")
    return state.user_research(user["id"])


def require_user(request):
    guard(request)
    user = request.app.state.identity.current(request)
    if user is None:
        raise HTTPException(401, "请重新登录")
    expected = request.headers.get("x-firewatch-client")
    if expected and expected != "user:" + user["id"]:
        raise HTTPException(409, "登录用户已变化，请刷新工作台")
    return user


@router.get("/session", response_model=SessionWorkspaceResponse)
def session(request: Request, response: Response):
    response.headers["Cache-Control"] = "no-store"
    identity = request.app.state.identity
    user = identity.current(request)
    if user is None and session_token(request):
        response.delete_cookie(COOKIE, path="/", httponly=True, samesite="strict")
    return identity.workspace(user) if user else {"user": None, "accounts": []}


@router.get("/accounts/{account}/reference", response_model=dict[str, Any])
def account_reference(request: Request, response: Response, account: str):
    user = require_user(request)["id"]
    identity = request.app.state.identity
    identity.owned(user, account)
    row = identity.db.execute(
        "SELECT payload FROM brokerage_reference WHERE account=?", (account,)
    ).fetchone()
    if row is None:
        raise HTTPException(404, "该账户暂无导入快照")
    response.headers["Cache-Control"] = "no-store"
    return json.loads(row["payload"])


@router.post("/register", status_code=201, response_model=AuthSessionResponse)
@router.post("/login", response_model=AuthSessionResponse)
async def authenticate(request: Request, response: Response):
    guard(request)
    body = await body_for(request, "登录资料")
    username = label(body.get("username"), 48, "用户名")
    password = body.get("password")
    if not isinstance(password, str) or not 8 <= len(password) <= 128:
        raise HTTPException(422, "密码长度须为 8 至 128 个字符")
    identity = request.app.state.identity
    db = identity.db
    login = username.casefold()
    if request.url.path.endswith("/register"):
        broker = label(body.get("broker"), 64, "首个证券公司名称")
        name = label(body.get("name") or broker, 32, "账户名称")
        salt = secrets.token_bytes(16)
        digest = await run_in_threadpool(password_hash, password, salt)
        user = str(uuid4())
        try:
            with db:
                db.execute("INSERT INTO users VALUES(?,?,?,?,?)", (user, username, login, salt, digest))
                db.execute(
                    "INSERT INTO brokerage_accounts(id,user,name,broker) VALUES(?,?,?,?)",
                    (str(uuid4()), user, name, broker),
                )
        except sqlite3.IntegrityError as exc:
            raise HTTPException(409, "用户名已被使用") from exc
    else:
        row = db.execute("SELECT * FROM users WHERE login=?", (login,)).fetchone()
        digest = await run_in_threadpool(password_hash, password, row["salt"] if row else bytes(16))
        if (
            not row
            or not hmac.compare_digest(digest, row["password"])
            or not db.execute("SELECT 1 FROM users WHERE id=? AND password=?", (row["id"], digest)).fetchone()
        ):
            raise HTTPException(401, "用户名或密码错误")
        user = row["id"]
    token = identity.start_session(request, response, user)
    return {"ok": True, "session": token}


@router.put("/password", response_model=AuthSessionResponse)
async def change_password(request: Request, response: Response):
    identity = request.app.state.identity
    user = require_user(request)["id"]
    body = await body_for(request, "密码修改")
    previous, password = body.get("previous"), body.get("password")
    if not all(isinstance(item, str) and 8 <= len(item) <= 128 for item in (previous, password)):
        raise HTTPException(422, "密码长度须为 8 至 128 个字符")
    row = identity.db.execute("SELECT salt,password FROM users WHERE id=?", (user,)).fetchone()
    digest = await run_in_threadpool(password_hash, previous, row["salt"])
    if not hmac.compare_digest(digest, row["password"]):
        raise HTTPException(403, "当前密码错误")
    salt = secrets.token_bytes(16)
    new_hash = await run_in_threadpool(password_hash, password, salt)
    require_user(request)
    with identity.db as db:
        updated = db.execute(
            "UPDATE users SET salt=?,password=? WHERE id=? AND password=?", (salt, new_hash, user, digest)
        )
        if not updated.rowcount:
            raise HTTPException(409, "凭据已更新，请重新登录")
        db.execute("DELETE FROM sessions WHERE user=?", (user,))
    token = identity.start_session(request, response, user)
    return {"ok": True, "session": token}


@router.post("/logout", response_model=OkResponse)
async def logout(request: Request, response: Response):
    guard(request)
    if request.headers.get("x-firewatch-client") and request.app.state.identity.current(request):
        require_user(request)
    await body_for(request, "会话")
    token = session_token(request)
    with request.app.state.identity.db as db:
        db.execute("DELETE FROM sessions WHERE token=?", (hashlib.sha256(token.encode()).digest(),))
    response.delete_cookie(COOKIE, path="/", httponly=True, samesite="strict")
    return {"ok": True}


@router.post("/accounts", status_code=201, response_model=AccountDetailResponse)
@router.put("/accounts/{account}", response_model=AccountDetailResponse)
async def save_account(request: Request, account: str = ""):
    data = await body_for(request, "证券账户")
    def _fw_db_work():
        nonlocal account
        user = require_user(request)["id"]
        name = label(data.get("name"), 32, "账户名称")
        broker = label(data.get("broker"), 64, "证券公司名称")
        identity = request.app.state.identity
        try:
            with identity.db as db:
                if request.method == "PUT":
                    identity.owned(user, account)
                    db.execute(
                        "UPDATE brokerage_accounts SET name=?,broker=? WHERE user=? AND id=?",
                        (name, broker, user, account),
                    )
                else:
                    account = str(uuid4())
                    db.execute(
                        "INSERT INTO brokerage_accounts(id,user,name,broker) VALUES(?,?,?,?)",
                        (account, user, name, broker),
                    )
        except sqlite3.IntegrityError as exc:
            raise HTTPException(409, "此账户名称已存在") from exc
        return identity.describe(identity.owned(user, account))
    return await run_in_threadpool(_fw_db_work)


@router.put("/accounts/{account}/fees", response_model=AccountDetailResponse)
async def fees(request: Request, account: str):
    data = await body_for(request, "费率")
    def _fw_db_work():
        user = require_user(request)["id"]
        identity = request.app.state.identity
        identity.owned(user, account)
        for key, limit in (("buy_bps", 10000), ("sell_bps", 10000), ("minimum", 100000000)):
            value = data.get(key)
            if (
                type(value) not in (float, int)
                or not 0 <= value <= limit
                or (key == "minimum" and type(value) is not int)
                or Decimal(str(value)).as_tuple().exponent < -2
            ):
                raise HTTPException(422, "手续费率或最低费用超出范围")
        with identity.db as db:
            db.execute(
                "UPDATE brokerage_accounts SET buy_bps=?,sell_bps=?,minimum=? WHERE id=? AND user=?",
                (data["buy_bps"], data["sell_bps"], data["minimum"], account, user),
            )
        return identity.describe(identity.owned(user, account))
    return await run_in_threadpool(_fw_db_work)


@router.put("/accounts/{account}/watch/{ticker}", response_model=AccountDetailResponse)
@router.delete("/accounts/{account}/watch/{ticker}", response_model=AccountDetailResponse)
async def watch(request: Request, account: str, ticker: str):
    data = await body_for(request, "自选")
    def _fw_db_work():
        user = require_user(request)["id"]
        identity = request.app.state.identity
        row = identity.owned(user, account)
        try:
            symbol = normalize(ticker)
        except ValueError as exc:
            raise HTTPException(422, "无效的股票代码") from exc
        with identity.db as db:
            db.execute("BEGIN IMMEDIATE")
            if request.method == "DELETE":
                db.execute("DELETE FROM brokerage_watch WHERE account=? AND symbol=?", (account, symbol))
            else:
                name = label(data.get("name") or symbol, 120, "股票名称")
                sector = data.get("sector", "")
                if not isinstance(sector, str) or len(sector) > 64:
                    raise HTTPException(422, "板块名称过长")
                count = db.execute(
                    "SELECT count(*) FROM brokerage_watch WHERE account=? AND symbol<>?", (account, symbol)
                ).fetchone()[0]
                if count >= WATCHLIST_LIMIT:
                    raise HTTPException(409, f"每个账户最多保存 {WATCHLIST_LIMIT} 只自选股")
                db.execute(
                    """INSERT INTO brokerage_watch VALUES(?,?,?,?) ON CONFLICT(account,symbol)
                    DO UPDATE SET name=excluded.name,sector=excluded.sector""",
                    (account, symbol, name, sector),
                )
        return identity.describe(row)
    return await run_in_threadpool(_fw_db_work)


def _portfolio_owner(request: Request):
    guard(request)
    user = request.app.state.identity.current(request)
    if user is None and session_token(request):
        raise HTTPException(401, "请重新登录")
    return f"user:{user['id']}" if user else "local-workspace"


def _portfolio_account(value):
    if not isinstance(value, str) or not 1 <= len(value) <= 80:
        raise HTTPException(422, "证券账户标识无效")
    return value


@router.get("/portfolios", response_model=PortfoliosResponse)
def get_research_portfolios(request: Request, account: str = ""):
    owner = _portfolio_owner(request)
    identity = request.app.state.identity
    return {"portfolios": identity.portfolios(owner, _portfolio_account(account))}


@router.put("/portfolios", response_model=PortfoliosResponse)
async def put_research_portfolios(request: Request):
    owner = _portfolio_owner(request)
    data = await body_for(request, "自建组合", max_bytes=200000)
    identity = request.app.state.identity
    try:
        groups = identity.replace_portfolios(owner, _portfolio_account(data.get("account")), data.get("portfolios"))
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    return {"portfolios": groups}
