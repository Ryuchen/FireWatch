"""Tests for the optional quant-trading-math adapter."""

import unittest
from unittest.mock import patch

import firewatch_qtmath as qtmath_adapter


class _FakeQtMath:
    @staticmethod
    def sharpe_ratio(returns, rf=0.0):
        mean = sum(returns) / len(returns)
        std = (sum((r - mean) ** 2 for r in returns) / (len(returns) - 1)) ** 0.5
        return (mean - rf) / std if std else 0.0

    @staticmethod
    def annualize_sharpe(sr, periods_per_year=252):
        return sr * (periods_per_year ** 0.5)

    @staticmethod
    def kelly_fraction(p, b=1.0):
        return (b * p - (1 - p)) / b

    @staticmethod
    def parametric_var(sigma, value, confidence=0.95):
        return sigma * value * 1.645

    @staticmethod
    def parametric_es(sigma, value, confidence=0.95):
        return sigma * value * 2.0

    @staticmethod
    def max_drawdown(equity):
        peak = equity[0]
        max_dd = 0.0
        for v in equity:
            peak = max(peak, v)
            dd = (peak - v) / peak
            max_dd = max(max_dd, dd)
        return max_dd

    @staticmethod
    def sharpe_t_stat(sharpe, n):
        return sharpe * (n ** 0.5)


class TestQtMathAdapter(unittest.TestCase):

    def setUp(self):
        self.patch_import = patch.object(qtmath_adapter, "_import_qtmath", return_value=_FakeQtMath())
        self.patch_import.start()

    def tearDown(self):
        self.patch_import.stop()

    def test_risk_summary(self):
        returns = [0.01, -0.005, 0.02, -0.01, 0.015]
        summary = qtmath_adapter.risk_summary(returns)
        self.assertEqual(summary["source"], "qtmath")
        self.assertGreater(summary["sharpe"], 0)
        self.assertGreater(summary["annualized_sharpe"], summary["sharpe"])
        self.assertGreaterEqual(summary["max_drawdown"], 0)
        self.assertEqual(summary["sample_count"], 5)

    def test_quick_check_verdict(self):
        returns = [0.05 + 0.001 * (i % 2) for i in range(100)]
        check = qtmath_adapter.quick_check(returns)
        self.assertEqual(check["source"], "qtmath")
        self.assertEqual(check["verdict"], "edge looks real")

    def test_clean_returns_rejects_nonfinite(self):
        with self.assertRaises(ValueError):
            qtmath_adapter._clean_returns([float("nan"), float("inf")])

    def test_kelly_from_returns(self):
        returns = [0.1, -0.05, 0.1, -0.05]
        kelly = qtmath_adapter._kelly_from_returns(returns)
        self.assertGreater(kelly, 0)


if __name__ == "__main__":
    unittest.main()
