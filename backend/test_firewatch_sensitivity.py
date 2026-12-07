import sqlite3
import unittest
from copy import deepcopy
from datetime import datetime
from gzip import compress
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

from firewatch_accounts import Identity
from firewatch_portfolio import PortfolioRuns, backtest_input, compare, digest, encoded, freeze_history, router, study_replay
from firewatch_sensitivity import attribute, experiment_config, scenario_rules
from firewatch_sources import CN
from firewatch_strategy_definitions import strategy_spec
from test_firewatch_portfolio import CALENDAR, FIRST, NOW, SYMBOLS, extended_sample, grouped_sample, sample


def source(payload=None, spec=None, now=NOW):
    profile = {"id": str(uuid4()), "name": "港口策略", "revision": 1, "spec": strategy_spec(spec)} if spec is not None else None
    frozen = freeze_history(*backtest_input(payload or sample(), CALENDAR, now, definition=profile))
    return frozen, {**compare(frozen), "id": "test-run"}


class SensitivityTests(unittest.TestCase):
    def test_only_one_changed_factor_original_matches_including_legacy_zero_volume(self):
        body = grouped_sample(overlap=True)
        for rows in body["dataset"]["data"][SYMBOLS[0]].values():
            next(row for row in rows if row["date"] == "2026-11-10")["volume"] = 0
        h, saved = source(body)
        config = {"variant": "top", "levels": {"position_pct": [5, 10], "commission_multiple": [2, 1, 2],
                                               "hold_sessions": [1], "min_rvol": [5]}}
        report, trace = study_replay(h, saved, config)
        self.assertIsNone(trace)
        rows = report["scenarios"]
        self.assertEqual(len(rows), 5)
        self.assertEqual(rows[0]["result_hash"], digest(saved["variants"][1]))
        self.assertEqual([r["change"] for r in rows], [{}, {"hold_sessions": 1}, {"position_pct": 5},
                                                        {"min_rvol": 5}, {"commission_multiple": 2}])
        self.assertEqual(rows[0]["stocks"][0]["symbol"], SYMBOLS[0])
        self.assertEqual(len(rows[0]["stocks"]), 1)  # winner belongs to both concepts, one wallet holding
        self.assertEqual(rows[0]["stocks"][0]["net"], saved["variants"][1]["fills"][-1]["realized"])
        self.assertEqual(rows[0]["stats"]["buys"], 1)
        self.assertEqual(rows[2]["stats"]["buys"], 1)  # a scenario must retain the legacy execution contract
        self.assertEqual(rows[3]["stocks"], [])
        self.assertIsNone(rows[3]["largest_share_pct"])
        self.assertEqual(report, study_replay(h, saved, report["config"])[0])
        _, trace = study_replay(h, saved, config, trace_index=3)
        self.assertTrue(any(row["state"] == "entry_filtered" for row in trace["decisions"]))
        self.assertNotEqual(trace["strategy_version"], saved["variants"][1]["strategy_version"])
        self.assertEqual(h.get("definition"), None)

    def test_commission_floor_can_change_affordability_and_slippage_does_not_change_tax_rate(self):
        h, saved = source({**sample(), "capital": "10360"})
        report, _ = study_replay(h, saved, {"levels": {"commission_multiple": [2], "slippage_bps": [0]}})
        baseline, twice, no_slip = report["scenarios"]
        self.assertEqual(baseline["stocks"][0]["buys"], 1)
        self.assertEqual(twice["stats"]["buys"], 0)
        self.assertEqual(twice["stats"]["fees"], 0)
        self.assertEqual(no_slip["stats"]["buys"], 1)
        self.assertEqual(no_slip["stats"]["pnl"] - baseline["stats"]["pnl"], baseline["costs"]["slippage"])
        self.assertEqual(no_slip["costs"]["tax"], baseline["costs"]["tax"])
        spec = strategy_spec({"rules": {"minimum_commission": 501}})
        actual, _ = scenario_rules(spec, {"commission_multiple": .5})
        self.assertEqual((actual["minimum_commission"], actual["buy_bps"]), (251, 1.25))
        self.assertEqual(actual["sell_tax_bps"], spec["rules"]["sell_tax_bps"])

    def test_open_lot_uses_last_known_raw_close_and_keeps_realized_and_unrealized_separate(self):
        body = {**sample(), "end": "2026-11-12"}
        for rows in body["dataset"]["data"][SYMBOLS[0]].values():
            rows[:] = [bar for bar in rows if bar["date"] != "2026-11-12"]
        h, saved = source(body)
        report, _ = study_replay(h, saved, {"levels": {"commission_multiple": [2]}})
        expected = saved["variants"][1]
        row = report["scenarios"][0]["stocks"][0]
        self.assertEqual((row["mark_date"], row["mark"]), ("2026-11-11", 10.2))
        self.assertEqual(row["market_value"], expected["daily"][-1]["market_value"])
        self.assertEqual((row["realized"], row["unrealized"]), (0, expected["stats"]["pnl"]))
        self.assertEqual(row["contribution_pp"], expected["stats"]["return_pct"])
        # A later re-entry in the same symbol combines a closed lot and the still-open lot.
        original_buy = expected["fills"][0]
        sold_amount = original_buy["amount"] + 15000
        sell = {**original_buy, "side": "sell", "amount": sold_amount, "realized": 15000 - 2 * original_buy["fees"]}
        added = sell["realized"]
        arm = {**expected, "fills": [original_buy, sell, original_buy],
               "stats": {**expected["stats"], "pnl": row["net"] + added, "fees": row["fees"] * 3}}
        raw = {SYMBOLS[0]: {row["mark_date"]: {"close": row["mark"]}, "2026-11-13": {"close": 80}}}
        result = attribute(arm, raw, h["capital"])["stocks"][0]
        self.assertEqual((result["realized"], result["unrealized"], result["quantity"]), (added, row["net"], row["quantity"]))

    def test_named_strict_complete_and_validation_comparators_are_frozen(self):
        body = grouped_sample()
        for rows in body["dataset"]["data"][SYMBOLS[0]].values():
            rows[:] = [bar for bar in rows if bar["date"] != str(FIRST)]
        h, saved = source(body, {"variant": "top", "require_complete_ranking": True})
        config = {"levels": {"hold_sessions": [1]}}
        report, trace = study_replay(h, saved, config, trace_index=1)
        self.assertEqual(report["scenarios"][0]["result_hash"], digest(saved["variants"][1]))
        self.assertIn("rank_unverified", [row["state"] for row in trace["decisions"]])
        with self.assertRaises(ValueError):
            study_replay(h, saved, {**config, "variant": "all"})
        h, saved = source(extended_sample(), now=datetime(2026, 12, 1, 16, tzinfo=CN))
        report, _ = study_replay(h, saved, {**config, "period": "validation", "variant": "all"})
        self.assertEqual(report["start"], saved["walk_forward"]["folds"][0]["test_start"])
        self.assertEqual(report["benchmark_pct"], saved["walk_forward"]["benchmark_pct"])
        self.assertEqual(report["scenarios"][0]["result_hash"], digest(saved["walk_forward"]["alternatives"][0]))
        self.assertEqual(report["scenarios"][0]["stats"]["buys"], 0)

    def test_compare_both_coverage_policies_without_changing_the_saved_default(self):
        body = grouped_sample()
        for rows in body["dataset"]["data"][SYMBOLS[0]].values():
            rows[:] = [bar for bar in rows if bar["date"] != str(FIRST)]
        for strict in (False, True):
            with self.subTest(strict=strict):
                h, saved = source(body, {"require_complete_ranking": strict})
                other, counterpart = source(body, {"require_complete_ranking": not strict})
                config = {"variant": "top", "compare_coverage": True}
                report, trace = study_replay(h, saved, config, trace_index=1)
                base, changed = report["scenarios"]
                self.assertEqual(base["result_hash"], digest(saved["variants"][1]))
                self.assertEqual(changed["change"], {"complete_ranking": not strict})
                self.assertEqual(changed["result_hash"], digest(counterpart["variants"][1]))
                self.assertEqual(trace["fills"], counterpart["variants"][1]["fills"])
                complete = base if strict else changed
                _, full_trace = study_replay(h, saved, config, trace_index=complete["index"])
                self.assertEqual(complete["incomplete_rank_days"], 1)
                self.assertEqual(full_trace["rank_gaps"], {str(FIRST): {"港口": [SYMBOLS[0]]}})
                self.assertEqual(complete["rank_gaps_hash"], digest(full_trace["rank_gaps"]))
                self.assertEqual(bool(h.get("ranking_policy")), strict)
                self.assertNotEqual(bool(other.get("ranking_policy")), strict)
        h, saved = source(body)
        for invalid in ({"variant": "all", "compare_coverage": True}, {"compare_coverage": "false"}):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                study_replay(h, saved, invalid)

    def test_missing_corporate_action_prices_only_the_unaffected_scenarios(self):
        body = sample()
        for quote in body["dataset"]["data"][SYMBOLS[0]]["qfq"]:
            if quote["date"] >= "2026-11-12":
                for key in ("open", "high", "low", "close"):
                    quote[key] -= 1
        h, saved = source(body, {"rules": {"hold_sessions": 1}})
        report, _ = study_replay(h, saved, {"levels": {"hold_sessions": [3], "commission_multiple": [2]}})
        baseline, unknown, cost = report["scenarios"]
        self.assertEqual(baseline["result_hash"], digest(saved["variants"][1]))
        self.assertIn("权益事件", unknown["unavailable"])
        self.assertNotIn("stats", unknown)
        self.assertEqual(cost["stats"]["sells"], 1)

    def test_reject_invalid_settings_before_replay_and_detect_drift_in_source(self):
        spec = strategy_spec({})
        for levels in ({}, {"position_pct": [10]}, {"typo": [2]}, {"hold_sessions": [1.1]}, {"hold_sessions": [True]},
                       {"commission_multiple": ["2"]}, {"min_rvol": [float("nan")]}, {"slippage_bps": [-1]},
                       {"hold_sessions": list(range(1, 8))}, {k: list(range(4, 10)) for k in
                         ("position_pct", "min_rvol", "commission_multiple", "slippage_bps")}):
            with self.subTest(levels=levels), self.assertRaises(ValueError):
                experiment_config({"levels": levels}, spec, False)
        h, saved = source()
        for body in ({"levels": {"slippage_bps": [9999]}}, {"levels": {"position_pct": [11]}, "period": "validation"}):
            with self.subTest(body=body), patch("firewatch_portfolio.build_signals") as build, self.assertRaises(ValueError):
                study_replay(h, saved, body)
            build.assert_not_called()
        changed = deepcopy(saved)
        changed["variants"][1]["daily"][-1]["cash"] += 1
        with self.assertRaises(HTTPException) as conflict:
            study_replay(h, changed, {"levels": {"hold_sessions": [1]}})
        self.assertEqual(conflict.exception.status_code, 409)


class StudyApiTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:", check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.addCleanup(self.db.close)
        self.store = PortfolioRuns(self.db)
        app = FastAPI()
        app.include_router(router)
        app.state.portfolio_runs = self.store
        app.state.identity = Identity(self.db)
        app.state.station_history = SimpleNamespace(calendar=CALENDAR)
        self.client = TestClient(app)
        self.addCleanup(self.client.close)
        self.owner = str(uuid4())
        self.headers = {"X-FireWatch-Client": self.owner}
        self.params = {"account": "one"}
        self.request_args = {"headers": self.headers, "params": self.params}
        base = "/api/research/portfolio-backtests"
        response = self.client.post(base, json=sample(), **self.request_args)
        self.assertEqual(response.status_code, 200, response.text)
        self.run = response.json()
        self.path = base + "/" + self.run["id"] + "/sensitivity"

    def test_archive_retries_owner_checks_trace_verification_and_deletion(self):
        def create(levels):
            response = self.client.post(self.path, json={"levels": levels}, **self.request_args)
            self.assertEqual(response.status_code, 200, response.text)
            return response.json()
        saved = create({"hold_sessions": [3, 5, 1, 5]})
        self.assertEqual(saved, create({"hold_sessions": [1, 5]}))
        self.assertEqual(len(self.client.get(self.path, **self.request_args).json()), 1)
        path = self.path + "/" + saved["id"]
        self.assertEqual(self.client.get(path, **self.request_args).json(), saved)
        self.assertTrue(self.client.post(path + "/verify", **self.request_args).json()["verified"])
        trace = self.client.post(path + "/trace/0", **self.request_args).json()
        self.assertEqual(trace["fills"], self.run["variants"][1]["fills"])
        self.assertEqual(self.client.post(path + "/trace/3", **self.request_args).status_code, 404)
        for params, headers in (({"account": "two"}, self.headers), (self.params, {"X-FireWatch-Client": str(uuid4())})):
            for url, method in ((self.path, "get"), (path, "get"), (path + "/trace/0", "post"), (path + "/verify", "post")):
                self.assertEqual(getattr(self.client, method)(url, params=params, headers=headers).status_code, 404)
        changed = {k: v for k, v in saved.items() if k not in ("id", "created")}
        changed["scenarios"][1]["stats"]["pnl"] += 1
        with self.db:
            self.db.execute("UPDATE portfolio_sensitivity SET result=?", (compress(encoded(changed)),))
        self.assertFalse(self.client.post(path + "/verify", **self.request_args).json()["verified"])
        self.assertEqual(self.client.post(path + "/trace/1", **self.request_args).status_code, 409)
        with self.db:
            self.store.delete_account(self.owner, "one")
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM portfolio_sensitivity").fetchone()[0], 0)
        self.assertEqual(self.client.get(path, **self.request_args).status_code, 404)

    def test_parent_deleted_during_computation_cannot_publish_orphaned_study(self):
        async def delete_after_compute(function):
            result = function()
            with self.db:
                self.store.delete_account(self.owner, "one")
            return result
        with patch("firewatch_portfolio.run_in_threadpool", new=delete_after_compute):
            res = self.client.post(self.path, json={"levels": {"commission_multiple": [2]}}, **self.request_args)
        self.assertEqual(res.status_code, 404)
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM portfolio_sensitivity").fetchone()[0], 0)
