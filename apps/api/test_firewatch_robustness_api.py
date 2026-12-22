"""End-to-end tests for the robustness lab router using TestClient."""

import sqlite3
import unittest
from datetime import timedelta
from types import SimpleNamespace
from uuid import uuid4

from fastapi.testclient import TestClient

from firewatch_accounts import Identity
from firewatch_portfolio import PortfolioRuns
from server import app
from test_firewatch_portfolio import CALENDAR, FIRST, SYMBOLS, bar


def robust_sample():
    all_dates = [FIRST + timedelta(days=offset) for offset in range(-120, 40)
                 if CALENDAR.is_open(FIRST + timedelta(days=offset))]
    warmup = 30
    dates = all_dates[warmup:]
    data = {"sz399107": {"raw": [bar(day) for day in all_dates]}}
    for i, symbol in enumerate(SYMBOLS):
        rows = [bar(day) for day in all_dates]
        data[symbol] = {"raw": rows, "qfq": [dict(row) for row in rows]}
    return {
        "start": str(dates[0]),
        "end": str(dates[-1]),
        "capital": "200000",
        "label": "robust",
        "dataset": {"data": data, "names": dict(zip(SYMBOLS, ("日照港", "上港集团")))},
        "walk_forward": {"training_sessions": 60, "test_sessions": 10},
    }


class RobustnessAPITests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:", check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.store = PortfolioRuns(self.db)
        app.state.portfolio_runs = self.store
        app.state.identity = Identity(self.db)
        app.state.station_history = SimpleNamespace(calendar=CALENDAR)
        self.client = TestClient(app)
        self.addCleanup(self.client.close)
        self.owner = str(uuid4())
        self.headers = {"X-FireWatch-Client": self.owner}
        self.params = {"account": "one"}
        self.base = "/api/research/portfolio-backtests"

    def tearDown(self):
        self.db.close()

    def test_missing_walk_forward_rejected(self):
        response = self.client.post(f"{self.base}/nonexistent/robustness", json={},
                                    headers=self.headers, params=self.params)
        self.assertEqual(response.status_code, 404)

    def test_create_robustness_study(self):
        response = self.client.post(self.base, json=robust_sample(), headers=self.headers, params=self.params)
        self.assertEqual(response.status_code, 200, response.text)
        run = response.json()
        payload = {
            "training_sessions": 50,
            "test_sessions": 5,
            "grid": {"hold_sessions": [2, 5]},
            "objective": "pnl",
            "min_trades": 0,
        }
        response = self.client.post(f"{self.base}/{run['id']}/robustness", json=payload,
                                    headers=self.headers, params=self.params)
        self.assertEqual(response.status_code, 200, response.text)
        body = response.json()
        self.assertEqual(body["config"]["grid"], {"hold_sessions": [2, 5]})
        self.assertIn("selected", body)
        self.assertIn("test_stats", body)
        self.assertEqual(len(body["grid"]), 2)


if __name__ == "__main__":
    unittest.main()
