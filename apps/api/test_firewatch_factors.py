import math
import unittest

from firewatch_factors import (FACTOR_CATALOG, atr, bollinger, ema, entry_signal, exit_signal, factor_snapshot,
                               macd, rsi, sma, strategy_catalog, strategy_definition)


def rows(closes, volume=100):
    return [{"date": f"2026-01-{index + 1:02d}", "open": close - .2, "high": close + 1,
             "low": close - 1, "close": close, "volume": volume} for index, close in enumerate(closes)]


class IndicatorTests(unittest.TestCase):
    def test_moving_averages_macd_and_rsi_use_warmup_and_wilder_rules(self):
        values = list(range(1, 41))
        self.assertEqual(sma(values, 5)[3], None)
        self.assertEqual(sma(values, 5)[4], 3)
        self.assertEqual(ema(values, 12)[10], None)
        self.assertEqual(ema(values, 12)[11], 6.5)
        dif, dea, histogram = macd(values)
        self.assertAlmostEqual(dif[-1], 7)
        self.assertAlmostEqual(dea[-1], 7)
        self.assertAlmostEqual(histogram[-1], 0)
        self.assertEqual(rsi(values, 14)[13], None)
        self.assertEqual(rsi(values, 14)[-1], 100)
        self.assertEqual(rsi(list(reversed(values)), 14)[-1], 0)
        self.assertEqual(rsi([10] * 30, 14)[-1], 50)

    def test_bollinger_atr_and_factor_snapshot_cover_common_factor_families(self):
        sample = rows(list(range(1, 31)))
        middle, upper, lower = bollinger(list(range(1, 21)))
        self.assertEqual(middle[-1], 10.5)
        deviation = math.sqrt(sum((value - 10.5) ** 2 for value in range(1, 21)) / 20)
        self.assertAlmostEqual(upper[-1], 10.5 + 2 * deviation)
        self.assertAlmostEqual(lower[-1], 10.5 - 2 * deviation)
        self.assertEqual(atr(sample)[-1], 2)
        factors = factor_snapshot(sample)
        self.assertEqual(factors["date"], "2026-01-30")
        self.assertEqual(factors["rvol20"], 1)
        self.assertEqual(factors["obv"], 3000)
        self.assertEqual(factors["roc20"], (30 / 10 - 1) * 100)
        self.assertAlmostEqual(factors["atr14_pct"], 2 / 30 * 100)
        self.assertIn("macd_dif", factors)
        self.assertIn("kdj_j", factors)
        self.assertIn("cci14", factors)
        self.assertIn("adx14", factors)
        self.assertGreaterEqual(len(FACTOR_CATALOG), 20)


class StrategyDefinitionTests(unittest.TestCase):
    def test_catalog_and_defaults_describe_three_executable_new_templates(self):
        catalog = strategy_catalog()
        self.assertEqual(set(catalog), {"breakout", "ma_cross", "rsi_reversion", "boll_reversion"})
        self.assertEqual(strategy_definition(None), {"template": "breakout", "parameters": {}})
        self.assertEqual(strategy_definition({"template": "ma_cross"}),
                         {"template": "ma_cross", "parameters": {"fast": 12, "slow": 26}})
        self.assertEqual(strategy_definition({"template": "rsi_reversion"}),
                         {"template": "rsi_reversion", "parameters": {"period": 14, "oversold": 30, "exit_rsi": 50}})
        self.assertEqual(strategy_definition({"template": "boll_reversion"}),
                         {"template": "boll_reversion", "parameters": {"period": 20, "multiple": 2}})

    def test_invalid_templates_and_parameters_are_rejected(self):
        invalid = [
            {"template": "unknown"},
            {"template": "ma_cross", "parameters": {"fast": 26, "slow": 12}},
            {"template": "ma_cross", "parameters": {"fast": True}},
            {"template": "rsi_reversion", "parameters": {"oversold": 60}},
            {"template": "rsi_reversion", "parameters": {"exit_rsi": 20}},
            {"template": "boll_reversion", "parameters": {"multiple": 0}},
            {"template": "boll_reversion", "parameters": {"unknown": 2}},
            {"template": "breakout", "parameters": {"fast": 12}},
        ]
        for body in invalid:
            with self.subTest(body=body), self.assertRaises(ValueError):
                strategy_definition(body)


class TemplateSignalTests(unittest.TestCase):
    def test_ema_entry_requires_a_fresh_zero_cross_and_exit_uses_the_opposite_cross(self):
        strategy = strategy_definition({"template": "ma_cross"})
        crossed = {"close": 12, "macd_dif": .2, "previous_macd_dif": -.1}
        self.assertEqual(entry_signal(crossed, strategy), (True, "DIF 上穿零轴 · EMA12/EMA26"))
        self.assertEqual(entry_signal({**crossed, "previous_macd_dif": .1}, strategy), (False, "未发生新的 DIF 上穿"))
        self.assertEqual(exit_signal({"macd_dif": -.1}, strategy), "DIF 跌破零轴")
        self.assertIsNone(exit_signal({"macd_dif": .1}, strategy))

    def test_rsi_and_bollinger_entries_and_exits_are_explicit(self):
        rsi = strategy_definition({"template": "rsi_reversion"})
        self.assertEqual(entry_signal({"rsi14": 25}, rsi), (True, "RSI14 ≤ 30 · 超卖观察"))
        self.assertEqual(entry_signal({"rsi14": 50}, rsi), (False, "RSI14 未进入超卖区"))
        self.assertEqual(exit_signal({"rsi14": 55}, rsi), "RSI14 回到 50")
        boll = strategy_definition({"template": "boll_reversion"})
        self.assertEqual(entry_signal({"close": 8, "boll_lower": 9}, boll),
                         (True, "收盘跌破 BOLL 下轨 · 均值回归观察"))
        self.assertEqual(exit_signal({"close": 11, "boll_middle": 10}, boll), "收盘回到 BOLL 中轨")
        self.assertIsNone(exit_signal({"close": 9, "boll_middle": 10}, boll))


if __name__ == "__main__":
    unittest.main()
