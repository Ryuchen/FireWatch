"""Tests for the P0 bounded self-evolution loop: gates, critic, memory, lineage and promotion."""

import sqlite3
import unittest
from datetime import date, datetime, timedelta
from types import SimpleNamespace
from uuid import uuid4

from fastapi.testclient import TestClient

from firewatch_accounts import Identity
from firewatch_models import ModelSettings
from firewatch_paper import PaperStore
from firewatch_paper_strategy import PaperStrategies
from firewatch_portfolio import PortfolioRuns
from firewatch_sources import CN
from firewatch_strategy_definitions import strategy_spec
from server import app
from test_firewatch_portfolio import CALENDAR, bar


FIRST = date(2026, 5, 4)
SYMBOLS = ("sh600017", "sh600018")
BASE = "/api/evolution"


def trend_bars(all_dates, start_day, drift=0.003):
    rows = []
    price = 10.0
    for i, day in enumerate(all_dates):
        phase = i % 24
        if phase in (2, 3, 4, 12, 13, 14):
            change, vol = drift + 0.022, 420
        elif phase in (5, 6, 15, 16, 17):
            change, vol = drift - 0.016, 140
        else:
            change, vol = drift * 0.3, 120
        opening = round(price, 3)
        close = round(price * (1 + change), 3)
        rows.append(bar(day, opening, close, vol))
        price = close
    return rows


def evolution_dataset(start_day, end_day):
    all_dates = []
    cursor = start_day - timedelta(days=200)
    while cursor <= end_day + timedelta(days=5):
        if CALENDAR.is_open(cursor):
            all_dates.append(cursor)
        cursor += timedelta(days=1)
    data = {"sz399107": {"raw": trend_bars(all_dates, start_day, 0.001)}}
    for index, symbol in enumerate(SYMBOLS):
        drift = 0.0045 if index == 0 else 0.003
        rows = trend_bars(all_dates, start_day, drift)
        data[symbol] = {"raw": rows, "qfq": [dict(row) for row in rows]}
    names = dict(zip(SYMBOLS, ("日照港", "上港集团")))
    return data, names


def make_body(*, min_trades=0, max_gens=3, per_gen=4, start_day=None, end_day=None):
    start_day = start_day or FIRST
    end_day = end_day or (start_day + timedelta(days=130))
    data, names = evolution_dataset(start_day, end_day)
    return {
        "goal": "验证放量突破与趋势策略在模拟盘前向表现",
        "symbols": list(SYMBOLS),
        "start": str(start_day),
        "end": str(end_day),
        "dataset": {"data": data, "names": names},
        "config": {
            "max_generations": max_gens,
            "per_generation": per_gen,
            "training_sessions": 25,
            "shadow_sessions": 8,
            "auto_deploy": False,
            "gate": {
                "min_oos_trades": min_trades if min_trades else 1,
                "min_oos_return_pct": -100,
                "min_oos_sharpe": -5,
                "max_oos_drawdown_pct": 99,
                "min_robust_positive_ratio": 0,
                "min_stress_return_pct": -99,
                "shadow_min_return_pct": -99,
            },
        },
    }


