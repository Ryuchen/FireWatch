"""Unit tests for portfolio optimization, rebalancing and stress testing."""

from datetime import date, timedelta
import unittest

import numpy as np
from fastapi.testclient import TestClient

from firewatch_portfolio_optimization import (
    black_litterman_weights,
    efficient_frontier,
    historical_var_cvar,
    kelly_weights,
    max_sharpe_weights,
    min_variance_weights,
    normalize_symbols,
    portfolio_metrics,
    project_simplex,
    rebalance_plan,
    returns_table,
    risk_parity_weights,
    sample_moments,
    stress_test,
)
from server import app


def _series(symbol, prices, start=date(2026, 1, 2)):
    days = [start + timedelta(days=i) for i in range(len(prices))]
    return [{"date": d.isoformat(), "close": p} for d, p in zip(days, prices)]


class PortfolioOptimizationTests(unittest.TestCase):
    def test_normalize_symbols_dedupes_and_rejects_indices(self):
        self.assertEqual(normalize_symbols(["600519.SH", "sh600519", "0700.hk"]), ["sh600519", "0700.HK"])
        with self.assertRaises(ValueError):
            normalize_symbols(["sh000001"])
        with self.assertRaises(ValueError):
            normalize_symbols(["sh600519"])

    def test_project_simplex_sums_to_one_and_non_negative(self):
        w = project_simplex(np.array([-0.2, 0.5, 1.7]))
        self.assertAlmostEqual(float(w.sum()), 1.0, places=6)
        self.assertTrue(all(v >= 0 for v in w))

    def test_returns_table_aligns_common_dates(self):
        prices_a = [100 + i for i in range(40)]
        prices_b = [10 + i * 0.1 for i in range(40)]
        series = {
            "sh600519": _series("sh600519", prices_a, start=date(2026, 1, 5)),
            "sz000001": _series("sz000001", prices_b, start=date(2026, 1, 6)),
        }
        dates, returns = returns_table(series, ["sh600519", "sz000001"])
        self.assertGreaterEqual(len(dates), 20)
        self.assertEqual(returns.shape[1], 2)
        self.assertTrue(all(d >= "2026-01-07" for d in dates))

    def test_weight_methods_produce_simplex_weights(self):
        rng = np.random.default_rng(42)
        returns = rng.normal(0.0005, 0.015, size=(260, 4))
        mu, cov = sample_moments(returns)
        for method_fn in (
            lambda: min_variance_weights(cov),
            lambda: max_sharpe_weights(cov, mu, 0.02),
            lambda: risk_parity_weights(cov),
            lambda: kelly_weights(cov, mu, 0.02),
        ):
            w = method_fn()
            self.assertAlmostEqual(float(w.sum()), 1.0, places=5)
            self.assertTrue(all(v >= -1e-12 for v in w))

    def test_risk_parity_equalizes_risk_contributions_roughly(self):
        cov = np.array([[0.04, 0.0], [0.0, 0.01]])
        w = risk_parity_weights(cov)
        m = portfolio_metrics(w, np.array([0.1, 0.05]), cov)
        self.assertAlmostEqual(m["risk_contributions"][0], 0.5, places=2)

    def test_black_litterman_with_views(self):
        cov = np.eye(3) * 0.04
        symbols = ["sh600519", "sz000001", "sh510300"]
        views = [{"symbols": ["sh600519"], "weights": [1.0], "expected_return": 0.15, "confidence": 0.8}]
        posterior = black_litterman_weights(cov, symbols, {"sh600519": 0.3, "sz000001": 0.3, "sh510300": 0.4}, views)
        self.assertEqual(len(posterior), 3)
        w = max_sharpe_weights(cov, posterior, 0.02)
        self.assertAlmostEqual(float(w.sum()), 1.0, places=5)

    def test_metrics_and_var_cvar(self):
        rng = np.random.default_rng(1)
        returns = rng.normal(0.0003, 0.01, size=(300, 3))
        mu, cov = sample_moments(returns)
        w = np.array([0.2, 0.5, 0.3])
        m = portfolio_metrics(w, mu, cov, 0.02)
        self.assertIn("sharpe", m)
        self.assertIsNotNone(m["sharpe"])
        vc = historical_var_cvar(returns, w)
        self.assertIsNotNone(vc["var_daily"])
        self.assertGreaterEqual(vc["cvar_daily"], vc["var_daily"] - 1e-9)

    def test_efficient_frontier_monotonic_volatility(self):
        mu = np.array([0.06, 0.12])
        cov = np.array([[0.04, 0.01], [0.01, 0.09]])
        f = efficient_frontier(mu, cov)
        self.assertGreaterEqual(len(f), 2)
        vols = [p["volatility"] for p in f]
        self.assertEqual(vols, sorted(vols))

    def test_rebalance_plan_buy_sell_directions(self):
        current = {"sh600519": 0.8, "sh510300": 0.2}
        target = {"sh600519": 0.5, "sh510300": 0.5}
        prices = {"sh600519": 1000, "sh510300": 4}
        plan = rebalance_plan(current, target, prices, portfolio_value=100000)
        by_sym = {r["symbol"]: r for r in plan["orders"]}
        self.assertEqual(by_sym["sh600519"]["direction"], "sell")
        self.assertEqual(by_sym["sh510300"]["direction"], "buy")
        self.assertAlmostEqual(plan["estimated_total_fee"] >= 10.0, True)

    def test_rebalance_plan_uses_holdings_when_given(self):
        holdings = {"sh600519": 100, "sh510300": 25000}
        prices = {"sh600519": 1000, "sh510300": 4}
        plan = rebalance_plan({}, {"sh600519": 0.5, "sh510300": 0.5}, prices, holdings=holdings, cash=10000)
        # total value = 100k + 100k + 10k = 210k; target each 105k -> sell 5000 of sh600519, buy 5000 of sh510300
        self.assertAlmostEqual(plan["portfolio_value"], 210000, places=2)

    def test_stress_test_contributions_sum(self):
        weights = {"sh600519": 0.5, "sh510300": 0.5}
        scenarios = [{"name": "market_down", "shocks": {"sh600519": -0.2, "sh510300": -0.1}}]
        out = stress_test(weights, scenarios)
        self.assertAlmostEqual(out[0]["portfolio_return"], -0.15, places=6)
        self.assertAlmostEqual(sum(out[0]["contributions"].values()), out[0]["portfolio_return"], places=9)


