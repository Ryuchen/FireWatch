"""Tests for the strategy robustness lab."""

import unittest

from firewatch_robustness import (grid_scenarios, robustness_config, run_grid, scenario_score,
                                   _safe_profit_factor, _safe_sharpe, _safe_win_rate)


class ConfigTests(unittest.TestCase):
    def setUp(self):
        self.spec = {"variant": "top"}

    def test_single_factor_grid(self):
        body = {"training_sessions": 20, "test_sessions": 5, "grid": {"hold_sessions": [3, 5, 10]}}
        config = robustness_config(body, self.spec, has_validation=True)
        self.assertEqual(config["grid"], {"hold_sessions": [3, 5, 10]})
        self.assertEqual(config["objective"], "sharpe")
        self.assertEqual(config["min_trades"], 5)

    def test_two_factor_grid(self):
        body = {"training_sessions": 20, "test_sessions": 5, "grid": {"hold_sessions": [3, 5], "position_pct": [5, 10]},
                "objective": "return_pct", "min_trades": 10, "truncated_tail_sessions": 5}
        config = robustness_config(body, self.spec, has_validation=True)
        self.assertEqual(config["grid"], {"hold_sessions": [3, 5], "position_pct": [5, 10]})
        self.assertEqual(config["objective"], "return_pct")
        self.assertEqual(config["min_trades"], 10)
        self.assertEqual(config["truncated_tail_sessions"], 5)

    def test_grid_size_limit(self):
        body = {"training_sessions": 20, "test_sessions": 5,
                "grid": {"hold_sessions": list(range(2, 9)), "position_pct": list(range(5, 35, 5))}}
        with self.assertRaisesRegex(ValueError, "不得超过 36"):
            robustness_config(body, self.spec, has_validation=True)

    def test_invalid_factor(self):
        body = {"training_sessions": 20, "test_sessions": 5, "grid": {"unknown": [1, 2]}}
        with self.assertRaisesRegex(ValueError, "不在可扫描范围内"):
            robustness_config(body, self.spec, has_validation=True)

    def test_missing_validation_window(self):
        body = {"training_sessions": 20, "test_sessions": 5, "grid": {"hold_sessions": [3, 5]}}
        with self.assertRaisesRegex(ValueError, "滚动验证区间"):
            robustness_config(body, self.spec, has_validation=False)

    def test_invalid_windows(self):
        for body in [
            {"training_sessions": 19, "test_sessions": 5, "grid": {"hold_sessions": [3, 5]}},
            {"training_sessions": 20, "test_sessions": 4, "grid": {"hold_sessions": [3, 5]}},
        ]:
            with self.assertRaisesRegex(ValueError, "训练窗至少 20"):
                robustness_config(body, self.spec, has_validation=True)

    def test_invalid_objective(self):
        body = {"training_sessions": 20, "test_sessions": 5, "grid": {"hold_sessions": [3, 5]}, "objective": "alpha"}
        with self.assertRaisesRegex(ValueError, "选择目标"):
            robustness_config(body, self.spec, has_validation=True)

    def test_integer_constraint(self):
        body = {"training_sessions": 20, "test_sessions": 5, "grid": {"hold_sessions": [3.5, 5]}}
        with self.assertRaisesRegex(ValueError, "超出范围或类型错误"):
            robustness_config(body, self.spec, has_validation=True)


class GridScenarioTests(unittest.TestCase):
    def test_single_factor(self):
        config = {"grid": {"hold_sessions": [3, 5, 10]}}
        self.assertEqual(grid_scenarios(config), [{"hold_sessions": 3}, {"hold_sessions": 5}, {"hold_sessions": 10}])

    def test_two_factor(self):
        config = {"grid": {"hold_sessions": [3, 5], "position_pct": [5, 10]}}
        scenarios = grid_scenarios(config)
        self.assertEqual(len(scenarios), 4)
        self.assertIn({"hold_sessions": 3, "position_pct": 5}, scenarios)
        self.assertIn({"hold_sessions": 5, "position_pct": 10}, scenarios)


