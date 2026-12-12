"""Local bar warehouse: history that survives a source outage, plus coverage and feed health.

Daily bars are keyed by symbol, adjustment basis and session. Quotes and issuer
figures use separate, display-only snapshots. Week and month candles derive from daily bars.
"""

import asyncio
import json
import logging
import sqlite3
from datetime import date, datetime, timedelta
from time import sleep

from firewatch_breaker import CircuitOpenError
from firewatch_chat import closing_time
from firewatch_data import PROVIDERS, chain_for
from firewatch_market import rollup
from firewatch_sources import CN, cnkey, exchange_timezone, normalize

SCHEMA = """
CREATE TABLE IF NOT EXISTS market_snapshots (
  symbol TEXT NOT NULL, kind TEXT NOT NULL, payload TEXT NOT NULL, saved_at TEXT NOT NULL,
  PRIMARY KEY (symbol, kind)
);
CREATE TABLE IF NOT EXISTS bars (
  symbol TEXT NOT NULL, basis TEXT NOT NULL, ts TEXT NOT NULL,
  open REAL NOT NULL, high REAL NOT NULL, low REAL NOT NULL, close REAL NOT NULL,
  volume REAL NOT NULL, amount REAL, provider TEXT NOT NULL,
  PRIMARY KEY (symbol, basis, ts)
);
CREATE TABLE IF NOT EXISTS bar_coverage (
  symbol TEXT NOT NULL, basis TEXT NOT NULL, first_ts TEXT, last_ts TEXT,
  rows INTEGER NOT NULL, provider TEXT, synced_at TEXT,
  PRIMARY KEY (symbol, basis)
);
CREATE TABLE IF NOT EXISTS adj_factors (
  symbol TEXT NOT NULL, ts TEXT NOT NULL, factor REAL NOT NULL, provider TEXT,
  PRIMARY KEY (symbol, ts)
);
CREATE TABLE IF NOT EXISTS feed_health (
  provider TEXT PRIMARY KEY, ok INTEGER NOT NULL, errors INTEGER NOT NULL DEFAULT 0,
  last_ok TEXT, last_error TEXT
);
CREATE TABLE IF NOT EXISTS feed_agreement (
  symbol TEXT PRIMARY KEY, primary_provider TEXT, secondary_provider TEXT,
  diff_pct REAL, state TEXT NOT NULL, checked_at TEXT NOT NULL
);
"""

# Only long missing runs are queued for warehouse backfill.
GAP_DAYS = 5