class GateAndCriticTests(unittest.TestCase):
    def test_gate_is_pure_and_checks_every_threshold(self):
        from firewatch_evolution import DEFAULT_GATE, evaluate_gate
        window = {"start": "2026-01-01", "end": "2026-02-01", "sessions": 20}
        metrics = {
            "train": {"stats": {"return_pct": 12.0, "sells": 10, "drawdown_pct": 3.0}, "sharpe": 1.5},
            "oos": {"stats": {"return_pct": 5.0, "sells": 6, "drawdown_pct": 4.0}, "sharpe": 1.2, "window": window},
            "shadow": {"stats": {"return_pct": 1.0, "sells": 2, "drawdown_pct": 1.5}, "sharpe": 0.8, "window": window},
            "stress": {"return_pct": 1.5},
            "robust": {"positive_train_ratio": 0.75},
        }
        cfg = dict(DEFAULT_GATE)
        gate = evaluate_gate(metrics, cfg)
        self.assertTrue(gate["passed"])
        self.assertEqual(len(gate["checks"]), 7)
        strict = {**cfg, "max_oos_drawdown_pct": 2.0}
        gate2 = evaluate_gate(metrics, strict)
        self.assertFalse(gate2["passed"])
        self.assertTrue(any(c["key"] == "max_oos_drawdown_pct" and not c["passed"] for c in gate2["checks"]))

    def test_critic_blocks_duplicate_and_extreme_thresholds(self):
        from firewatch_evolution import _rule_critic
        spec = strategy_spec({"plan": {"depth": "standard", "criteria": {"min_rvol": 1.5}}})
        fp = "abc"
        dup = _rule_critic(spec, fp, {fp})
        self.assertEqual(dup["verdict"], "reject")
        clean = _rule_critic(spec, "def", {fp})
        self.assertEqual(clean["verdict"], "pass")
        extreme = strategy_spec({"plan": {"depth": "standard", "criteria": {"min_rvol": 80}}})
        veto = _rule_critic(extreme, "xyz", set())
        self.assertEqual(veto["verdict"], "reject")


class EvolutionFlowTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:", check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA foreign_keys = ON")
        self.db.execute("CREATE TABLE IF NOT EXISTS catalog_securities (symbol TEXT, name TEXT, market TEXT)")
        self.db.executemany("INSERT INTO catalog_securities VALUES (?, ?, 'CN')",
                            [("sh600017", "日照港"), ("sh600018", "上港集团")])
        self.db.commit()
        self.runs = PortfolioRuns(self.db)
        self.paper = PaperStore(self.db)
        self.paper_strategies = PaperStrategies(self.paper)
        self.touched = ("portfolio_runs", "paper", "paper_strategies", "identity", "station_history",
                        "evolution", "warehouse", "market_research", "catalog_sync", "local_research")
        self.previous = {name: getattr(app.state, name, None) for name in self.touched}
        app.state.portfolio_runs = self.runs
        app.state.paper = self.paper
        app.state.paper_strategies = self.paper_strategies
        app.state.identity = Identity(self.db)
        app.state.station_history = SimpleNamespace(calendar=CALENDAR)
        app.state.evolution = None
        app.state.warehouse = None
        app.state.market_research = None
        app.state.catalog_sync = None
        app.state.local_research = SimpleNamespace(model_settings=ModelSettings(None, use_environment=False))
        self.client = TestClient(app)
        self.addCleanup(self.client.close)
        self.owner = str(uuid4())
        self.headers = {"X-FireWatch-Client": self.owner, "Origin": "http://127.0.0.1:5173"}
        self.params = {"account": "one"}

    def tearDown(self):
        self.client.close()
        for name, value in self.previous.items():
            if value is None and hasattr(app.state, name):
                delattr(app.state, name)
            else:
                setattr(app.state, name, value)
        self.db.close()

    def _create_and_run(self, body):
        body = dict(body)
        body["auto_start"] = True
        response = self.client.post(f"{BASE}/campaigns", json=body, headers=self.headers, params=self.params)
        self.assertEqual(response.status_code, 201, response.text)
        cid = response.json()["campaign"]["id"]
        response = self.client.post(f"{BASE}/campaigns/{cid}/start", json={"wait": True},
                                    headers=self.headers, params=self.params)
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def test_full_closed_loop_three_generations_lineage_and_memory_feedback(self):
        body = make_body(min_trades=0, max_gens=3, per_gen=3)
        detail = self._create_and_run(body)
        camp = detail["campaign"]
        self.assertEqual(camp["status"], "completed", camp.get("error"))
        self.assertEqual(camp["completed_generations"], 3)
        self.assertEqual(len(detail["hypotheses"]), 9)
        gen2 = [h for h in detail["hypotheses"] if h["generation"] == 2]
        gen3 = [h for h in detail["hypotheses"] if h["generation"] == 3]
        self.assertTrue(gen2 and gen3)
        gen_by_id = {h["id"]: h for h in detail["hypotheses"]}
        for hyp in gen2 + gen3:
            self.assertIsNotNone(hyp["parent_id"], "generation >= 2 hypotheses must link to parent lineage")
            self.assertLess(gen_by_id[hyp["parent_id"]]["generation"], hyp["generation"])
            self.assertTrue(hyp["falsification"])
        self.assertTrue(all(h["generator"] == "heuristic" for h in detail["hypotheses"]))
        self.assertTrue(any(h["status"] == "gate_passed" for h in detail["hypotheses"]))
        self.assertIsNotNone(camp["champion_id"])
        self.assertEqual(len(detail["edges"]), 6)
        for hyp in detail["hypotheses"]:
            if hyp["backtest_run_id"]:
                run = self.client.get(f"/api/research/portfolio-backtests/{hyp['backtest_run_id']}",
                                      headers=self.headers, params=self.params)
                self.assertEqual(run.status_code, 200, run.text)
        self.assertGreaterEqual(len(detail["memories"]), 1)
        self.assertTrue(all(m["evidence"].get("windows") for m in detail["memories"]))
        roles = {r["id"]: r for r in detail["roles"]}
        self.assertEqual(roles["validator"]["effective_mode"], "deterministic")
        self.assertEqual(roles["alpha"]["effective_mode"], "heuristic_fallback")

        # Default manual gate: nothing auto-deployed, and non-gate-passed strategies cannot be promoted.
        self.assertEqual(detail["summary_counts"]["deployed"], 0)
        self.assertEqual(self.paper_strategies.list(self.owner, "one"), [])

        # Strict failing gate yields zero champions and failure-mode memories; promotion refused.
        strict = make_body(min_trades=1000, max_gens=2, per_gen=2)
        strict["config"]["gate"]["min_oos_return_pct"] = 0
        failed_detail = self._create_and_run(strict)
        self.assertEqual(failed_detail["campaign"]["status"], "completed")
        self.assertIsNone(failed_detail["campaign"]["champion_id"], str(failed_detail["campaign"]))
        self.assertTrue(all(h["status"] in ("gate_failed", "error") for h in failed_detail["hypotheses"]), str([(h["generation"], h["status"]) for h in failed_detail["hypotheses"]]))
        gen2_failed = [h for h in failed_detail["hypotheses"] if h["generation"] == 2]
        self.assertTrue(gen2_failed and all(h["parent_id"] is not None for h in gen2_failed), str([(h["generation"], h["parent_id"]) for h in failed_detail["hypotheses"]]))
        self.assertTrue(any(m["failure_mode"] == "insufficient_trades" for m in failed_detail["memories"]), str([(m["failure_mode"], m["evidence"]) for m in failed_detail["memories"]]))
        cand = next(h for h in failed_detail["hypotheses"] if h["status"] == "gate_failed")
        refused = self.client.post(f"{BASE}/campaigns/{failed_detail['campaign']['id']}/promote",
                                   json={"hypothesis_id": cand["id"]}, headers=self.headers, params=self.params)
        self.assertEqual(refused.status_code, 422)

        # Owner isolation across local client ids.
        other_headers = {"X-FireWatch-Client": str(uuid4())}
        other_view = self.client.get(f"{BASE}/campaigns/{camp['id']}", headers=other_headers, params=self.params)
        self.assertEqual(other_view.status_code, 404)
        other_overview = self.client.get(f"{BASE}/overview", headers=other_headers, params=self.params)
        self.assertEqual(other_overview.json()["campaigns"], [])

    def test_manual_promote_publishes_version_and_deploys_paper_idempotently(self):
        body = make_body(min_trades=0, max_gens=1, per_gen=4)
        detail = self._create_and_run(body)
        cid = detail["campaign"]["id"]
        candidate = next(h for h in detail["hypotheses"] if h["status"] == "gate_passed")
        promote_url = f"{BASE}/campaigns/{cid}/promote"
        first = self.client.post(promote_url, json={"hypothesis_id": candidate["id"]},
                                 headers=self.headers, params=self.params)
        self.assertEqual(first.status_code, 200, first.text)
        payload = first.json()
        self.assertEqual(payload["definition"]["revision"], 1)
        self.assertIsNotNone(payload["paper_strategy"])
        ps_id = payload["paper_strategy"]["id"]

        second = self.client.post(promote_url, json={"hypothesis_id": candidate["id"]},
                                  headers=self.headers, params=self.params)
        self.assertEqual(second.status_code, 200, second.text)
        self.assertEqual(second.json()["paper_strategy"]["id"], ps_id)
        self.assertEqual(len(self.paper_strategies.list(self.owner, "one")), 1)

        defs = self.runs.definitions.list(self.owner, "one")
        self.assertEqual(len(defs), 1)
        self.assertEqual(defs[0]["spec"], candidate["spec"])

        sync = self.client.post(f"{BASE}/campaigns/{cid}/sync-paper", json={},
                                headers=self.headers, params=self.params)
        self.assertEqual(sync.status_code, 200, sync.text)
        self.assertIn(ps_id, sync.json()["snapshots"])

        overview = self.client.get(f"{BASE}/overview", headers=self.headers, params=self.params)
        self.assertEqual(len(overview.json()["campaigns"]), 1)
        other_del = self.client.delete(f"{BASE}/campaigns/{cid}", headers={"X-FireWatch-Client": str(uuid4())}, params=self.params)
        self.assertEqual(other_del.status_code, 404)
        deleted = self.client.delete(f"{BASE}/campaigns/{cid}", headers=self.headers, params=self.params)
        self.assertEqual(deleted.status_code, 200, deleted.text)
        self.assertEqual(self.runs.definitions.list(self.owner, "one")[0]["id"], payload["definition"]["id"])
        self.assertEqual(len(self.paper_strategies.list(self.owner, "one")), 1)
        gone = self.client.get(f"{BASE}/campaigns/{cid}", headers=self.headers, params=self.params)
        self.assertEqual(gone.status_code, 404)

    def test_campaign_accepts_stock_names_and_rejects_unknown_names(self):
        body = make_body(min_trades=0, max_gens=1, per_gen=1)
        body["symbols"] = ["日照港", "上港集团"]
        created = self.client.post(f"{BASE}/campaigns", json=body, headers=self.headers, params=self.params)
        self.assertEqual(created.status_code, 201, created.text)
        camp = created.json()["campaign"]
        self.assertEqual(camp["symbols"], ["sh600017", "sh600018"])
        self.assertEqual(camp["names"], {"sh600017": "日照港", "sh600018": "上港集团"})
        bad = make_body(min_trades=0, max_gens=1, per_gen=1)
        bad["symbols"] = ["完全不存在的名称XYZ"]
        rejected = self.client.post(f"{BASE}/campaigns", json=bad, headers=self.headers, params=self.params)
        self.assertEqual(rejected.status_code, 422)
        self.assertIn("完全不存在的名称XYZ", rejected.json()["detail"])

    def test_role_settings_and_input_validation(self):
        ok = self.client.put(f"{BASE}/roles/alpha", json={"reasoning_effort": "medium", "use_model": True},
                             headers=self.headers, params=self.params)
        self.assertEqual(ok.status_code, 200, ok.text)
        bad_effort = self.client.put(f"{BASE}/roles/alpha", json={"reasoning_effort": "ultra"},
                                     headers=self.headers, params=self.params)
        self.assertEqual(bad_effort.status_code, 422)
        pure_role = self.client.put(f"{BASE}/roles/validator", json={"use_model": True},
                                    headers=self.headers, params=self.params)
        self.assertEqual(pure_role.status_code, 422)
        bad_origin = self.client.get(f"{BASE}/overview", headers={**self.headers, "Origin": "https://evil.example"},
                                     params=self.params)
        self.assertEqual(bad_origin.status_code, 403)
        bad_symbol = make_body(min_trades=0, max_gens=1)
        bad_symbol["symbols"] = ["AAPL"]
        rejected = self.client.post(f"{BASE}/campaigns", json=bad_symbol, headers=self.headers, params=self.params)
        self.assertEqual(rejected.status_code, 422)


if __name__ == "__main__":
    unittest.main()
