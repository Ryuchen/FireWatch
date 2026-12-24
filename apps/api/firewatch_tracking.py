"""Persistent, account-scoped follow-up runs of a saved Firewatcher stock pool."""

import asyncio
import json
import logging
import re
import sqlite3
from dataclasses import asdict, dataclass
from datetime import date, datetime, time, timedelta
from uuid import UUID, uuid4

from fastapi import APIRouter, HTTPException, Request

from firewatch_accounts import account_exists
from firewatch_chat import evidence_sources
from firewatch_schemas import (OkResponse, RunHistoryResponse, RunResultResponse, TrackingTaskResponse)
from firewatch_http import LOCAL_ORIGIN, body_for
from firewatch_plan import apply_depth, parse_plan
from firewatch_screening import SCREENING_ID, screening_report, screening_snapshot
from firewatch_skills import BY_ID, resolve_skill
from firewatch_sources import CN, DataSources, cnkey, normalize
from starlette.concurrency import run_in_threadpool
from firewatch_sqlite import SharedConnection

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api/tracking")
PAGE = 15
RUN_FIELDS = "id, trigger, status, due_at, started_at, finished_at, trading_date, error, payload IS NOT NULL AS has_result"


def epoch_now():
    return int(datetime.now(CN).timestamp())


def next_run(schedule, after):
    now = datetime.fromtimestamp(after, CN)
    clock = time.fromisoformat(schedule["time"])
    allowed = range(5) if schedule["frequency"] == "weekdays" else (schedule["weekday"],)
    for offset in range(8):
        day = now.date() + timedelta(days=offset)
        stamp = datetime.combine(day, clock, CN)
        if day.weekday() in allowed and stamp > now:
            return int(stamp.timestamp())
    raise ValueError("无法计算下一次运行时间")


def read_schedule(body):
    frequency = body.get("frequency")
    clock = body.get("time")
    weekday = body.get("weekday")
    if not isinstance(clock, str) or not re.fullmatch(r"(?:[01][0-9]|2[0-3]):[0-5][0-9]", clock):
        raise ValueError("请选择有效的运行时间")
    if frequency not in ("weekdays", "weekly"):
        raise ValueError("请选择工作日或每周运行")
    if frequency == "weekly" and (type(weekday) is not int or not 0 <= weekday <= 4):
        raise ValueError("请选择每周运行的星期")
    return {"frequency": frequency, "time": clock, "weekday": weekday if frequency == "weekly" else None}


def read_config(body):
    question = body.get("question")
    raw = body.get("symbols")
    skill = BY_ID[SCREENING_ID]
    if body.get("skill_version") != skill.version:
        raise ValueError("原研究技能版本目前不可用")
    if not isinstance(question, str) or not 1 <= len(question.strip()) <= 4000:
        raise ValueError("原研究问题缺失")
    found, question = resolve_skill(question, SCREENING_ID)
    if found.id != SCREENING_ID:
        raise ValueError("跟踪需要完整 A 股选股结果")
    if not isinstance(raw, list) or not 1 <= len(raw) <= skill.max_symbols:
        raise ValueError("原股票池须包含 1 至 20 只 A 股")
    symbols = [normalize(item) for item in raw]
    if not all(cnkey(symbol) for symbol in symbols) or len(set(symbols)) != len(symbols):
        raise ValueError("原股票池须包含互不重复的 A 股代码")
    plan = parse_plan(body.get("plan"))
    channels = apply_depth(DataSources.parse(body.get("sources")), plan)
    if not channels.daily:
        raise ValueError("跟踪需要日 K 线数据通道")
    last_date = body.get("trading_date")
    if not isinstance(last_date, str) or len(last_date) != 10:
        raise ValueError("原研究缺少有效交易日")
    last_date = date.fromisoformat(last_date).isoformat()
    if last_date > datetime.now(CN).date().isoformat():
        raise ValueError("原研究交易日晚于今天")
    title = " ".join(question.split())[:64]
    return {"question": question, "symbols": symbols, "skill_version": skill.version, "plan": plan,
            "sources": asdict(skill.read_sources(channels))}, title, last_date


def iso(stamp):
    return datetime.fromtimestamp(stamp, CN).isoformat(timespec="seconds") if stamp is not None else None


def public_run(row):
    record = dict(row)
    for field in ("due_at", "started_at", "finished_at"):
        record[field] = iso(record[field])
    record["has_result"] = bool(record["has_result"])
    return record


