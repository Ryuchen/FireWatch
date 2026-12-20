"""Market factor route tests with deterministic daily-bar evidence."""

from datetime import date, timedelta
import unittest
from unittest.mock import AsyncMock, patch

from fastapi.testclient import TestClient

from server import app


class MarketFactorRouteTests(unittest.TestCase):
    def test_factor_snapshot_reuses_daily_series_and_keeps_provenance(self):
        bars = [{"time": (date(2026, 10, 1) + timedelta(days=index)).isoformat(), "open": 10 + index / 10,
                 "high": 10.5 + index / 10, "low": 9.8 + index / 10,
                 "close": 10.2 + index / 10, "volume": 1000 + index * 10}
                for index in range(60)]
        with patch.dict("os.environ", {"FIREWATCH_TRACKING_DB": ":memory:", "FIREWATCH_CATALOG_AUTO": "0"}):
            with TestClient(app, base_url="http://localhost") as client:
                research = app.state.market_research
                with patch.object(research, "series", new=AsyncMock(return_value=(bars, "qfq", "fixture://daily", None))) as source:
                    response = client.get("/api/market/factors/sh600018")
        self.assertEqual(response.status_code, 200, response.text)
        result = response.json()
        self.assertEqual(result["as_of"], "2026-11-29")
        self.assertEqual(result["source"], "fixture://daily")
        self.assertEqual(result["adjustment"], "qfq")
        self.assertAlmostEqual(result["factors"]["ma5"], sum(row["close"] for row in bars[-5:]) / 5)
        self.assertIsNotNone(result["factors"]["macd_dif"])
        self.assertIsNotNone(result["factors"]["rsi14"])
        source.assert_awaited_once()


if __name__ == "__main__":
    unittest.main()
