"""Tests for the optional AlphaPilot/apilot bar adapter."""

import asyncio
import unittest
from datetime import datetime, timezone
from types import SimpleNamespace

import firewatch_apilot as apilot_adapter


class DummyFrame:
    """Minimal polars/pandas stand-in for apilot bar frames."""

    def __init__(self, rows):
        self._rows = rows

    def iter_rows(self, *, named=True):
        if named:
            return iter(self._rows)
        return iter(tuple(row.values()) for row in self._rows)


class TestApilotMapping(unittest.TestCase):

    def test_us_stock(self):
        self.assertEqual(apilot_adapter._to_apilot_id("AAPL"), "AAPL-USD-STOCK")

    def test_cn_shanghai(self):
        self.assertEqual(apilot_adapter._to_apilot_id("sh600519"), "600519-CNY-STOCK")

    def test_cn_shenzhen(self):
        self.assertEqual(apilot_adapter._to_apilot_id("sz000001"), "000001-CNY-STOCK")

    def test_already_apilot_id(self):
        self.assertEqual(apilot_adapter._to_apilot_id("BTC-USD-PERP"), "BTC-USD-PERP")

    def test_hk_unsupported(self):
        self.assertIsNone(apilot_adapter._to_apilot_id("00700.HK"))

    def test_interval_mapping(self):
        self.assertEqual(apilot_adapter._apilot_interval("day"), "1d")
        self.assertEqual(apilot_adapter._apilot_interval("week"), "1d")
        self.assertEqual(apilot_adapter._apilot_interval("month"), "1d")
        self.assertEqual(apilot_adapter._apilot_interval("m60"), "1h")
        self.assertIsNone(apilot_adapter._apilot_interval("line"))


class TestApilotBars(unittest.TestCase):

    def setUp(self):
        self._real_apilot = apilot_adapter.apilot
        self.calls = []

    def tearDown(self):
        apilot_adapter.apilot = self._real_apilot

    def _fake_load_bars(self, instruments, interval, *, start, end_exclusive):
        self.calls.append({"instruments": instruments, "interval": interval,
                           "start": start, "end_exclusive": end_exclusive})
        rows = [
            {"datetime": datetime(2026, 12, 1, 0, 0), "open": 100.0, "high": 101.0,
             "low": 99.0, "close": 100.5, "volume": 1000.0},
            {"datetime": datetime(2026, 12, 2, 0, 0), "open": 100.5, "high": 102.0,
             "low": 100.0, "close": 101.0, "volume": 2000.0},
        ]
        return apilot_adapter.mock_bars(DummyFrame(rows))

    def test_successful_fetch(self):
        apilot_adapter.apilot = SimpleNamespace(load_bars=self._fake_load_bars)
        cutoff = datetime(2026, 12, 20, 16, 0, tzinfo=timezone.utc)
        rows, actual, url = asyncio.run(
            apilot_adapter.apilot_bars(None, "AAPL", "day", "raw", cutoff)
        )
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0]["close"], 100.5)
        self.assertEqual(rows[0]["source"], "apilot")
        self.assertEqual(actual, "raw")
        self.assertEqual(url, apilot_adapter.APILOT_SOURCE_URL)
        self.assertEqual(self.calls[0]["instruments"], ["AAPL-USD-STOCK"])
        self.assertEqual(self.calls[0]["interval"], "1d")

    def test_unsupported_symbol(self):
        apilot_adapter.apilot = SimpleNamespace(load_bars=self._fake_load_bars)
        rows, actual, url = asyncio.run(
            apilot_adapter.apilot_bars(None, "00700.HK", "day", "raw",
                                       datetime(2026, 12, 20, tzinfo=timezone.utc))
        )
        self.assertEqual(rows, [])
        self.assertIsNone(actual)

    def test_missing_dependency(self):
        apilot_adapter.apilot = None
        with self.assertRaises(RuntimeError):
            asyncio.run(
                apilot_adapter.apilot_bars(None, "AAPL", "day", "raw",
                                           datetime(2026, 12, 20, tzinfo=timezone.utc))
            )

    def test_invalid_ohlcv_filtered(self):
        def load_bars(*args, **kwargs):
            rows = [
                {"datetime": datetime(2026, 12, 1, 0, 0), "open": 100.0, "high": 101.0,
                 "low": 99.0, "close": 0.0, "volume": 1000.0},
                {"datetime": datetime(2026, 12, 2, 0, 0), "open": 100.0, "high": 101.0,
                 "low": 99.0, "close": 101.0, "volume": 1000.0},
            ]
            return apilot_adapter.mock_bars(DummyFrame(rows))

        apilot_adapter.apilot = SimpleNamespace(load_bars=load_bars)
        rows, _, _ = asyncio.run(
            apilot_adapter.apilot_bars(None, "sh600519", "day", "qfq",
                                       datetime(2026, 12, 20, tzinfo=timezone.utc))
        )
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["close"], 101.0)


class TestApilotInstruments(unittest.TestCase):

    def test_resolve(self):
        out = apilot_adapter.apilot_instruments(["AAPL", "sh600519", "00700.HK"])
        self.assertEqual(out, {"AAPL": "AAPL-USD-STOCK", "sh600519": "600519-CNY-STOCK"})


if __name__ == "__main__":
    unittest.main()