class TrackingStore:
    def __init__(self, path):
        self.db = SharedConnection(path)
        self.db.executescript("""
            PRAGMA foreign_keys = ON;
            PRAGMA journal_mode = WAL;
            CREATE TABLE IF NOT EXISTS tracking_tasks (
                id TEXT PRIMARY KEY, client TEXT NOT NULL, account TEXT NOT NULL, title TEXT NOT NULL,
                config TEXT NOT NULL, schedule TEXT NOT NULL, enabled INTEGER NOT NULL DEFAULT 1,
                next_at INTEGER NOT NULL, last_date TEXT NOT NULL, created_at INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS tracking_owner ON tracking_tasks(client, account);
            CREATE TABLE IF NOT EXISTS tracking_runs (
                id INTEGER PRIMARY KEY AUTOINCREMENT, task TEXT NOT NULL REFERENCES tracking_tasks(id) ON DELETE CASCADE,
                trigger TEXT NOT NULL, status TEXT NOT NULL, due_at INTEGER NOT NULL, started_at INTEGER,
                finished_at INTEGER, lease_until INTEGER, trading_date TEXT, error TEXT, payload TEXT
            );
            CREATE INDEX IF NOT EXISTS tracking_history ON tracking_runs(task, id DESC);
            CREATE UNIQUE INDEX IF NOT EXISTS tracking_one_run ON tracking_runs(task)
                WHERE status IN ('queued', 'running');
        """)

    def close(self):
        self.db.close()

    def _own(self, client, account, task):
        row = self.db.execute("SELECT * FROM tracking_tasks WHERE client=? AND account=? AND id=?",
                              (client, account, task)).fetchone()
        if row is None:
            raise HTTPException(404, "未找到该账户下的跟踪任务")
        return row

    def _public(self, row):
        last = self.db.execute(f"SELECT {RUN_FIELDS} FROM tracking_runs WHERE task=? ORDER BY id DESC LIMIT 1",
                               (row["id"],)).fetchone()
        return {"id": row["id"], "title": row["title"], "schedule": json.loads(row["schedule"]),
                "enabled": bool(row["enabled"]), "next_at": iso(row["next_at"]) if row["enabled"] else None,
                **json.loads(row["config"]), "last_run": public_run(last) if last else None}

    def list(self, client, account):
        rows = self.db.execute("SELECT * FROM tracking_tasks WHERE client=? AND account=? ORDER BY created_at DESC, rowid DESC",
                               (client, account)).fetchall()
        return [self._public(row) for row in rows]

    def create(self, client, account, body, now):
        config, title, last_date = read_config(body)
        schedule = read_schedule(body)
        task = body.get("request_id") or str(uuid4())
        if not isinstance(task, str) or str(UUID(task, version=4)) != task:
            raise ValueError("跟踪请求标识无效")
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            self.db.execute("""INSERT OR IGNORE INTO tracking_tasks
                (id,client,account,title,config,schedule,next_at,last_date,created_at) VALUES (?,?,?,?,?,?,?,?,?)""",
                            (task, client, account, title, json.dumps(config), json.dumps(schedule),
                             next_run(schedule, now), last_date, now))
        return self._public(self._own(client, account, task))

    def update(self, client, account, task, body, now):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            row = self._own(client, account, task)
            schedule = read_schedule(body) if "frequency" in body else json.loads(row["schedule"])
            enabled = body.get("enabled", bool(row["enabled"]))
            if type(enabled) is not bool:
                raise ValueError("任务状态必须为开启或暂停")
            self.db.execute("UPDATE tracking_tasks SET enabled=?,schedule=?,next_at=? WHERE id=?",
                            (enabled, json.dumps(schedule), next_run(schedule, now), task))
        return self._public(self._own(client, account, task))

    def enqueue(self, client, account, task, now):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            self._own(client, account, task)
            active = self.db.execute("SELECT id FROM tracking_runs WHERE task=? AND status IN ('queued','running')",
                                     (task,)).fetchone()
            if active:
                raise HTTPException(409, "该任务已有一次运行正在排队或取数")
            self.db.execute("INSERT INTO tracking_runs(task,trigger,status,due_at) VALUES (?, 'manual', 'queued', ?)",
                            (task, now))
        return self._public(self._own(client, account, task))

    def history(self, client, account, task, before):
        self._own(client, account, task)
        where = "" if before is None else "AND id < ?"
        args = (task,) if before is None else (task, before)
        rows = self.db.execute(f"SELECT {RUN_FIELDS} FROM tracking_runs WHERE task=? {where} ORDER BY id DESC LIMIT {PAGE + 1}",
                               args).fetchall()
        return {"runs": [public_run(row) for row in rows[:PAGE]], "before": rows[PAGE - 1]["id"] if len(rows) > PAGE else None}

    def result(self, client, account, task, run):
        job = self._own(client, account, task)
        row = self.db.execute(f"SELECT {RUN_FIELDS}, payload FROM tracking_runs WHERE task=? AND id=?", (task, run)).fetchone()
        if row is None:
            raise HTTPException(404, "未找到该次跟踪运行")
        meta = public_run({key: row[key] for key in row.keys() if key != "payload"})
        return {"task": self._public(job), "run": meta, "result": json.loads(row["payload"]) if row["payload"] else None}

    def delete_account(self, client, account):
        with self.db:
            self.db.execute("DELETE FROM tracking_tasks WHERE client=? AND account=?", (client, account))

    def claim(self, now):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            self.db.execute("""UPDATE tracking_runs SET status='interrupted',finished_at=?,error='后端曾中断，可立即重跑。'
                WHERE status='running' AND lease_until<=?""", (now, now))
            queued = self.db.execute("SELECT id,task FROM tracking_runs WHERE status='queued' ORDER BY id LIMIT 1").fetchone()
            if queued:
                run, task = queued
                self.db.execute("UPDATE tracking_runs SET status='running',started_at=?,lease_until=? WHERE id=?",
                                (now, now + 120, run))
                job = self.db.execute("SELECT * FROM tracking_tasks WHERE id=?", (task,)).fetchone()
            else:
                job = self.db.execute("""SELECT * FROM tracking_tasks WHERE enabled=1 AND next_at<=? AND NOT EXISTS (
                    SELECT 1 FROM tracking_runs WHERE task=tracking_tasks.id AND status IN ('queued','running'))
                    ORDER BY next_at LIMIT 1""", (now,)).fetchone()
                if not job:
                    return None
                run = self.db.execute("""INSERT INTO tracking_runs(task,trigger,status,due_at,started_at,lease_until)
                    VALUES (?,'scheduled','running',?,?,?)""", (job["id"], job["next_at"], now, now + 120)).lastrowid
                self.db.execute("UPDATE tracking_tasks SET next_at=? WHERE id=?",
                                (next_run(json.loads(job["schedule"]), now), job["id"]))
            return run, job

    def finish(self, run, job, status, now, *, result=None, error=None):
        trading_date = result["artifact"]["trading_date"] if result else None
        with self.db:
            changed = self.db.execute("""UPDATE tracking_runs SET status=?,finished_at=?,trading_date=?,error=?,payload=?
                WHERE id=? AND status='running'""",
                                      (status, now, trading_date, error, json.dumps(result, ensure_ascii=False) if result else None, run))
            if changed.rowcount and trading_date and status in ("done", "partial"):
                self.db.execute("UPDATE tracking_tasks SET last_date=MAX(last_date,?) WHERE id=?", (trading_date, job["id"]))


