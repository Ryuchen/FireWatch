"""Tests for the AkShare A-share bar adapter."""

import asyncio
import unittest
from datetime import date, datetime, timezone
from types import SimpleNamespace

import firewatch_akshare as akshare_adapter


class DummyFrame:
    """Minimal pandas DataFrame stand-in for akshare hist output."""

    def __init__(self, rows):
        self._rows = rows

    def itertuples(self, index=False):
        if not index:
            return iter(self._rows)
        return iter((*row, ) for row in self._rows)


class TestAkShareMapping(unittest.TestCase):

    def test_shanghai(self):
        self.assertEqual(akshare_adapter._akshare_code("sh600519"), "sh600519")

    def test_shenzhen(self):
        self.assertEqual(akshare_adapter._akshare_code("sz000001"), "sz000001")

    def test_beijing(self):
        self.assertEqual(akshare_adapter._akshare_code("bj430047"), "bj430047")

    def test_us_unsupported(self):
        self.assertIsNone(akshare_adapter._akshare_code("AAPL"))


class TestAkShareBars(unittest.TestCase):

    def setUp(self):
        self._real_ak = akshare_adapter.ak
        self.calls = []

    def tearDown(self):
        akshare_adapter.ak = self._real_ak

    def _fake_hist(self, *, symbol, period):
        self.calls.append({"symbol": symbol, "period": period})
        return DummyFrame([
            ("2026-12-01", 100.0, 102.0, 99.0, 101.0, 1000.0, 100500.0, 1.0, 0.01),
            ("2026-12-02", 100.5, 102.0, 100.0, 101.0, 2000.0, 202000.0, 1.0, 0.02),
        ])

    def test_successful_fetch(self):
        akshare_adapter.ak = SimpleNamespace(stock_zh_a_hist_sina=self._fake_hist)
        cutoff = datetime(2026, 12, 20, 16, 0, tzinfo=timezone.utc)
        rows, actual, url = asyncio.run(
            akshare_adapter.akshare_bars(None, "sh600519", "day", "raw", cutoff)
        )
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0]["close"], 101.0)
        self.assertEqual(rows[0]["volume"], 1000.0)
        self.assertEqual(actual, "raw")
        self.assertTrue(url.startswith("akshare://"))
        self.assertEqual(self.calls[0]["symbol"], "sh600519")
        self.assertEqual(self.calls[0]["period"], "daily")

    def test_unsupported_symbol(self):
        akshare_adapter.ak = SimpleNamespace(stock_zh_a_hist_sina=self._fake_hist)
        rows, actual, url = asyncio.run(
            akshare_adapter.akshare_bars(None, "AAPL", "day", "raw",
                                         datetime(2026, 12, 20, tzinfo=timezone.utc))
        )
        self.assertEqual(rows, [])
        self.assertIsNone(actual)

    def test_invalid_ohlcv_filtered(self):
        def bad_hist(*, symbol, period):
            return DummyFrame([
                ("2026-12-01", 100.0, 102.0, 99.0, 0.0, 1000.0, 100500.0, 1.0, 0.01),
                ("2026-12-02", 100.5, 102.0, 100.0, 101.0, 2000.0, 202000.0, 1.0, 0.02),
            ])

        akshare_adapter.ak = SimpleNamespace(stock_zh_a_hist_sina=bad_hist)
        rows, _, _ = asyncio.run(
            akshare_adapter.akshare_bars(None, "sh600519", "day", "raw",
                                         datetime(2026, 12, 20, tzinfo=timezone.utc))
        )
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["close"], 101.0)

    def test_outside_window_filtered(self):
        def hist(*, symbol, period):
            return DummyFrame([
                ("2021-12-01", 100.0, 102.0, 99.0, 101.0, 1000.0, 100500.0, 1.0, 0.01),
                ("2026-12-02", 100.5, 102.0, 100.0, 101.0, 2000.0, 202000.0, 1.0, 0.02),
            ])

        akshare_adapter.ak = SimpleNamespace(stock_zh_a_hist_sina=hist)
        cutoff = datetime(2026, 12, 20, 16, 0, tzinfo=timezone.utc)
        rows, _, _ = asyncio.run(
            akshare_adapter.akshare_bars(None, "sh600519", "day", "raw", cutoff)
        )
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["time"][:10], "2026-12-02")


if __name__ == "__main__":
    unittest.main()
