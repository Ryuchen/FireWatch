import sqlite3
import unittest
from uuid import uuid4

from fastapi import HTTPException

from firewatch_portfolio import PortfolioRuns, backtest_input, compare, freeze_history, symbols_for
from firewatch_strategy_definitions import strategy_spec
from test_firewatch_portfolio import CALENDAR, FIRST, NOW, SYMBOLS, bar, sample


class StrategyDefinitionsTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.db.row_factory = sqlite3.Row
        self.addCleanup(self.db.close)
        self.runs = PortfolioRuns(self.db)
        self.versions = self.runs.definitions
        self.draft = {"id": str(uuid4()), "base_revision": 0, "name": "港口突破", "spec": {},
                      "source": {"kind": "conversation", "thread_id": "thread1", "turn_id": "turn1",
                                 "title": "港口量能观察", "symbols": list(SYMBOLS)}}

    def publish(self, body):
        return self.versions.publish("local", "one", body, symbols_for)

    def test_publication_is_immutable_account_scoped_and_retryable(self):
        first = self.publish(self.draft)
        self.assertEqual(self.publish(self.draft), first)
        self.assertFalse(first["spec"]["require_complete_ranking"])
        ref = {"id": first["id"], "revision": 1}
        second_draft = {"id": first["id"], "base_revision": 1, "name": first["name"],
                        "spec": {"rules": {"hold_sessions": 1}}}
        second = self.publish(second_draft)
        self.assertEqual((second["revision"], second["source"]), (2, first["source"]))
        self.assertEqual(self.publish(second_draft), second)
        with self.assertRaises(HTTPException) as stale:
            self.publish({**second_draft, "name": "过期草稿"})
        self.assertEqual(stale.exception.status_code, 409)
        self.assertEqual(self.versions.get("local", "one", ref), first)
        self.assertEqual(self.versions.list("other", "one"), [])
        with self.assertRaises(HTTPException) as foreign:
            self.versions.get("local", "two", ref)
        self.assertEqual(foreign.exception.status_code, 404)
        with self.db:
            self.runs.delete_account("local", "one")
        self.assertEqual(self.versions.list("local", "one"), [])

    def test_invalid_fee_schedule_ranking_or_research_source_cannot_publish(self):
        for spec in ({"rules": {"positions": True}}, {"rules": {"sell_bps": 9999}},
                     {"rules": {"minimum_commission": -1}}, {"entry_day": "holiday"},
                     {"variant": "all", "require_complete_ranking": True}, {"plan": {"criteria": {"min_bullish": 0}}}):
            with self.subTest(spec=spec), self.assertRaises(ValueError):
                self.publish({**self.draft, "spec": spec})
        with self.assertRaises(ValueError):
            self.publish({**self.draft, "source": {**self.draft["source"], "symbols": ["sh000001"]}})
        self.assertFalse(self.versions.list("local", "one"))

    def test_strategy_templates_are_versioned_and_validated(self):
        for template in ("ma_cross", "rsi_reversion", "boll_reversion"):
            with self.subTest(template=template):
                saved = self.publish({**self.draft, "id": str(uuid4()), "spec": {"strategy": {"template": template}}})
                self.assertEqual(saved["spec"]["strategy"]["template"], template)
                self.assertEqual(self.versions.get("local", "one", {"id": saved["id"], "revision": 1}), saved)
        with self.assertRaises(ValueError):
            self.publish({**self.draft, "spec": {"strategy": {"template": "ma_cross", "parameters": {"fast": 30}}}})

    def test_sourced_sample_uses_original_stocks_even_with_a_larger_uploaded_file(self):
        version = self.publish(self.draft)
        payload = sample()
        payload["dataset"]["groups"] = [{"name": "另一个样本", "symbols": list(SYMBOLS)}]
        payload["symbols"] = [SYMBOLS[1]]
        config, _ = backtest_input(payload, CALENDAR, NOW, definition=version)
        self.assertEqual(list(config["names"]), [SYMBOLS[1]])
        self.assertNotIn("groups", config)
        with self.assertRaisesRegex(ValueError, "排名口径"):
            backtest_input({**payload, "require_complete_ranking": True}, CALENDAR, NOW, definition=version)

    def test_custom_signal_close_without_volume_and_schedule_are_evaluated_at_each_close(self):
        payload = sample()
        bars = payload["dataset"]["data"][SYMBOLS[0]]
        for basis in ("raw", "qfq"):
            next(row for row in bars[basis] if row["date"] == str(FIRST))["volume"] = 120
        payload["symbols"] = [SYMBOLS[0]]
        def replay(spec):
            profile = {"spec": strategy_spec(spec)}
            return compare(freeze_history(*backtest_input(payload, CALENDAR, NOW, definition=profile)))
        self.assertEqual(replay({})["variants"][1]["fills"], [])
        filters = {"plan": {"criteria": {"breakout": "close", "min_rvol": 1.1}}, "entry_day": "mon"}
        approved = replay(filters)
        self.assertEqual(approved["signals"][str(FIRST)][0]["state"], "breakout")
        self.assertEqual(approved["variants"][1]["fills"][0]["reason"], "收盘突破")
        excluded = replay({**filters, "entry_day": "tue"})["variants"][1]
        self.assertFalse(excluded["fills"])
        self.assertEqual(excluded["decisions"][0]["reason"], "非约定入场检查日")
        missing = replay({"require_complete_ranking": True, "plan": {"criteria": {"breakout": "close", "min_bullish": 1}}})
        self.assertIn(SYMBOLS[0], missing["rank_gaps"][str(FIRST)]["所选样本"])
        self.assertFalse(missing["variants"][1]["fills"])

    def test_fees_larger_than_trade_amount_block_entry_and_defer_exit(self):
        body = {**sample(), "capital": "22000"}
        rules = {"minimum_commission": 115000}
        def run(body):
            profile = {"spec": strategy_spec({"rules": rules})}
            return compare(freeze_history(*backtest_input(body, CALENDAR, NOW, definition=profile)))["variants"][1]
        rejected = run(body)
        self.assertFalse(rejected["fills"])
        self.assertIn("费用超过成交金额", [row["reason"] for row in rejected["decisions"]])
        # Buy 100 shares at 11.6; at 10.05 the sell minimum is larger than proceeds.
        for basis in ("raw", "qfq"):
            rows = body["dataset"]["data"][SYMBOLS[0]][basis]
            i = next(i for i, row in enumerate(rows) if row["date"] == "2026-11-10")
            rows[i] = bar("2026-11-10", 11.6, 10.2)
        body["capital"] = "24000"
        deferred = run(body)
        self.assertEqual([row["side"] for row in deferred["fills"]], ["buy"])
        self.assertTrue(any(row["state"] == "exit_deferred" and row["reason"] == "费用超过成交金额"
                            for row in deferred["decisions"]))
        self.assertEqual(deferred["stats"]["open_positions"], 1)

    def test_zero_volume_bar_cannot_fill_an_opening_order(self):
        body = sample()
        for rows in body["dataset"]["data"][SYMBOLS[0]].values():
            next(row for row in rows if row["date"] == "2026-11-10")["volume"] = 0
        result = compare(freeze_history(*backtest_input(body, CALENDAR, NOW, definition={"spec": strategy_spec({})})))
        self.assertFalse(result["variants"][1]["fills"])
        self.assertIn("当日无成交量", [row["reason"] for row in result["variants"][1]["decisions"]])