class TrackingWorker:
    def __init__(self, store, research, client):
        self.store = store
        self.research = research
        self.client = client
        self.wake = asyncio.Event()

    async def execute(self, job):
        config = json.loads(job["config"])
        skill = BY_ID[SCREENING_ID]
        if config["skill_version"] != skill.version:
            return "failed", None, "原研究技能版本目前不可用"
        plan = parse_plan(config.get("plan"))
        channels = apply_depth(DataSources.parse(config["sources"]), plan)
        cutoff = datetime.now(CN)
        evidence = await self.research.evidence(self.client, config["symbols"], channels)
        scope = "跟踪原股票池"
        artifact = screening_snapshot(evidence, scope, cutoff, plan=plan)
        result = {"artifact": artifact, "skill": skill.title(), "scope": scope,
                  "records": evidence_sources(evidence, channels, benchmark=True),
                  "report": screening_report(evidence, scope, config["question"], cutoff, snapshot=artifact)}
        if not artifact["trading_date"]:
            return "failed", result, "本次未取得日 K 线"
        if artifact["trading_date"] <= job["last_date"]:
            return "stale", result, "最近可核验日线与已记录日线相同或更早"
        return ("done" if artifact["eligible"] == artifact["total"] else "partial"), result, None

    async def run(self):
        while True:
            self.wake.clear()
            try:
                claimed = self.store.claim(epoch_now())
            except sqlite3.Error:
                logger.exception("Could not claim a FireWatch tracking run")
                claimed = None
            if claimed is None:
                try:
                    await asyncio.wait_for(self.wake.wait(), 10)
                except TimeoutError:
                    pass
                continue
            run, job = claimed
            try:
                status, result, error = await asyncio.wait_for(self.execute(job), 45)
            except asyncio.CancelledError:
                self.store.finish(run, job, "interrupted", epoch_now(), error="后端已停止，可立即重跑。")
                raise
            except Exception:
                logger.exception("FireWatch tracking run failed")
                status, result, error = "failed", None, "运行未完成，可立即重跑。"
            try:
                self.store.finish(run, job, status, epoch_now(), result=result, error=error)
            except sqlite3.Error:
                logger.exception("Could not save a FireWatch tracking result")


