"""SQLite history and an exchange-calendar clock for market observation reports."""

import json
from datetime import date, datetime, time, timedelta
from html import unescape
import re
from time import monotonic

import httpx
from fastapi import HTTPException

from firewatch_sources import CN, MARKET_TIMEZONES

CALENDAR_URL = "https://www.sse.com.cn/disclosure/dealinstruc/closed/"
DEFAULT_TIMES = {"pre": "08:45", "post": "16:30"}
OPEN = time(9, 15)
CLOSE = time(15)
PAGE = 20
HOLIDAYS = ("元旦", "春节", "清明节", "劳动节", "端午节", "中秋节", "国庆节")


def days_between(first, last):
    return {first + timedelta(days=offset) for offset in range((last - first).days + 1)}


# SSE notices 2024 No. 38 and 2025 No. 45.
EXCHANGE_HOLIDAYS = {
    2025: [((1, 1), (1, 1)), ((1, 28), (2, 4)), ((4, 4), (4, 6)), ((5, 1), (5, 5)),
           ((5, 31), (6, 2)), ((10, 1), (10, 8))],
    2026: [((1, 1), (1, 3)), ((2, 15), (2, 23)), ((4, 4), (4, 6)), ((5, 1), (5, 5)),
           ((6, 19), (6, 21)), ((9, 25), (9, 27)), ((10, 1), (10, 7))],
}


def parse_calendar(html):
    table = re.search(r"<strong[^>]*>\s*(20\d{2})年休市安排\s*</strong>.*?<table\b[^>]*>(.*?)</table>",
                      html, re.S)
    if not table:
        return None
    year = int(table[1])
    labels, holidays = set(), set()
    day = r"(\d{1,2})月(\d{1,2})日(?:（[^）]*）)?"
    for row in re.findall(r"<tr\b[^>]*>(.*?)</tr>", table[2], re.S):
        fields = [unescape(re.sub(r"<[^>]+>", "", cell)).strip()
                  for cell in re.findall(r"<td\b[^>]*>(.*?)</td>", row, re.S)]
        if len(fields) != 2:
            continue
        label, text = fields
        found = {holiday for holiday in HOLIDAYS if holiday in label}
        if not found:
            continue
        periods = re.findall(day + r"(?:\s*(?:至|—|－|-)\s*" + day + r")?\s*休市", text)
        if not periods:
            return None
        labels.update(found)
        for m1, d1, m2, d2 in periods:
            first = date(year, int(m1), int(d1))
            last = date(year, int(m2), int(d2)) if m2 else first
            if first > last or (last - first).days > 14:
                return None
            holidays.update(days_between(first, last))
    return (year, holidays) if labels == set(HOLIDAYS) else None


class TradingCalendar:
    def __init__(self, client):
        self.client = client
        self.years = {year: set().union(*(days_between(date(year, *first), date(year, *last))
                                         for first, last in ranges))
                      for year, ranges in EXCHANGE_HOLIDAYS.items()}
        self.checked = float("-inf")

    async def refresh(self):
        if monotonic() - self.checked < 3600:
            return
        self.checked = monotonic()
        try:
            response = await self.client.get(CALENDAR_URL)
            response.raise_for_status()
            parsed = parse_calendar(response.text)
            if parsed:
                self.years[parsed[0]] = parsed[1]
        except (httpx.HTTPError, ValueError):
            pass

    def is_open(self, day):
        return day.year in self.years and day.weekday() < 5 and day not in self.years[day.year]

    def upcoming(self, after, clock, inclusive=False):
        after = after.astimezone(CN)
        for offset in range(15):
            day = after.date() + timedelta(days=offset)
            if day.year not in self.years:
                return None
            due = datetime.combine(day, clock, CN)
            if self.is_open(day) and (due > after or inclusive and due == after):
                return due
        return None


def read_times(payload):
    clocks = {}
    for kind in DEFAULT_TIMES:
        raw = payload.get(kind)
        if not isinstance(raw, str) or not re.fullmatch(r"(?:[01]\d|2[0-3]):[0-5]\d", raw):
            raise ValueError("请输入有效的盘前与盘后时间")
        clocks[kind] = time.fromisoformat(raw)
    if not (clocks["pre"] < OPEN and clocks["post"] > CLOSE):
        raise ValueError("盘前须早于 09:15，盘后须晚于 15:00（上海时间）")
    return {key: value.isoformat(timespec="minutes") for key, value in clocks.items()}


