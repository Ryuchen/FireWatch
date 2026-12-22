import math
import unittest

from firewatch_performance import VERSION, attach_performance, performance_report


CAPITAL = 100_000_00
SESSIONS = ["2026-01-30", "2026-02-02", "2026-02-03", "2026-02-04"]


def daily(equities, days=SESSIONS):
    return [{"date": day, "equity": equity, "cash": equity // 2, "market_value": equity - equity // 2,
             "drawdown_pct": 0} for day, equity in zip(days, equities)]


def benchmark(closes=(100, 101, 100, 102, 103)):
    days = ["2026-01-29", *SESSIONS]
    return [{"date": day, "close": close} for day, close in zip(days, closes)]


def fill(day, symbol, side, amount, realized=None):
    row = {"date": day, "symbol": symbol, "side": side, "amount": amount, "fees": 100}
    if realized is not None:
        row["realized"] = realized
    return row


def arm(equities=(100_000_00, 101_000_00, 99_000_00, 102_000_00), fills=()):
    return {"id": "all", "daily": daily(equities), "fills": list(fills),
            "stats": {"open_positions": 0}}


class PerformanceReportTests(unittest.TestCase):
    def test_return_risk_and_drawdown_metrics_use_documented_formulas(self):
        report = performance_report(arm(), benchmark(), CAPITAL, SESSIONS)
        summary = report["summary"]
        returns = [0, .01, 99 / 101 - 1, 102 / 99 - 1]
        mean = sum(returns) / 4
        variance = sum((value - mean) ** 2 for value in returns) / 3
        self.assertEqual(report["version"], VERSION)
        self.assertAlmostEqual(summary["total_return_pct"], 2)
        self.assertAlmostEqual(summary["annualized_return_pct"], ((1.02) ** (252 / 4) - 1) * 100)
        self.assertAlmostEqual(summary["annualized_volatility_pct"], math.sqrt(variance * 252) * 100)
        self.assertAlmostEqual(summary["sharpe"], mean / math.sqrt(variance) * math.sqrt(252))
        downside = math.sqrt((99 / 101 - 1) ** 2 / 4)
        self.assertAlmostEqual(summary["sortino"], mean / downside * math.sqrt(252))
        self.assertAlmostEqual(summary["max_drawdown_pct"], (101 - 99) / 101 * 100)
        self.assertEqual(summary["max_drawdown_duration_sessions"], 2)
        self.assertAlmostEqual(summary["calmar"], summary["annualized_return_pct"] / summary["max_drawdown_pct"])
        self.assertAlmostEqual(summary["positive_day_pct"], 50)
        self.assertAlmostEqual(summary["average_exposure_pct"], 50)
        self.assertEqual(report["monthly"], [{"month": "2026-01", "return_pct": 0}, {"month": "2026-02", "return_pct": 2}])
        self.assertEqual(report["drawdowns"][0]["peak_day"], "2026-02-02")
        self.assertEqual(report["drawdowns"][0]["trough_day"], "2026-02-03")
        self.assertEqual(report["drawdowns"][0]["recovery_day"], "2026-02-04")
        self.assertEqual(report["drawdowns"][0]["duration_sessions"], 2)
        self.assertEqual(report["drawdowns"][0]["recovery_sessions"], 1)

    def test_benchmark_statistics_use_only_matching_sessions(self):
        report = performance_report(arm(), benchmark(), CAPITAL, SESSIONS)
        summary = report["summary"]
        strategy_returns = [0, .01, 99 / 101 - 1, 102 / 99 - 1]
        # The benchmark's pre-start close is 2026-01-30, so its four returns match the strategy dates.
        benchmark_returns = [.01, 100 / 101 - 1, 102 / 100 - 1, 103 / 102 - 1]
        active = [a - b for a, b in zip(strategy_returns, benchmark_returns)]
        benchmark_mean = sum(benchmark_returns) / 4
        strategy_mean = sum(strategy_returns) / 4
        covariance = sum((a - strategy_mean) * (b - benchmark_mean)
                         for a, b in zip(strategy_returns, benchmark_returns)) / 3
        benchmark_variance = sum((value - benchmark_mean) ** 2 for value in benchmark_returns) / 3
        beta = covariance / benchmark_variance
        active_mean = sum(active) / 4
        active_variance = sum((value - active_mean) ** 2 for value in active) / 3
        self.assertAlmostEqual(summary["beta"], beta)
        self.assertAlmostEqual(summary["alpha_annualized_pct"], (strategy_mean - beta * benchmark_mean) * 252 * 100)
        self.assertAlmostEqual(summary["tracking_error_pct"], math.sqrt(active_variance * 252) * 100)
        self.assertAlmostEqual(summary["information_ratio"], active_mean / math.sqrt(active_variance) * math.sqrt(252))
        for actual, expected in zip(report["series"], benchmark_returns):
            self.assertAlmostEqual(actual["benchmark_return_pct"], expected * 100)
        self.assertEqual(report["series"][-1]["benchmark_index"], 103)

    def test_closed_trade_statistics_exclude_open_lots_and_use_session_counts(self):
        fills = [
            fill(SESSIONS[0], "sh600000", "buy", 1_000_00),
            fill(SESSIONS[2], "sh600000", "sell", 1_100_00, 10_000),
            fill(SESSIONS[0], "sh600001", "buy", 2_000_00),
            fill(SESSIONS[1], "sh600001", "sell", 1_800_00, -20_000),
            fill(SESSIONS[1], "sh600002", "buy", 3_000_00),
        ]
        sample = arm(fills=fills)
        sample["stats"]["open_positions"] = 1
        report = performance_report(sample, benchmark(), CAPITAL, SESSIONS)
        trades = report["trades"]
        self.assertEqual(trades["closed"], 2)
        self.assertEqual(trades["open"], 1)
        self.assertAlmostEqual(trades["win_rate_pct"], 50)
        self.assertAlmostEqual(trades["payoff_ratio"], .5)
        self.assertAlmostEqual(trades["profit_factor"], .5)
        self.assertEqual(trades["expectancy_cents"], -5_000)
        self.assertEqual(trades["average_win_cents"], 10_000)
        self.assertEqual(trades["average_loss_cents"], -20_000)
        self.assertAlmostEqual(trades["average_holding_sessions"], 1.5)
        self.assertAlmostEqual(report["summary"]["positive_day_pct"], 50)

    def test_turnover_and_tail_loss_are_finite_and_explicitly_unavailable_for_short_samples(self):
        fills = [fill(SESSIONS[0], "sh600000", "buy", 2_000_00),
                 fill(SESSIONS[1], "sh600000", "sell", 2_200_00, 20_000)]
        report = performance_report(arm(fills=fills), benchmark(), CAPITAL, SESSIONS)
        average_equity = sum(row["equity"] for row in daily((100_000_00, 101_000_00, 99_000_00, 102_000_00))) / 4
        self.assertAlmostEqual(report["summary"]["one_sided_turnover_pct"], (2_000_00 + 2_200_00) / 2 / average_equity * 100)
        self.assertIsNone(report["summary"]["var_95_pct"])
        self.assertEqual(report["unavailable"]["var_95_pct"], "至少需要 20 个日收益样本")
        long_days = [f"2026-02-{index + 1:02d}" for index in range(20)]
        long_arm = arm(equities=[100_000_00] * 20)
        long_arm["daily"] = daily([100_000_00] * 20, long_days)
        long_report = performance_report(long_arm, benchmark(), CAPITAL, long_days)
        self.assertEqual(long_report["summary"]["var_95_pct"], 0)
        self.assertEqual(long_report["summary"]["cvar_95_pct"], 0)

    def test_unavailable_values_have_reasons_instead_of_non_finite_numbers(self):
        report = performance_report(arm(equities=[100_000_00] * 4), benchmark(), CAPITAL, SESSIONS)
        self.assertIsNone(report["summary"]["sharpe"])
        self.assertIsNone(report["summary"]["sortino"])
        self.assertIsNone(report["summary"]["calmar"])
        self.assertIsNone(report["trades"]["win_rate_pct"])
        self.assertIsNone(report["trades"]["profit_factor"])
        self.assertEqual(report["trades"]["closed"], 0)
        self.assertIn("sharpe", report["unavailable"])
        self.assertIn("profit_factor", report["unavailable"])
        for value in report["summary"].values():
            if isinstance(value, float):
                self.assertTrue(math.isfinite(value))

    def test_missing_benchmark_only_suppresses_benchmark_dependent_metrics(self):
        rows = benchmark()[:-1]
        report = performance_report(arm(), rows, CAPITAL, SESSIONS)
        self.assertAlmostEqual(report["summary"]["total_return_pct"], 2)
        self.assertIsNone(report["summary"]["beta"])
        self.assertIsNone(report["summary"]["information_ratio"])
        self.assertIsNone(report["series"][-1]["benchmark_return_pct"])
        self.assertIn("beta", report["unavailable"])


class AttachPerformanceTests(unittest.TestCase):
    def test_attach_is_additive_and_covers_full_and_walk_forward_arms(self):
        history = {"capital": CAPITAL, "sessions": SESSIONS, "benchmark": benchmark(),
                   "walk_forward": {"training_sessions": 0}}
        result = {"id": "run", "variants": [arm(), {**arm(), "id": "top"}],
                  "walk_forward": {"selected": {**arm(), "id": "walk"},
                                   "alternatives": [arm(), {**arm(), "id": "top"}]}}
        enriched = attach_performance(history, result)
        self.assertEqual(result["variants"][0].keys(), arm().keys())
        self.assertEqual(enriched["performance"]["version"], VERSION)
        self.assertEqual(enriched["performance"]["assumptions"],
                         {"annualization_sessions": 252, "risk_free_rate": 0, "var_confidence": .95})
        self.assertEqual(set(enriched["performance"]["variants"]), {"all", "top"})
        self.assertEqual(set(enriched["performance"]["walk_forward"]), {"walk", "all", "top"})
        self.assertEqual(enriched["performance"]["variants"]["all"], enriched["performance"]["walk_forward"]["walk"])


if __name__ == "__main__":
    unittest.main()
