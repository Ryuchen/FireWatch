from datetime import datetime, timezone
import json
import unittest
from unittest.mock import patch

from firewatch_models import ModelConfig
from firewatch_station import (compile_report, market_metrics, model_readout, read_scope,
                               session_references, value_portfolio)


def bar(stamp, close, volume=100):
    return {"time": stamp, "close": close, "high": close + 1, "low": close - 1, "volume": volume}


class StationTests(unittest.IsolatedAsyncioTestCase):
    def test_prices_and_volume_use_the_prior_twenty_completed_bars(self):
        rows = [bar(f"2026-11-{part:02}", 21, 100) for part in range(1, 21)] + [bar("2026-11-21", 25, 200)]
        result = market_metrics(rows, "public-data")
        self.assertEqual(result["date"], "2026-11-21")
        self.assertEqual(result["range_high"], 22)
        self.assertEqual(result["previous"], 21)
        self.assertEqual(result["volume_ratio"], 2)
        self.assertNotIn("range_high", market_metrics(rows[-10:], "public-data"))

    def test_portfolio_marks_from_aligned_sessions_and_keeps_currencies_separate(self):
        paper = {"wallets": [{"currency": "CNY", "cash": 10000, "initial": 50000, "realized": -120},
                             {"currency": "USD", "cash": 8000, "initial": 20000, "realized": 0}],
                 "positions": [{"currency": "CNY", "symbol": "sz002815", "quantity": 10, "basis": 12500},
                               {"currency": "CNY", "symbol": "sz002463", "quantity": 1, "basis": 500},
                               {"currency": "USD", "symbol": "AAPL", "quantity": 2, "basis": 12000}]}
        rows = {"sh000300": {"date": "2026-11-27", "previous_date": "2026-11-26"},
                "sz002815": {"date": "2026-11-27", "previous_date": "2026-11-26", "close": 10.5, "previous": 10},
                "sz002463": {"date": "2026-11-26", "close": 5.5},
                "IXIC": {"date": "2026-11-26", "previous_date": "2026-11-25"},
                "AAPL": {"date": "2026-11-26", "previous_date": "2026-11-21", "close": 75, "previous": 74}}
        references = session_references(rows, ["CNY", "USD"])
        wallets, positions, risks = value_portfolio(paper, rows, references, {"sz002815": {"id": 42}})
        self.assertIsNone(wallets[0]["equity"])
        self.assertEqual(wallets[0]["daily_move"], 500)
        self.assertEqual(wallets[0]["priced"], 1)
        self.assertEqual(wallets[1]["equity"], 23000)
        self.assertEqual(wallets[1]["total_return"], 3000)
        self.assertIsNone(wallets[1]["daily_move"])
        self.assertEqual(positions[1]["fill_id"], 42)
        self.assertEqual({item["code"] for item in risks}, {"coverage", "drawdown", "concentration", "daily_gap"})

    def test_post_close_breadth_excludes_assets_without_matching_reference_days(self):
        now = datetime(2026, 11, 28, tzinfo=timezone.utc)
        report = compile_report("post", ["PCB"], ["sz002815"], {"wallets": [], "positions": [], "fills": []},
            {"sz002815": {"date": "2026-11-27", "close": 12, "previous": 10, "previous_date": "2026-11-26"},
             "sz002463": {"date": "2026-11-27", "close": 9, "previous": 10, "previous_date": "2026-11-25"}},
            {"CNY": {"date": "2026-11-27", "previous_date": "2026-11-26"}}, {},
            ["sz002815", "sz002463", "sz300476", "sz002916", "sh688183", "sh603228"], now)
        self.assertEqual(report["sectors"][0]["covered"], 1)
        self.assertEqual(report["sectors"][0]["average"], 20)
        self.assertIsNone(report["observations"][1]["change_pct"])
        self.assertEqual(report["observations"][0]["symbol"], "sz002815")

    def test_scope_normalizes_watch_and_rejects_invalid_filters(self):
        kind, boards, watch, daily, model = read_scope({"kind": "pre", "boards": ["PCB", "PCB"], "watch": ["002815.SZ", "002815"]})
        self.assertEqual((kind, boards, watch, daily, model), ("pre", ["PCB"], ["sz002815"], True, False))
        for extra in ({"boards": [["PCB"]]}, {"watch": ["002815.SH"]}, {"model": "true"}):
            with self.assertRaises(ValueError):
                read_scope({"kind": "pre", **extra})

    async def test_model_input_excludes_paper_data_and_held_only_symbols(self):
        first = {"symbol": "sz002815", "date": "2026-11-27", "aligned": True, "close": 12, "held": True,
                 "change_pct": 1, "range_low": 10, "range_high": 14, "volume_ratio": 1.2, "boards": [], "fill_id": 452}
        report = {"observations": [first, {**first, "symbol": "AAPL"}], "sectors": [], "wallets": [{"cash": 336521}],
                  "fills": [{"note": "private", "id": 452}]}
        captured = []

        async def provider(client, config, instructions, text):
            self.assertIn("正在使用的 BROKE 指令。", instructions)
            captured.append(json.loads(text))
            yield "试验解读"

        with patch("firewatch_station.stream_model", provider):
            config = ModelConfig("custom", "https://sample.invalid", "sample", "")
            output = await model_readout(config, "post", ["sz002815"], [], report, "正在使用的 BROKE 指令。")
        self.assertEqual(output["status"], "done")
        self.assertEqual([row["symbol"] for row in captured[0]["market"]], ["sz002815"])
        self.assertNotIn("held", captured[0]["market"][0])
        self.assertNotIn("fill_id", captured[0]["market"][0])
        self.assertNotIn("wallets", captured[0])
        self.assertNotIn("fills", captured[0])