class PortfolioOptimizationAPITests(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(app)
        rng = np.random.default_rng(7)
        base = 100.0
        prices_a = [base * (1 + r) for r in rng.normal(0.0004, 0.012, size=260)]
        prices_b = [base * (1 + r) for r in rng.normal(0.0002, 0.006, size=260)]
        prices_c = [base * (1 + r) for r in rng.normal(0.0003, 0.02, size=260)]
        self.series = {
            "sh600519": _series("sh600519", prices_a),
            "sh510300": _series("sh510300", prices_b),
            "sz159915": _series("sz159915", prices_c),
        }
        self.symbols = list(self.series)

    def test_models_catalog(self):
        resp = self.client.get("/api/research/portfolio-optimization/models")
        self.assertEqual(resp.status_code, 200)
        self.assertIn("max_sharpe", resp.json()["models"])

    def test_optimize_with_series(self):
        body = {"symbols": self.symbols, "series": self.series, "method": "risk_parity"}
        resp = self.client.post("/api/research/portfolio-optimization/optimize", json=body)
        self.assertEqual(resp.status_code, 200, resp.text)
        data = resp.json()
        self.assertAlmostEqual(sum(data["weights"].values()), 1.0, places=5)
        self.assertIsNotNone(data["metrics"]["sharpe"])

    def test_optimize_with_rebalance_and_stress(self):
        body = {
            "symbols": self.symbols,
            "series": self.series,
            "method": "min_variance",
            "current_weights": {"sh600519": 0.7, "sh510300": 0.2, "sz159915": 0.1},
            "prices": {"sh600519": 1500, "sh510300": 4, "sz159915": 2.5},
            "portfolio_value": 1000000,
            "scenarios": [{"name": "equity_crash", "shocks": {"sh600519": -0.3, "sh510300": -0.25, "sz159915": -0.35}}],
        }
        resp = self.client.post("/api/research/portfolio-optimization/optimize", json=body)
        self.assertEqual(resp.status_code, 200, resp.text)
        data = resp.json()
        self.assertIsNotNone(data["rebalance"])
        self.assertEqual(len(data["stress"]), 1)

    def test_optimize_rejects_invalid_method(self):
        body = {"symbols": self.symbols, "series": self.series, "method": "unknown"}
        resp = self.client.post("/api/research/portfolio-optimization/optimize", json=body)
        self.assertEqual(resp.status_code, 400)

    def test_rebalance_endpoint(self):
        body = {
            "current_weights": {"sh600519": 0.6, "sh510300": 0.4},
            "target_weights": {"sh600519": 0.5, "sh510300": 0.5},
            "prices": {"sh600519": 10, "sh510300": 20},
            "portfolio_value": 100000,
        }
        resp = self.client.post("/api/research/portfolio-optimization/rebalance", json=body)
        self.assertEqual(resp.status_code, 200)
        self.assertEqual(len(resp.json()["orders"]), 2)


if __name__ == "__main__":
    unittest.main()
