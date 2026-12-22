"""Tests for the quant integrations router."""

import unittest
from unittest.mock import patch

from fastapi import FastAPI
from fastapi.testclient import TestClient

from firewatch_quant_integrations import router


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


class QuantIntegrationsAPITests(unittest.TestCase):
    def setUp(self):
        app = FastAPI()
        app.include_router(router)
        self.client = TestClient(app)
        self.addCleanup(self.client.close)

    def test_integration_status(self):
        response = self.client.get("/api/research/quant/integrations")
        self.assertEqual(response.status_code, 200)
        body = response.json()
        for key in ("apilot", "qtmath", "kronos"):
            self.assertIn(key, body)
            self.assertIn("available", body[key])
            self.assertIn("source_url", body[key])

    @patch("firewatch_quant_integrations._qtmath_available", return_value=True)
    @patch("firewatch_qtmath._import_qtmath", return_value=_FakeQtMath())
    def test_qtmath_risk(self, *_):
        response = self.client.post("/api/research/quant/qtmath-risk",
                                    json={"returns": [0.01, -0.005, 0.02, -0.01, 0.015]})
        self.assertEqual(response.status_code, 200, response.text)
        body = response.json()
        self.assertEqual(body["source"], "qtmath")
        self.assertIn("sharpe", body)
        self.assertEqual(body["sample_count"], 5)

    @patch("firewatch_quant_integrations._qtmath_available", return_value=True)
    @patch("firewatch_qtmath._import_qtmath", return_value=_FakeQtMath())
    def test_qtmath_check(self, *_):
        returns = [0.05 + 0.001 * (i % 2) for i in range(100)]
        response = self.client.post("/api/research/quant/qtmath-check", json={"returns": returns})
        self.assertEqual(response.status_code, 200, response.text)
        body = response.json()
        self.assertEqual(body["source"], "qtmath")
        self.assertIn("verdict", body)

    def test_qtmath_risk_rejects_short_input(self):
        response = self.client.post("/api/research/quant/qtmath-risk", json={"returns": [0.01]})
        self.assertEqual(response.status_code, 422)

    def test_kronos_forecast_rejects_short_bars(self):
        response = self.client.post("/api/research/quant/kronos-forecast",
                                    json={"bars": [{"time": "2024-01-01T00:00:00Z"}], "pred_len": 1})
        self.assertEqual(response.status_code, 422)


if __name__ == "__main__":
    unittest.main()