class WarehouseStore:
    def __init__(self, path, *, calendar=None):
        self.calendar = calendar
        self.db = sqlite3.connect(path, check_same_thread=False)
        if path != ":memory:":
            self.db.execute("PRAGMA journal_mode=WAL")
        self.db.executescript(SCHEMA)
        # Health rows are per feed, so stray labels from earlier builds must not haunt the panel.
        # Another process may still hold the write lock at startup; the cleanup is idempotent, so
        # it waits briefly and otherwise leaves the rows for the next start rather than failing.
        known = sorted(set(PROVIDERS) | {"warehouse"})
        statement = "DELETE FROM feed_health WHERE provider NOT IN (%s)" % ",".join(
            f"'{provider}'" for provider in known)
        for attempt in range(5):
            try:
                self.db.execute(statement)
                self.db.commit()
                break
            except sqlite3.OperationalError:
                sleep(0.2)

    def close(self):
        self.db.close()

    def save_snapshot(self, symbol, kind, value):
        """One last good public response per symbol and dataset, never account data."""
        try:
            payload = json.dumps(value, ensure_ascii=False, allow_nan=False)
            with self.db:
                self.db.execute("INSERT OR REPLACE INTO market_snapshots VALUES (?,?,?,?)",
                                (normalize(symbol), kind, payload, datetime.now(CN).isoformat(timespec="seconds")))
        except (sqlite3.Error, TypeError, ValueError):
            logging.getLogger(__name__).warning("Could not save %s snapshot for %s", kind, symbol)

    def snapshot(self, symbol, kind):
        try:
            row = self.db.execute("SELECT payload, saved_at FROM market_snapshots WHERE symbol=? AND kind=?",
                                  (normalize(symbol), kind)).fetchone()
            if row:
                value = json.loads(row[0])
                if isinstance(value, dict) and value.get("symbol") == symbol:
                    return {**value, "stale": True, "cached_at": row[1]}
        except (ValueError, sqlite3.Error):
            logging.getLogger(__name__).warning("Could not read %s snapshot for %s", kind, symbol)
        return None

    def save_daily(self, symbol, basis, rows, provider):
        """Persist a validated chart once per update, independently of background backfill."""
        try:
            self.upsert(symbol, basis, rows, provider)
            return True
        except sqlite3.Error:
            logging.getLogger(__name__).warning("Could not save %s chart for %s", basis, symbol)
            return False

    def upsert(self, symbol, basis, rows, provider):
        """Insert or refresh day bars; volumes arrive already counted in shares."""
        symbol = normalize(symbol)
        with self.db:
            count = "SELECT COUNT(*) FROM bars WHERE symbol=? AND basis=?"
            before = self.db.execute(count, (symbol, basis)).fetchone()[0]
            self.db.executemany(
                "INSERT OR REPLACE INTO bars VALUES (?,?,?,?,?,?,?,?,?,?)",
                [(symbol, basis, str(r["time"])[:10], r["open"], r["high"], r["low"], r["close"],
                  r["volume"], r.get("amount"), provider) for r in rows])
            self.touch(symbol, basis, provider)
            return self.db.execute(count, (symbol, basis)).fetchone()[0] - before

    def touch(self, symbol, basis, provider):
        span = self.db.execute("SELECT MIN(ts), MAX(ts), COUNT(*) FROM bars WHERE symbol=? AND basis=?",
                               (normalize(symbol), basis)).fetchone()
        self.db.execute("INSERT OR REPLACE INTO bar_coverage VALUES (?,?,?,?,?,?,?)",
                        (normalize(symbol), basis, span[0], span[1], span[2], provider,
                         datetime.now(CN).isoformat(timespec="seconds")))

    def prune(self, symbol, basis, stamp):
        """Drop a bar for a session that has not closed yet; coverage follows the remaining rows."""
        deleted = self.db.execute("DELETE FROM bars WHERE symbol=? AND basis=? AND ts=?",
                                  (normalize(symbol), basis, str(stamp)[:10]))
        if deleted.rowcount:
            last, rows = self.db.execute("SELECT MAX(ts), COUNT(*) FROM bars WHERE symbol=? AND basis=?",
                                         (normalize(symbol), basis)).fetchone()
            self.db.execute("UPDATE bar_coverage SET last_ts=?, rows=? WHERE symbol=? AND basis=?",
                            (last or "", rows or 0, normalize(symbol), basis))
            self.db.commit()
        return deleted.rowcount

    def coverage(self, symbol, basis):
        row = self.db.execute("SELECT first_ts, last_ts, rows, provider, synced_at FROM bar_coverage "
                              "WHERE symbol=? AND basis=?", (normalize(symbol), basis)).fetchone()
        if not row:
            return None
        return {"first": row[0], "last": row[1], "rows": row[2], "provider": row[3], "synced_at": row[4]}

    def rows(self, symbol, basis, start=None, end=None, *, provider=None):
        query = "SELECT ts, open, high, low, close, volume, amount FROM bars WHERE symbol=? AND basis=?"
        params = [normalize(symbol), basis]
        if start:
            query += " AND ts >= ?"
            params.append(str(start)[:10])
        if end:
            query += " AND ts <= ?"
            params.append(str(end)[:10])
        if provider:
            query += " AND provider = ?"
            params.append(provider)
        query += " ORDER BY ts"
        return [dict(time=row[0], open=row[1], high=row[2], low=row[3], close=row[4],
                     volume=row[5], amount=row[6])
                for row in self.db.execute(query, params)]

    def deepen(self, symbol, basis, period, rows):
        """Fill history older than what the remote feed returned; remote rows always win."""
        stored = self.rows(symbol, basis)
        if not stored:
            return rows, False
        merged = {row["time"]: row for row in stored}
        merged.update({str(row["time"])[:10]: row for row in rows})
        out = [merged[key] for key in sorted(merged)]
        return (out if period == "day" else rollup(out, period)), len(out) > len(rows)

    def gaps(self, symbol, basis, start, end):
        """Missing sessions, newest last. Use known exchange closures for mainland securities."""
        present = {row["time"] for row in self.rows(symbol, basis, start, end)}
        calendar = self.calendar if cnkey(symbol) else None
        begin = date.fromisoformat(str(start)[:10])
        finish = date.fromisoformat(str(end)[:10])
        holes, run = [], []
        day = begin
        while day <= finish:
            if day.weekday() >= 5 or (calendar and day.year in calendar.years and not calendar.is_open(day)):
                day += timedelta(days=1)
                continue
            if str(day) in present:
                if len(run) >= GAP_DAYS:
                    holes.append((run[0], run[-1]))
                run = []
            else:
                run.append(str(day))
            day += timedelta(days=1)
        if run and len(run) >= GAP_DAYS:
            holes.append((run[0], run[-1]))
        return holes

    def save_factors(self, symbol, factors, provider):
        for stamp, factor in factors.items():
            self.db.execute("INSERT OR REPLACE INTO adj_factors VALUES (?,?,?,?)",
                            (normalize(symbol), str(stamp)[:10], factor, provider))
        self.db.commit()

    def factors(self, symbol):
        return {row[0]: row[1] for row in self.db.execute(
            "SELECT ts, factor FROM adj_factors WHERE symbol=?", (normalize(symbol),))}

    def adjusted(self, symbol, rows, basis="qfq"):
        """Recompute an adjusted series from stored raw bars. Dates without a factor stay raw."""
        if basis == "raw":
            return rows
        factors = self.factors(symbol)
        out = []
        for row in rows:
            factor = factors.get(str(row["time"])[:10])
            if factor is None or factor <= 0:
                out.append(dict(row, adjustment="raw"))
                continue
            out.append(dict(row, open=row["open"] * factor, high=row["high"] * factor,
                            low=row["low"] * factor, close=row["close"] * factor, adjustment=basis))
        return out

    def health(self, provider, ok, message=None):
        row = self.db.execute("SELECT errors FROM feed_health WHERE provider=?", (provider,)).fetchone()
        errors = 0 if ok else (row[0] if row else 0) + 1
        self.db.execute("INSERT OR REPLACE INTO feed_health VALUES (?,?,?,?,?)",
                        (provider, 1 if ok else 0, errors,
                         datetime.now(CN).isoformat(timespec="seconds") if ok else None,
                         message if not ok else None))
        self.db.commit()

    def record_agreement(self, symbol, primary, secondary, diff, state):
        """Keep the newest cross-channel check per symbol, so the panel can name the stale feed."""
        self.db.execute("INSERT OR REPLACE INTO feed_agreement VALUES (?,?,?,?,?,?)",
                        (normalize(symbol), primary, secondary, diff, state,
                         datetime.now(CN).isoformat(timespec="seconds")))
        self.db.commit()

    def agreements(self):
        return [dict(zip(("symbol", "primary", "secondary", "diff_pct", "state", "checked_at"), row))
                for row in self.db.execute("SELECT symbol, primary_provider, secondary_provider, "
                                           "diff_pct, state, checked_at FROM feed_agreement ORDER BY symbol")]

    def summary(self):
        coverage = [dict(zip(("symbol", "basis", "first", "last", "rows", "provider", "synced_at"), row))
                    for row in self.db.execute("SELECT symbol, basis, first_ts, last_ts, rows, provider, synced_at "
                                               "FROM bar_coverage ORDER BY symbol")]
        health = [dict(zip(("provider", "ok", "errors", "last_ok", "last_error"), row))
                  for row in self.db.execute("SELECT provider, ok, errors, last_ok, last_error FROM feed_health")]
        return {"symbols": len({row["symbol"] for row in coverage}), "coverage": coverage,
                "health": health, "agreements": self.agreements()}