class ScoreTests(unittest.TestCase):
    def _arm(self, pnl=0, return_pct=0, drawdown_pct=0, daily=None, fills=None):
        return {
            "stats": {"pnl": pnl, "return_pct": return_pct, "drawdown_pct": drawdown_pct},
            "daily": daily or [{"equity": 100}, {"equity": 100}],
            "fills": fills or [],
        }

    def test_pnl_objective(self):
        self.assertGreater(scenario_score(self._arm(pnl=10), "pnl"), scenario_score(self._arm(pnl=5), "pnl"))

    def test_return_pct_objective(self):
        self.assertGreater(scenario_score(self._arm(return_pct=10), "return_pct"),
                           scenario_score(self._arm(return_pct=5), "return_pct"))

    def test_drawdown_objective(self):
        self.assertGreater(scenario_score(self._arm(drawdown_pct=5), "max_drawdown_pct"),
                           scenario_score(self._arm(drawdown_pct=10), "max_drawdown_pct"))

    def test_sharpe_with_insufficient_data(self):
        self.assertEqual(scenario_score(self._arm(daily=[{"equity": 100}]), "sharpe"), float("-inf"))


class SafeMetricTests(unittest.TestCase):
    def test_safe_sharpe(self):
        daily = [{"equity": 100}, {"equity": 101}, {"equity": 102}]
        self.assertGreater(_safe_sharpe(daily), 0)

    def test_safe_profit_factor(self):
        fills = [{"side": "sell", "realized": 10}, {"side": "sell", "realized": -5}, {"side": "buy", "realized": 0}]
        self.assertEqual(_safe_profit_factor({"fills": fills}), 2.0)

    def test_safe_win_rate(self):
        fills = [{"side": "sell", "realized": 10}, {"side": "sell", "realized": -5}, {"side": "sell", "realized": 3}]
        self.assertAlmostEqual(_safe_win_rate({"fills": fills}), 200 / 3, places=10)


class RunGridTests(unittest.TestCase):
    def _make_history(self, sessions):
        return {
            "sessions": sessions,
            "capital": 100000,
            "definition": {"spec": {"variant": "top", "rules": {"hold_sessions": 5, "position_pct": 10, "lot": 100},
                                     "plan": {"criteria": {}}}},
            "instruments": {
                "sh000001": {
                    "raw": [{"date": day, "close": 100} for day in sessions],
                },
            },
        }

    def _replay_factory(self, trade_counts):
        counter = {"index": 0}

        def replay(history, signals, raw, *, top_only, engine, rules=None, plan=None):
            index = counter["index"]
            counter["index"] += 1
            count = trade_counts[index]
            return {
                "stats": {"pnl": count * 100, "return_pct": count, "drawdown_pct": 1},
                "daily": [{"date": day, "equity": 100000 + count * 100} for day in history["sessions"]],
                "fills": [{"side": "sell", "realized": 100, "symbol": "sh000001", "quantity": 100,
                           "amount": 10000, "fees": 10, "costs": {"commission": 5, "transfer": 2, "tax": 2, "slippage": 1}}
                          for _ in range(count)],
            }

        def build_signals(history, raw, plan=None):
            return {day: {"rows": []} for day in history["sessions"]}

        def attribute_fn(arm, raw, capital):
            return {"closed": len(arm["fills"])}

        return replay, build_signals, attribute_fn, counter

    def test_selects_highest_score_and_runs_test(self):
        sessions = [f"2024-01-{day:02d}" for day in range(1, 31)]
        history = self._make_history(sessions)
        saved = {"id": "run-1", "input_hash": "hash", "engine": 1}
        config = {
            "variant": "top", "training_sessions": 20, "test_sessions": 5,
            "grid": {"hold_sessions": [3, 5]}, "objective": "pnl", "min_trades": 1,
        }
        # 2 training replays (one per scenario) + 1 test replay
        replay, build_signals, attribute_fn, counter = self._replay_factory([1, 5, 10])
        report = run_grid(history, saved, config, replay_module={"replay": replay, "build_signals": build_signals},
                          attribute_fn=attribute_fn)
        self.assertEqual(report["selected"]["change"], {"hold_sessions": 5})
        self.assertEqual(report["test_stats"]["pnl"], 1000)
        self.assertEqual(counter["index"], 3)

    def test_min_trades_filter(self):
        sessions = [f"2024-01-{day:02d}" for day in range(1, 31)]
        history = self._make_history(sessions)
        saved = {"id": "run-1", "input_hash": "hash", "engine": 1}
        config = {
            "variant": "top", "training_sessions": 20, "test_sessions": 5,
            "grid": {"hold_sessions": [3, 5]}, "objective": "pnl", "min_trades": 5,
        }
        replay, build_signals, attribute_fn, _ = self._replay_factory([1, 3, 1, 3, 10])
        with self.assertRaisesRegex(ValueError, "没有参数组合"):
            run_grid(history, saved, config, replay_module={"replay": replay, "build_signals": build_signals},
                     attribute_fn=attribute_fn)


if __name__ == "__main__":
    unittest.main()