class StationHistory:
    def __init__(self, db, calendar):
        self.db = db
        self.calendar = calendar
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS station_schedules (
                client TEXT NOT NULL, account TEXT NOT NULL, enabled INTEGER NOT NULL,
                scope TEXT NOT NULL, times TEXT NOT NULL, PRIMARY KEY (client, account)
            );
            CREATE TABLE IF NOT EXISTS station_reports (
                id INTEGER PRIMARY KEY AUTOINCREMENT, client TEXT NOT NULL, account TEXT NOT NULL,
                kind TEXT NOT NULL, session_day TEXT, origin TEXT NOT NULL, created_at TEXT NOT NULL, report TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS station_owner_history ON station_reports(client,account,id DESC);
            CREATE INDEX IF NOT EXISTS station_report_day ON station_reports(client,account,session_day,kind,id DESC);
            CREATE TABLE IF NOT EXISTS station_deleted (
                client TEXT NOT NULL, account TEXT NOT NULL, PRIMARY KEY(client, account)
            );
            CREATE TABLE IF NOT EXISTS station_runs (
                client TEXT NOT NULL, account TEXT NOT NULL, session_day TEXT NOT NULL, kind TEXT NOT NULL,
                status TEXT NOT NULL, attempt INTEGER NOT NULL, retry_at INTEGER NOT NULL,
                PRIMARY KEY(client,account,session_day,kind),
                FOREIGN KEY(client,account) REFERENCES station_schedules ON DELETE CASCADE
            );
        """)

    def schedule(self, client, account, at):
        local = at.astimezone(CN)
        row = self.db.execute("SELECT enabled,scope,times FROM station_schedules WHERE client=? AND account=?",
                              (client, account)).fetchone()
        enabled = bool(row["enabled"]) if row else False
        times = json.loads(row["times"]) if row else DEFAULT_TIMES
        next_at = {}
        for key, clock in times.items():
            due = self.calendar.upcoming(at, time.fromisoformat(clock)) if enabled else None
            next_at[key] = due.isoformat(timespec="minutes") if due else None
        attempts = self.db.execute("SELECT kind,status FROM station_runs WHERE client=? AND account=? AND session_day=?",
                                   (client, account, local.date().isoformat())).fetchall()
        today = {item["kind"]: item["status"] for item in attempts}
        if enabled and local.time() >= OPEN and self.calendar.is_open(local.date()) and today.get("pre") != "done":
            today["pre"] = "missed"
        return {"enabled": enabled, "times": times, "scope": json.loads(row["scope"]) if row else None,
                "next_at": next_at, "today": today,
                "calendar_years": sorted(self.calendar.years), "calendar_url": CALENDAR_URL}

    def save_schedule(self, client, account, enabled, scope, times):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            self._check_owner(client, account)
            self.db.execute("""INSERT INTO station_schedules VALUES(?,?,?,?,?)
                ON CONFLICT(client,account) DO UPDATE SET enabled=excluded.enabled,scope=excluded.scope,times=excluded.times""",
                            (client, account, enabled, json.dumps(scope), json.dumps(times)))

    def sync_scope(self, client, account, watch, daily):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            row = self.db.execute("SELECT scope FROM station_schedules WHERE client=? AND account=?", (client, account)).fetchone()
            if row:
                scope = {**json.loads(row["scope"]), "watch": watch, "daily": daily}
                self.db.execute("UPDATE station_schedules SET scope=? WHERE client=? AND account=?",
                                (json.dumps(scope), client, account))

    def has_schedule(self):
        return self.db.execute("SELECT 1 FROM station_schedules WHERE enabled=1 LIMIT 1").fetchone() is not None

    def list_reports(self, client, account, before, market=None):
        rows = self.db.execute("""SELECT id,kind,session_day,origin,created_at FROM station_reports
            WHERE client=? AND account=? AND (? IS NULL OR id<?)
            AND (? IS NULL OR coalesce(json_extract(report,'$.market'),'CN')=?) ORDER BY id DESC LIMIT ?""",
                               (client, account, before, before, market, market, PAGE + 1)).fetchall()
        return {"reports": [dict(row) for row in rows[:PAGE]], "before": rows[PAGE - 1]["id"] if len(rows) > PAGE else None}

    def report(self, client, account, report_id):
        row = self.db.execute("SELECT report FROM station_reports WHERE client=? AND account=? AND id=?",
                              (client, account, report_id)).fetchone()
        return {"id": report_id, **json.loads(row["report"])} if row else None

    def _insert_report(self, client, account, report):
        return self.db.execute("INSERT INTO station_reports(client,account,kind,session_day,origin,created_at,report) "
                               "VALUES(?,?,?,?,?,?,?)",
                               (client, account, report["kind"], report["session_day"], report["origin"], report["generated_at"],
                                json.dumps(report, ensure_ascii=False))).lastrowid

    def save_report(self, client, account, report):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            self._check_owner(client, account)
            return self._insert_report(client, account, report)

    def _check_owner(self, client, account):
        if self.db.execute("SELECT 1 FROM station_deleted WHERE client=? AND account=?", (client, account)).fetchone():
            raise HTTPException(404, "此账户已删除")

    def delete_account(self, client, account):
        self.db.execute("INSERT OR IGNORE INTO station_deleted VALUES(?,?)", (client, account))
        self.db.execute("DELETE FROM station_schedules WHERE client=? AND account=?", (client, account))
        self.db.execute("DELETE FROM station_reports WHERE client=? AND account=?", (client, account))

    def pre_plan(self, client, account, day, market="CN"):
        if not day:
            return None
        opening = {"CN": OPEN, "HK": time(9, 30), "US": time(9, 30)}.get(market, time(9))
        cutoff = datetime.combine(date.fromisoformat(day), opening, MARKET_TIMEZONES[market]).astimezone(CN).isoformat(timespec="seconds")
        row = self.db.execute("""SELECT id,report FROM station_reports WHERE client=? AND account=? AND kind='pre'
            AND session_day=? AND created_at<? AND coalesce(json_extract(report,'$.market'),'CN')=?
            ORDER BY id DESC LIMIT 1""", (client, account, day, cutoff, market)).fetchone()
        return {"id": row["id"], **json.loads(row["report"])} if row else None

    def claim(self, at):
        local = at.astimezone(CN)
        if not self.calendar.is_open(local.date()):
            return None
        day, stamp = local.date().isoformat(), int(at.timestamp())
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            rows = self.db.execute("SELECT * FROM station_schedules WHERE enabled=1 ORDER BY client,account").fetchall()
            for row in rows:
                scope = json.loads(row["scope"])
                if not scope["daily"]:
                    continue
                for kind, clock in json.loads(row["times"]).items():
                    if local.time() < time.fromisoformat(clock) or kind == "pre" and local.time() >= OPEN:
                        continue
                    keys = (row["client"], row["account"], day, kind)
                    self.db.execute("INSERT OR IGNORE INTO station_runs VALUES(?,?,?,?,'waiting',0,0)", keys)
                    changed = self.db.execute("""UPDATE station_runs SET status='running',attempt=attempt+1,retry_at=?
                        WHERE client=? AND account=? AND session_day=? AND kind=? AND status!='done' AND retry_at<=?""",
                                              (stamp + 120, *keys, stamp))
                    if changed.rowcount:
                        attempt = self.db.execute("""SELECT attempt FROM station_runs
                            WHERE client=? AND account=? AND session_day=? AND kind=?""", keys).fetchone()["attempt"]
                        return keys, attempt, scope
        return None

    def finish(self, keys, attempt, at, report=None):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            owner = self.db.execute("SELECT enabled FROM station_schedules WHERE client=? AND account=?", keys[:2]).fetchone()
            if not owner:
                return
            before_open = at.astimezone(CN).time() < OPEN
            publish = report is not None and bool(owner["enabled"]) and (keys[-1] == "post" or before_open)
            changed = self.db.execute("""UPDATE station_runs SET status=?,retry_at=? WHERE client=? AND account=?
                AND session_day=? AND kind=? AND status='running' AND attempt=?""",
                                      ("done" if publish else "waiting", int(at.timestamp()) + 90, *keys, attempt))
            if changed.rowcount and publish:
                self._insert_report(*keys[:2], report)
