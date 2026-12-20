"""Tests for the CoinGecko adapter."""

from datetime import datetime, timezone
import unittest
from unittest.mock import AsyncMock, patch

import httpx

from firewatch_coingecko import _looks_crypto, _parse_ohlc, coingecko_bars


class CoinGeckoSymbolTests(unittest.TestCase):
    def test_common_crypto_symbols_are_recognised(self):
        self.assertTrue(_looks_crypto("BTC"))
        self.assertTrue(_looks_crypto("BTC-USD"))
        self.assertTrue(_looks_crypto("ETH_USDT"))

    def test_stock_symbols_are_rejected(self):
        self.assertFalse(_looks_crypto("AAPL"))
        self.assertFalse(_looks_crypto("sh600519"))
        self.assertFalse(_looks_crypto("0700.HK"))

    def test_short_or_numeric_symbols_are_rejected(self):
        self.assertFalse(_looks_crypto("X"))
        self.assertFalse(_looks_crypto("12345"))


class CoinGeckoParseTests(unittest.TestCase):
    def test_ohlc_arrays_are_parsed_and_sorted(self):
        stamp1 = int(datetime(2026, 11, 25, 0, 0, tzinfo=timezone.utc).timestamp() * 1000)
        stamp2 = int(datetime(2026, 11, 26, 0, 0, tzinfo=timezone.utc).timestamp() * 1000)
        rows = _parse_ohlc([
            [stamp2, 11.0, 12.0, 10.0, 11.5],
            [stamp1, 10.0, 11.0, 9.0, 10.5],
        ], datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0]["close"], 10.5)
        self.assertEqual(rows[1]["close"], 11.5)

    def test_future_rows_beyond_cutoff_are_dropped(self):
        stamp = int(datetime(2026, 11, 29, 0, 0, tzinfo=timezone.utc).timestamp() * 1000)
        rows = _parse_ohlc([[stamp, 10.0, 11.0, 9.0, 10.5]], datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        self.assertEqual(rows, [])

    def test_invalid_candles_are_dropped(self):
        stamp = int(datetime(2026, 11, 25, 0, 0, tzinfo=timezone.utc).timestamp() * 1000)
        rows = _parse_ohlc([[stamp, 0.0, 11.0, 9.0, 10.5]], datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        self.assertEqual(rows, [])


class CoinGeckoAsyncTests(unittest.IsolatedAsyncioTestCase):
    async def test_known_crypto_returns_rows(self):
        stamp = int(datetime(2026, 11, 25, 0, 0, tzinfo=timezone.utc).timestamp() * 1000)
        payload = [[stamp, 10.0, 11.0, 9.0, 10.5]]
        client = httpx.AsyncClient(transport=httpx.MockTransport(
            lambda request: httpx.Response(200, json=payload)))
        rows, basis, source = await coingecko_bars(
            client, "BTC", "day", "raw", datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        await client.aclose()
        self.assertEqual(len(rows), 1)
        self.assertEqual(basis, "raw")
        self.assertEqual(source, "coingecko://bitcoin")

    async def test_non_crypto_returns_empty_without_network(self):
        client = httpx.AsyncClient(transport=httpx.MockTransport(
            lambda request: httpx.Response(500)))
        rows, basis, source = await coingecko_bars(
            client, "AAPL", "day", "raw", datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        await client.aclose()
        self.assertEqual((rows, basis, source), ([], None, None))

    async def test_unsupported_period_returns_empty(self):
        client = httpx.AsyncClient(transport=httpx.MockTransport(
            lambda request: httpx.Response(200, json=[])))
        rows, basis, source = await coingecko_bars(
            client, "BTC", "week", "raw", datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        await client.aclose()
        self.assertEqual((rows, basis, source), ([], None, None))


if __name__ == "__main__":
    unittest.main()
