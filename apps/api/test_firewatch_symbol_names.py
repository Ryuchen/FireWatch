"""Tests for shared Chinese stock-name resolution across pickers."""

import math
import sqlite3
import unittest
from uuid import uuid4

from fastapi.testclient import TestClient

from firewatch_accounts import Identity
from firewatch_symbol_names import resolve_tokens, search_stocks
from server import app


class NameResolverUnitTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.db.execute("CREATE TABLE catalog_securities (symbol TEXT, name TEXT, market TEXT)")
        self.db.executemany("INSERT INTO catalog_securities VALUES (?, ?, 'CN')", [
            ("sh600519", "贵州茅台"), ("sz000001", "平安银行"), ("sh600036", "招商银行"),
            ("sh600000", "浦发银行"), ("sh600001", "同名甲"), ("sz000002", "同名甲"),
        ])

    def test_exact_partial_codes_and_etf_names(self):
        syms, names = resolve_tokens(self.db, "贵州茅台, 平安银行")
        self.assertEqual(syms, ["sh600519", "sz000001"])
        self.assertEqual(names["sh600519"], "贵州茅台")
        syms2, _ = resolve_tokens(self.db, ["茅台"])
        self.assertEqual(syms2, ["sh600519"])
        syms3, _ = resolve_tokens(self.db, ["600519", "sz000001"])
        self.assertEqual(syms3, ["sh600519", "sz000001"])
        syms4, names4 = resolve_tokens(self.db, ["沪深300ETF", "黄金ETF"])
        self.assertEqual(syms4, ["sh510300", "sh518880"])
        self.assertEqual(names4["sh510300"], "沪深300ETF")

    def test_ambiguous_and_unknown_names_raise_clear_errors(self):
        with self.assertRaises(ValueError) as ctx:
            resolve_tokens(self.db, ["银行"])
        self.assertIn("请写完整股票名称", str(ctx.exception))
        self.assertIn("平安银行", str(ctx.exception))
        with self.assertRaises(ValueError):
            resolve_tokens(self.db, ["同名甲"])
        with self.assertRaises(ValueError) as ctx2:
            resolve_tokens(self.db, ["不存在XYZ"])
        self.assertIn("找不到股票名称", str(ctx2.exception))

    def test_search_ranks_prefix_matches(self):
        found = search_stocks(self.db, "茅台")
        self.assertEqual(found[0], {"symbol": "sh600519", "name": "贵州茅台"})


class NameIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:", check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.db.execute("CREATE TABLE catalog_securities (symbol TEXT, name TEXT, market TEXT)")
        self.db.executemany("INSERT INTO catalog_securities VALUES (?, ?, 'CN')", [
            ("sh600017", "日照港"), ("sh600018", "上港集团"),
        ])
        self.db.commit()
        self.previous = {k: getattr(app.state, k, None) for k in ("identity", "portfolio_runs")}
        app.state.identity = Identity(self.db)
        from firewatch_portfolio import PortfolioRuns
        app.state.portfolio_runs = PortfolioRuns(self.db)
        from firewatch_station_history import TradingCalendar
        from types import SimpleNamespace
        self.prev_cal = getattr(app.state, "station_history", None)
        app.state.station_history = SimpleNamespace(calendar=TradingCalendar(None))
        self.client = TestClient(app)
        self.addCleanup(self.client.close)
        self.headers = {"X-FireWatch-Client": str(uuid4())}
        self.params = {"account": "one"}

    def tearDown(self):
        self.client.close()
        for k, v in self.previous.items():
            if v is None and hasattr(app.state, k):
                delattr(app.state, k)
            else:
                setattr(app.state, k, v)
        if self.prev_cal is None and hasattr(app.state, "station_history"):
            delattr(app.state, "station_history")
        else:
            app.state.station_history = self.prev_cal
        self.db.close()

    def test_http_resolve_and_search(self):
        r = self.client.post("/api/symbols/resolve", json={"text": "日照港 上港集团"},
                             headers=self.headers, params=self.params)
        self.assertEqual(r.status_code, 200, r.text)
        self.assertEqual(r.json()["symbols"], ["sh600017", "sh600018"])
        s = self.client.get("/api/symbols/search", headers=self.headers, params={**self.params, "q": "日照"})
        self.assertEqual(s.json()["results"][0]["name"], "日照港")

    def test_backtest_and_optimization_accept_names(self):
        from datetime import timedelta
        from test_firewatch_portfolio import CALENDAR, FIRST, SYMBOLS, bar
        all_dates = [FIRST + timedelta(days=i) for i in range(-120, 40) if CALENDAR.is_open(FIRST + timedelta(days=i))]
        dates = all_dates[30:]
        data = {"sz399107": {"raw": [bar(d) for d in all_dates]}}
        for symbol in SYMBOLS:
            rows = [bar(d) for d in all_dates]
            data[symbol] = {"raw": rows, "qfq": [dict(r) for r in rows]}
        bt = self.client.post("/api/research/portfolio-backtests", json={
            "start": str(dates[0]), "end": str(dates[-1]), "capital": "200000", "label": "名称回测",
            "symbols": ["日照港", "上港集团"],
            "dataset": {"data": data, "names": {"sh600017": "code", "sh600018": "code2"}},
        }, headers=self.headers, params=self.params)
        self.assertEqual(bt.status_code, 200, bt.text)
        self.assertEqual(bt.json()["names"]["sh600017"], "日照港")
        self.assertEqual(bt.json()["names"]["sh600018"], "上港集团")

        series = {}
        for idx, sym in enumerate(("sh510300", "sh518880")):
            series[sym] = [{"date": f"2026-11-{i+1:02d}", "close": round(100 + i * (0.4 + idx * 0.2) + math.sin(i + idx) * 3, 2)}
                           for i in range(40)]
        opt = self.client.post("/api/research/portfolio-optimization/optimize", json={
            "symbols": ["沪深300ETF", "黄金ETF"], "method": "min_variance", "series": series,
        }, headers=self.headers, params=self.params)
        self.assertEqual(opt.status_code, 200, opt.text)
        self.assertEqual(opt.json()["names"], {"sh510300": "沪深300ETF", "sh518880": "黄金ETF"})
        self.assertEqual(set(opt.json()["weights"].keys()), {"sh510300", "sh518880"})


if __name__ == "__main__":
    unittest.main()
