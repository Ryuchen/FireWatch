"""Warehouse condition checks: the report must state the bars it read and the holes it saw."""

import asyncio
import tempfile
import types
import unittest

from fastapi import HTTPException

from firewatch_backtest import MIN_LOOKBACK, breakout_events, report, backtest
from firewatch_warehouse import WarehouseStore


def bars(count, close=100.0, volume=1000.0, start="2026-01-05"):
    """Weekday bars from `start`, so a run of skips reads as a real gap."""
    from datetime import date, timedelta
    day, out, rows = date.fromisoformat(start), [], []
    while len(out) < count:
        if day.weekday() < 5:
            out.append(day)
        day += timedelta(days=1)
    for stamp in out:
        rows.append({"time": stamp.isoformat(), "open": close, "high": close + 1,
                     "low": close - 1, "close": close, "volume": volume, "amount": close * volume})
    return rows, out


def fake_state(store):
    return types.SimpleNamespace(app=types.SimpleNamespace(state=types.SimpleNamespace(warehouse=store)))


class EventTests(unittest.TestCase):
    def setUp(self):
        handle = tempfile.NamedTemporaryFile(suffix=".sqlite3")
        self.store = WarehouseStore(handle.name)
        self.addCleanup(self.store.close)

    def test_only_a_bar_that_clears_both_the_price_and_volume_reference_counts(self):
        rows, stamps = bars(40)
        rows.append({"time": stamps[-1].isoformat(), "open": 100.0, "high": 121.0, "low": 100.0,
                     "close": 120.0, "volume": 3000.0, "amount": 360000.0})
        events = breakout_events(rows, lookback=MIN_LOOKBACK, volume_ratio=2.0)
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0]["volume_ratio"], 3.0)
        self.assertAlmostEqual(events[0]["move_pct"], 20.0)

    def test_a_quiet_new_high_is_not_a_volume_breakout(self):
        rows, _ = bars(40)
        rows.append({"time": rows[-1]["time"], "open": 100.0, "high": 121.0, "low": 100.0,
                     "close": 120.0, "volume": 1000.0, "amount": 120000.0})
        self.assertEqual(breakout_events(rows), [])

    def test_a_fall_is_read_against_the_window_low(self):
        rows, _ = bars(40)
        rows.append({"time": rows[-1]["time"], "open": 100.0, "high": 100.0, "low": 79.0,
                     "close": 80.0, "volume": 3000.0, "amount": 240000.0})
        events = breakout_events(rows, volume_ratio=2.0, direction="down")
        self.assertEqual(len(events), 1)
        self.assertAlmostEqual(events[0]["move_pct"], -20.0)

    def test_a_window_shorter_than_the_lookback_answers_with_nothing(self):
        rows, _ = bars(MIN_LOOKBACK)
        self.assertEqual(breakout_events(rows), [])

    def test_the_report_carries_its_own_coverage_and_holes(self):
        rows, stamps = bars(40)
        # Five consecutive missing weekdays; the weekend between them does not break the run.
        skipped = [stamp for stamp in stamps
                   if stamp.isoformat() in {'2026-02-12', '2026-02-13', '2026-02-16', '2026-02-17', '2026-02-18'}]
        stored = [row for row in rows if row["time"] not in {stamp.isoformat() for stamp in skipped}]
        self.store.upsert("sh600519", "qfq", stored, "tencent")
        result = report(self.store, "sh600519", "volume_breakout", MIN_LOOKBACK, 2.0,
                        stamps[0], stamps[-1])
        self.assertEqual(result["coverage"]["bars"], len(stored))
        self.assertEqual(result["coverage"]["stored_rows"], len(stored))
        self.assertEqual(result["coverage"]["provider"], "tencent")
        self.assertEqual(result["coverage"]["first"], stamps[0].isoformat())
        self.assertEqual(result["coverage"]["last"], stamps[-1].isoformat())
        self.assertEqual(result["holes"], [{"from": skipped[0].isoformat(), "to": skipped[-1].isoformat()}])
        self.assertEqual(result["summary"]["tested_bars"], len(stored) - MIN_LOOKBACK)
        self.assertEqual(result["note"], "只作观察：本结果基于本机仓库已存储的日线，不构成交易指令。")

    def test_rows_without_a_usable_price_or_volume_are_not_read(self):
        rows, stamps = bars(30)
        rows.append({"time": stamps[-1].isoformat(), "open": 100.0, "high": 121.0, "low": 100.0,
                     "close": None, "volume": 3000.0, "amount": 0.0})
        rows.append({"time": stamps[-1].isoformat(), "open": 100.0, "high": 121.0, "low": 100.0,
                     "close": float("nan"), "volume": 3000.0, "amount": 0.0})
        rows.append({"time": stamps[-1].isoformat(), "open": 100.0, "high": 121.0, "low": 100.0,
                     "close": 120.0, "volume": None, "amount": 0.0})
        self.assertEqual(breakout_events(rows), [])


class RouteTests(unittest.TestCase):
    def setUp(self):
        handle = tempfile.NamedTemporaryFile(suffix=".sqlite3")
        self.store = WarehouseStore(handle.name)
        self.addCleanup(self.store.close)
        rows, stamps = bars(30)
        rows.append({"time": stamps[-1].isoformat(), "open": 100.0, "high": 121.0, "low": 100.0,
                     "close": 120.0, "volume": 3000.0, "amount": 360000.0})
        self.store.upsert("sh600519", "qfq", rows, "tencent")

    def call(self, **overrides):
        args = {"symbol": "sh600519", "condition": "volume_breakout", "lookback": MIN_LOOKBACK,
                "volume_ratio": 2.0, "start": None, "end": None}
        args.update(overrides)
        try:
            return asyncio.run(backtest(fake_state(self.store), **args))
        except HTTPException as exc:
            return exc

    def test_the_route_answers_with_events_and_coverage(self):
        result = self.call()
        self.assertEqual(result["symbol"], "sh600519")
        self.assertEqual(result["basis"], "qfq")
        self.assertEqual(len(result["events"]), 1)
        self.assertEqual(result["summary"]["count"], 1)

    def test_an_index_is_not_a_backtest_subject(self):
        self.store.upsert("sh000001", "qfq", bars(30)[0], "tencent")
        self.assertEqual(self.call(symbol="sh000001").status_code, 422)

    def test_unknown_condition_and_out_of_range_parameters_are_rejected(self):
        self.assertEqual(self.call(condition="ma_cross").status_code, 422)
        self.assertEqual(self.call(lookback=5).status_code, 422)
        self.assertEqual(self.call(volume_ratio=0.5).status_code, 422)

    def test_dates_are_checked(self):
        self.assertEqual(self.call(start="2026/01/05").status_code, 422)
        self.assertEqual(self.call(start="2026-02-05", end="2026-01-05").status_code, 422)

    def test_a_symbol_the_warehouse_has_not_backfilled_is_reported_as_missing(self):
        self.store.upsert("sz000158", "raw", bars(30)[0], "tencent")
        self.assertEqual(self.call(symbol="sz000158").status_code, 404)

    def test_without_a_warehouse_the_route_is_unavailable(self):
        state = types.SimpleNamespace(app=types.SimpleNamespace(state=types.SimpleNamespace(warehouse=None)))
        try:
            asyncio.run(backtest(state, symbol="sh600519", condition="volume_breakout",
                                 lookback=MIN_LOOKBACK, volume_ratio=2.0, start=None, end=None))
        except HTTPException as exc:
            self.assertEqual(exc.status_code, 503)
        else:
            self.fail("the route should report the warehouse as unavailable")


if __name__ == "__main__":
    unittest.main()