def delete_tracking_tasks(db, client, account):
    return db.execute("DELETE FROM tracking_tasks WHERE client=? AND account=?", (client, account))


def local_client(request, account, feature):
    origin = request.headers.get("origin")
    if origin and not LOCAL_ORIGIN.fullmatch(origin):
        raise HTTPException(403, f"仅接受本地工作台的{feature}请求")
    client = request.headers.get("x-firewatch-client", "")
    identity = request.app.state.identity
    user = identity.current(request)
    registered_account = account_exists(identity.db, account)
    if user or client.startswith("user:") or registered_account:
        if not user:
            raise HTTPException(401, "请重新登录")
        if client and client != "user:" + user["id"]:
            raise HTTPException(409, "登录用户已变化，请刷新工作台")
        identity.owned(user["id"], account)
        return "user:" + user["id"]
    try:
        if str(UUID(client, version=4)) != client or not 1 <= len(account) <= 100:
            raise ValueError()
    except ValueError as exc:
        raise HTTPException(400, f"{feature}空间标识无效") from exc
    return client


@dataclass(frozen=True)
class AccountContext:
    """Immutable resolved owner context for one account-scoped request."""

    client: str
    account: str
    feature: str


def account_context(request, account, feature):
    """Resolve the owner once via local_client and expose it as a frozen context."""
    return AccountContext(client=local_client(request, account, feature), account=account, feature=feature)


def tracker(request, account):
    """Deprecated compatibility shim; prefer account_context(request, account, "跟踪")."""
    return request.app.state.tracking, local_client(request, account, "跟踪")


@router.get("/tasks", response_model=list[TrackingTaskResponse])
def list_tasks(request: Request, account: str):
    ctx = account_context(request, account, "跟踪")
    return request.app.state.tracking.store.list(ctx.client, account)


@router.post("/tasks", status_code=201, response_model=TrackingTaskResponse)
async def create_task(request: Request, account: str):
    body = await body_for(request, "跟踪设置")
    def _fw_db_work():
        ctx = account_context(request, account, "跟踪")
        try:
            return request.app.state.tracking.store.create(ctx.client, account, body, epoch_now())
        except (ValueError, TypeError) as exc:
            raise HTTPException(422, str(exc)) from exc
    return await run_in_threadpool(_fw_db_work)


@router.patch("/tasks/{task}", response_model=TrackingTaskResponse)
async def update_task(request: Request, account: str, task: str):
    body = await body_for(request, "跟踪设置")
    def _fw_db_work():
        ctx = account_context(request, account, "跟踪")
        try:
            return request.app.state.tracking.store.update(ctx.client, account, task, body, epoch_now())
        except ValueError as exc:
            raise HTTPException(422, str(exc)) from exc
    return await run_in_threadpool(_fw_db_work)


@router.post("/tasks/{task}/runs", status_code=202, response_model=TrackingTaskResponse)
async def run_task(request: Request, account: str, task: str):
    await body_for(request, "跟踪设置")
    def _fw_db_work():
        ctx = account_context(request, account, "跟踪")
        job = request.app.state.tracking.store.enqueue(ctx.client, account, task, epoch_now())
        request.app.state.tracking.wake.set()
        return job
    return await run_in_threadpool(_fw_db_work)


@router.get("/tasks/{task}/runs", response_model=RunHistoryResponse)
def task_runs(request: Request, account: str, task: str, before: int | None = None):
    ctx = account_context(request, account, "跟踪")
    return request.app.state.tracking.store.history(ctx.client, account, task, before)


@router.get("/tasks/{task}/runs/{run}", response_model=RunResultResponse)
def run_result(request: Request, account: str, task: str, run: int):
    ctx = account_context(request, account, "跟踪")
    return request.app.state.tracking.store.result(ctx.client, account, task, run)


@router.delete("/tasks", response_model=OkResponse)
async def remove_account_tasks(request: Request, account: str):
    await body_for(request, "跟踪设置")
    def _fw_db_work():
        ctx = account_context(request, account, "跟踪")
        request.app.state.tracking.store.delete_account(ctx.client, account)
        return {"ok": True}
    return await run_in_threadpool(_fw_db_work)
