from datetime import date, datetime, time
import tempfile
import unittest

from fastapi import HTTPException

from firewatch_sources import CN
from firewatch_station import compare_plan, plan_conditions
from firewatch_station_history import DEFAULT_TIMES, StationHistory, TradingCalendar, parse_calendar
from firewatch_tracking import TrackingStore

DAY = "2026-11-30"
SCOPE = {"watch": ["sz002815"], "boards": ["PCB"], "daily": True}


def clock(day=DAY, hour=8, minute=45):
    return datetime.combine(date.fromisoformat(day), time(hour, minute), CN)


def item(phase, generated, origin="manual", **extra):
    return {"kind": phase, "session_day": DAY, "origin": origin,
            "generated_at": generated.isoformat(timespec="seconds"), **extra}


class HistoryTests(unittest.TestCase):
    def setUp(self):
        self.tracking = TrackingStore(":memory:")
        self.addCleanup(self.tracking.close)
        self.calendar = TradingCalendar(None)
        self.store = StationHistory(self.tracking.db, self.calendar)

    def test_calendar_holidays_and_unknown_year_never_run(self):
        self.assertFalse(self.calendar.is_open(date(2026, 10, 2)))
        self.assertFalse(self.calendar.is_open(date(2026, 11, 29)))
        self.assertFalse(self.calendar.is_open(date(2027, 1, 4)))
        target = self.calendar.upcoming(clock("2026-09-30", 20), time(8, 45))
        self.assertEqual(target.date(), date(2026, 10, 8))
        self.assertIsNone(self.calendar.upcoming(clock("2026-12-31", 19), time(8, 45)))

    def test_new_annual_exchange_table_requires_complete_holiday_coverage(self):
        labels = ["元旦", "春节", "清明节", "劳动节", "端午节", "中秋节", "国庆节"]
        html = "<strong>2027年休市安排</strong><table>"
        for i, label in enumerate(labels, 1):
            html += f"<tr><td>{label}：</td><td>{i}月1日（星期一）至{i}月2日（星期二）休市。</td></tr>"
        year, days = parse_calendar(html + "</table>")
        self.assertEqual(year, 2027)
        self.assertEqual(len(days), 14)
        self.assertIsNone(parse_calendar(html.replace("国庆节", "其他节日") + "</table>"))

    def test_market_scoped_history_and_matching_pre_plan(self):
        legacy = self.store.save_report("c", "one", item("pre", clock(), "manual"))
        usa = self.store.save_report("c", "one", {**item("pre", clock(hour=20), "manual"), "market": "US"})
        self.assertEqual(self.store.pre_plan("c", "one", DAY, "US")["id"], usa)
        self.assertEqual(self.store.pre_plan("c", "one", DAY, "CN")["id"], legacy)
        self.assertEqual([row["id"] for row in self.store.list_reports("c", "one", None, "US")["reports"]], [usa])
        self.assertIsNone(self.store.pre_plan("c", "one", DAY, "HK"))

    def test_scheduled_runs_retry_and_publish_once_per_phase(self):
        self.store.save_schedule("c", "one", True, SCOPE, DEFAULT_TIMES)
        self.assertIsNone(self.store.claim(clock("2026-11-29")))
        self.assertIsNone(self.store.claim(clock(hour=8, minute=44)))
        keys, attempt, scope = self.store.claim(clock())
        self.assertEqual(keys, ("c", "one", DAY, "pre"))
        self.assertEqual(scope, SCOPE)
        self.assertIsNone(self.store.claim(clock(minute=46)))
        self.store.finish(keys, attempt, clock(minute=46))
        self.assertIsNone(self.store.claim(clock(minute=47)))
        retry = self.store.claim(clock(minute=48))
        self.assertEqual(retry[1], attempt + 1)
        self.store.finish(keys, attempt, clock(minute=48), item("pre", clock(minute=48), "scheduled"))
        self.assertEqual(self.store.list_reports("c", "one", None)["reports"], [])
        self.store.finish(keys, retry[1], clock(minute=49), item("pre", clock(minute=49), "scheduled"))
        self.assertIsNone(self.store.claim(clock(minute=50)))
        keys, attempt, _ = self.store.claim(clock(hour=16, minute=30))
        self.assertEqual(keys[-1], "post")
        self.store.finish(keys, attempt, clock(hour=16, minute=31), item("post", clock(hour=16, minute=31), "scheduled"))
        self.assertEqual([row["kind"] for row in self.store.list_reports("c", "one", None)["reports"]], ["post", "pre"])

    def test_scope_changes_are_read_by_post_and_missed_morning_is_not_backfilled(self):
        self.store.save_schedule("c", "one", True, SCOPE, DEFAULT_TIMES)
        keys, attempt, _ = self.store.claim(clock(hour=9, minute=14))
        cutoff = clock(hour=9, minute=15)
        self.store.finish(keys, attempt, cutoff, item("pre", cutoff, "scheduled"))
        self.assertEqual(self.store.list_reports("c", "one", None)["reports"], [])
        self.assertEqual(self.store.schedule("c", "one", cutoff)["today"], {"pre": "missed"})
        self.assertIsNone(self.store.claim(clock(hour=9, minute=15)))
        self.store.sync_scope("c", "one", ["sh600519"], True)
        keys, _, scope = self.store.claim(clock(hour=16, minute=30))
        self.assertEqual(keys[-1], "post")
        self.assertEqual(scope["watch"], ["sh600519"])

    def test_reports_survive_restart_paginate_and_remain_account_scoped(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = tmp + "/paper.sqlite"
            tracking = TrackingStore(path)
            history = StationHistory(tracking.db, self.calendar)
            pre = history.save_report("c", "one", item("pre", clock()))
            for _ in range(21):
                history.save_report("c", "one", item("post", clock(hour=17)))
            history.save_report("c", "one", item("pre", clock(hour=15)))
            tracking.close()
            tracking = TrackingStore(path)
            try:
                history = StationHistory(tracking.db, self.calendar)
                first = history.list_reports("c", "one", None)
                self.assertEqual(len(first["reports"]), 20)
                self.assertEqual(len(history.list_reports("c", "one", first["before"])["reports"]), 3)
                self.assertEqual(history.pre_plan("c", "one", DAY)["id"], pre)
                self.assertIsNone(history.report("c", "other", pre))
                with tracking.db:
                    history.delete_account("c", "one")
                self.assertIsNone(history.report("c", "one", pre))
                with self.assertRaises(HTTPException):
                    history.save_report("c", "one", item("pre", clock()))
            finally:
                tracking.close()

    def test_frozen_levels_use_only_exact_session_and_distinguish_outcomes(self):
        symbol = "sz002815"
        prior = {"date": "2026-11-27", "range_high": 12, "range_low": 8, "volume_threshold": 1500}
        meta = {symbol: prior}
        observations = {"observations": [{"symbol": symbol, "aligned": True, "date": prior["date"]}]}
        conditions = plan_conditions(observations, meta, DAY)
        plan = {"id": 33, "generated_at": clock().isoformat(), "conditions": conditions}
        result = compare_plan(plan, {symbol: {"date": DAY, "close": 13, "volume": 1500}}, DAY)
        self.assertEqual([row["status"] for row in result["checks"]], ["triggered", "follow", "triggered"])
        self.assertEqual(result["checks"][0]["threshold"], 12)
        self.assertEqual(result["plan_id"], 33)
        missing = compare_plan(plan, meta, DAY)
        self.assertTrue(all(row["status"] == "unverified" for row in missing["checks"]))
        self.assertEqual(compare_plan(None, {}, DAY)["status"], "missing_plan")


class ScheduledGenerationTests(unittest.IsolatedAsyncioTestCase):
    async def test_worker_generates_both_reports_and_consumes_frozen_plan(self):
        from types import SimpleNamespace
        from unittest.mock import patch

        from firewatch_accounts import Identity
        from firewatch_paper import PaperStore
        from firewatch_station import run_due_station

        class Market:
            async def series(self, symbol, period, adjustment, at):
                rows = [{"time": f"2026-11-{n:02}", "close": 10, "high": 12, "low": 8, "volume": 1000}
                        for n in range(1, 22)]
                if at.hour >= 15:
                    rows.append({"time": DAY, "close": 13, "high": 14, "low": 12, "volume": 2000})
                return rows, "raw", "https://ifzq.gtimg.cn/source", None

        tracking = TrackingStore(":memory:")
        self.addCleanup(tracking.close)
        store = StationHistory(tracking.db, TradingCalendar(None))
        identity = Identity(tracking.db)
        client, account = "user:first", "paper"
        with tracking.db as db:
            db.execute("INSERT INTO users VALUES('first','first','first',X'00',X'00')")
            db.execute("INSERT INTO brokerage_accounts(id,user,name,broker) VALUES('paper','first','研究','示例')")
            db.execute("INSERT INTO brokerage_watch VALUES('paper','sz002815','崇达技术','PCB')")
        store.save_schedule(client, account, True, {**SCOPE, "watch": []}, DEFAULT_TIMES)
        state = SimpleNamespace(station_history=store, market_research=Market(), paper=PaperStore(tracking.db), identity=identity)
        first = clock()
        with patch("firewatch_station.now", return_value=first):
            self.assertTrue(await run_due_station(state, first))
        with tracking.db as db:
            db.execute("DELETE FROM brokerage_watch WHERE account='paper'")
            db.execute("INSERT INTO brokerage_watch VALUES('paper','sh600519','贵州茅台','')")

        end = clock(hour=16, minute=30)
        with patch("firewatch_station.now", return_value=end):
            self.assertTrue(await run_due_station(state, end))
            self.assertFalse(await run_due_station(state, end))
        history = store.list_reports(client, account, None)["reports"]
        post, pre = history
        self.assertEqual(post["origin"], "scheduled")
        review = store.report(client, account, post["id"])
        self.assertEqual([row["symbol"] for row in review["observations"] if row["watch"]], ["sh600519"])
        result = review["comparison"]
        self.assertEqual(result["plan_id"], pre["id"])
        stock = [row for row in result["checks"] if row["symbol"] == "sz002815"]
        self.assertEqual([row["status"] for row in stock], ["triggered", "follow", "triggered"])