def last_completed_session(now, closing):
    """The newest weekday whose session has closed — the latest date a finished bar can carry."""
    day = now.date()
    if now.time() < closing or day.weekday() >= 5:
        day -= timedelta(days=1)
        while day.weekday() >= 5:
            day -= timedelta(days=1)
    return day


class WarehouseSync:
    """Backfills three years of day bars, then tops up the newest window each cycle."""

    WINDOW_DAYS = 640
    PAGE_DAYS = 700
    PAGE_PAUSE = 0.6  # dated paging is cheap, but a cold backfill must not hammer the primary feed
    # A window every channel answered empty for is retried this many rounds later;
    # 12 rounds ≈ 48 min leaves a long quiet window so the Tencent WAF can clear between retry bursts.
    EMPTY_GAP_ROUNDS = 12

    def __init__(self, research, store, symbols, years=3, cadence=240):
        self.research = research
        self.store = store
        self.symbols = symbols
        self.years = years
        self.cadence = cadence
        self._round = 0
        self._empty_gaps = {}  # (symbol, basis, start, end) -> round it last came back empty

    async def run(self):
        while True:
            self._round += 1
            for symbol in sorted(self.symbols()):
                try:
                    await self.refresh(symbol)
                except Exception:  # a broken symbol must not stop the whole warehouse
                    self.store.health("warehouse", False, f"{symbol}: refill failed")
            await asyncio.sleep(self.cadence)

    async def refresh(self, symbol):
        zone = exchange_timezone(symbol)
        now = datetime.now(zone)
        today = now.date()
        oldest = today - timedelta(days=365 * self.years)
        closing = closing_time(symbol)
        unfinished = now.time() < closing
        expected = last_completed_session(now, closing)
        for basis in ("raw", "qfq"):
            if unfinished:
                # A bar written by an earlier cycle for the still-open session is not a closing price.
                self.store.prune(symbol, basis, today)
            coverage = self.store.coverage(symbol, basis)
            if coverage and coverage["last"]:
                # A finished session never changes; skip the round-trip until a newer one exists,
                # so nights and weekends stop hammering the primary feed into a WAF block.
                if str(coverage["last"])[:10] < str(expected):
                    await self.fetch_window(symbol, basis, coverage["last"], today)
            else:
                await self.backfill(symbol, basis, oldest, today)
            gaps = self.store.gaps(symbol, basis, oldest, today)
            for start, end in gaps[-8:]:
                key = (symbol, basis, str(start), str(end))
                seen = self._empty_gaps.get(key)
                if seen is not None and self._round - seen < self.EMPTY_GAP_ROUNDS:
                    # Every channel answered empty here recently — usually history before the
                    # feed's availability start. Re-fetching it every round is wasted pressure
                    # on a feed that is often already down or WAF-blocked.
                    continue
                rows, provider = await self.fetch_window(symbol, basis, start, end)
                if provider is None:
                    self._empty_gaps[key] = self._round
                else:
                    self._empty_gaps.pop(key, None)
        self.store.health("warehouse", True)
        self.recompute_factors(symbol)

    async def backfill(self, symbol, basis, oldest, today):
        end = today
        while end > oldest:
            start = max(oldest, end - timedelta(days=self.PAGE_DAYS))
            rows, _ = await self.fetch_window(symbol, basis, start, end)
            if not rows:
                break
            oldest_seen = min(str(row["time"])[:10] for row in rows)
            end = date.fromisoformat(oldest_seen) - timedelta(days=1)
            if str(end) < str(start):
                break

    async def fetch_window(self, symbol, basis, start, end):
        """Returns (rows, provider); provider is None when every channel came back empty."""
        rows, provider = await self.page(symbol, basis, date.fromisoformat(str(start)[:10]),
                                         date.fromisoformat(str(end)[:10]))
        rows = [row for row in rows if str(start) <= str(row["time"])[:10] <= str(end)]
        await asyncio.sleep(self.PAGE_PAUSE)
        if rows:
            self.store.upsert(symbol, basis, rows, provider)
        return rows, provider

    async def page(self, symbol, basis, start, end):
        """One dated window from the primary feed; alt channels answer when it is down."""
        if cnkey(symbol) or symbol.endswith(".HK"):
            try:
                rows, actual = await self.research.warehouse_page(symbol, basis, start, end)
                if rows and actual == basis:
                    self.store.health("tencent", True)
                    return rows, "tencent"
            except CircuitOpenError:
                # Same ledger principle as the alt loop below: a breaker skip is a
                # deliberate decision, not a feed failure; the breaker logs transitions.
                pass
            except Exception as exc:
                self.store.health("tencent", False, type(exc).__name__)
        # Baostock serves CN sh/sz daily bars (native qfq); its channel guard no-ops for
        # HK/US/BJ symbols, so the loop order is safe for every market.
        licensed = [p for p in chain_for("bars", "CN") if PROVIDERS[p].requires_key] if cnkey(symbol) else []
        for provider in ("eastmoney", "baostock", "yahoo", *licensed):
            try:
                fetched, actual, _ = await self.research.warehouse_alt(symbol, basis, start, end, provider)
            except CircuitOpenError:
                # A breaker skip is a deliberate decision, not a feed failure; the breaker logs its
                # own transitions. Recording it here polluted the ledger (yahoo: 723 "errors").
                continue
            except Exception as exc:
                self.store.health(provider, False, type(exc).__name__)
                continue
            if fetched and actual == basis:
                self.store.health(provider, True)
                return fetched, provider
        return [], None

    def recompute_factors(self, symbol):
        if not cnkey(symbol):
            return
        raw = {row["time"]: row["close"] for row in self.store.rows(symbol, "raw")}
        adjusted = {row["time"]: row["close"] for row in self.store.rows(symbol, "qfq")}
        factors = {stamp: adjusted[stamp] / raw[stamp] for stamp in raw
                   if stamp in adjusted and raw[stamp] > 0}
        if factors:
            self.store.save_factors(symbol, factors, "tencent")
