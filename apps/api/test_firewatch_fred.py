"""Tests for the FRED adapter."""

from datetime import datetime, timezone
import unittest
from unittest.mock import patch

import httpx

from firewatch_fred import _fred_series_id, _parse_observations, fred_bars


class FREDSymbolTests(unittest.TestCase):
    def test_fred_prefix_extracts_series_id(self):
        self.assertEqual(_fred_series_id("FRED:GDP"), "GDP")

    def test_non_fred_symbol_returns_none(self):
        self.assertIsNone(_fred_series_id("AAPL"))
        self.assertIsNone(_fred_series_id("sh600519"))


class FREDParseTests(unittest.TestCase):
    def test_observations_become_flat_bars(self):
        payload = {"observations": [
            {"date": "2026-11-25", "value": "100.5"},
            {"date": "2026-11-26", "value": "101.2"},
        ]}
        rows = _parse_observations(payload, datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0]["close"], 100.5)
        self.assertEqual((rows[0]["open"], rows[0]["high"], rows[0]["low"]),
                         (rows[0]["close"], rows[0]["close"], rows[0]["close"]))
        self.assertEqual(rows[0]["volume"], 0)

    def test_non_numeric_and_future_values_are_dropped(self):
        payload = {"observations": [
            {"date": "2026-11-25", "value": "."},
            {"date": "2026-11-30", "value": "99.9"},
        ]}
        rows = _parse_observations(payload, datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        self.assertEqual(rows, [])


class FREDAsyncTests(unittest.IsolatedAsyncioTestCase):
    async def test_fred_symbol_returns_rows(self):
        payload = {"observations": [{"date": "2026-11-25", "value": "100.5"}]}
        client = httpx.AsyncClient(transport=httpx.MockTransport(
            lambda request: httpx.Response(200, json=payload)))
        rows, basis, source = await fred_bars(
            client, "FRED:GDP", "day", "raw", datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        await client.aclose()
        self.assertEqual(len(rows), 1)
        self.assertEqual(basis, "raw")
        self.assertEqual(source, "fred://GDP")

    async def test_non_fred_symbol_returns_empty(self):
        client = httpx.AsyncClient(transport=httpx.MockTransport(
            lambda request: httpx.Response(500)))
        rows, basis, source = await fred_bars(
            client, "AAPL", "day", "raw", datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        await client.aclose()
        self.assertEqual((rows, basis, source), ([], None, None))

    async def test_unsupported_period_returns_empty(self):
        client = httpx.AsyncClient(transport=httpx.MockTransport(
            lambda request: httpx.Response(200, json={"observations": []})))
        rows, basis, source = await fred_bars(
            client, "FRED:GDP", "week", "raw", datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        await client.aclose()
        self.assertEqual((rows, basis, source), ([], None, None))


if __name__ == "__main__":
    unittest.main()
