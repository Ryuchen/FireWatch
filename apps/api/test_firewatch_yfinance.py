"""Tests for the yfinance adapter."""

from datetime import datetime, timezone
import unittest
from unittest.mock import patch

import pandas as pd

from firewatch_yfinance import _fetch_bars, _yf_ticker, yfinance_bars


class YFinanceSymbolTests(unittest.TestCase):
    def test_us_symbol_passes_through(self):
        self.assertEqual(_yf_ticker("AAPL"), "AAPL")

    def test_hk_symbol_passes_through(self):
        self.assertEqual(_yf_ticker("0700.HK"), "0700.HK")

    def test_shanghai_gets_ss_suffix(self):
        self.assertEqual(_yf_ticker("sh600519"), "600519.SS")

    def test_shenzhen_gets_sz_suffix(self):
        self.assertEqual(_yf_ticker("sz000001"), "000001.SZ")

    def test_indices_are_rejected(self):
        self.assertIsNone(_yf_ticker("^GSPC"))
        self.assertIsNone(_yf_ticker("^VIX"))


class YFinanceBarTests(unittest.TestCase):
    def _mock_history(self, rows):
        index = [pd.Timestamp(r["time"]) for r in rows]
        data = {k.capitalize(): [r[k] for r in rows] for k in ("open", "high", "low", "close", "volume")}
        return pd.DataFrame(data, index=index)

    def test_raw_bars_use_unadjusted_prices(self):
        df = self._mock_history([
            {"time": "2026-11-25", "open": 10.0, "high": 11.0, "low": 9.5, "close": 10.5, "volume": 1000},
            {"time": "2026-11-26", "open": 10.5, "high": 12.0, "low": 10.0, "close": 11.5, "volume": 2000},
        ])
        with patch("firewatch_yfinance.yf.Ticker") as Ticker:
            Ticker.return_value.history.return_value = df
            rows = _fetch_bars("AAPL", datetime(2026, 11, 1).date(), datetime(2026, 11, 30).date(), "day", "raw")
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0]["close"], 10.5)
        Ticker.return_value.history.assert_called_once()
        _, kwargs = Ticker.return_value.history.call_args
        self.assertFalse(kwargs["auto_adjust"])

    def test_qfq_bars_use_auto_adjust(self):
        df = self._mock_history([
            {"time": "2026-11-26", "open": 5.0, "high": 6.0, "low": 4.5, "close": 5.5, "volume": 1000},
        ])
        with patch("firewatch_yfinance.yf.Ticker") as Ticker:
            Ticker.return_value.history.return_value = df
            rows = _fetch_bars("AAPL", datetime(2026, 11, 1).date(), datetime(2026, 11, 30).date(), "day", "qfq")
        self.assertEqual(len(rows), 1)
        _, kwargs = Ticker.return_value.history.call_args
        self.assertTrue(kwargs["auto_adjust"])

    def test_invalid_rows_are_dropped(self):
        df = self._mock_history([
            {"time": "2026-11-26", "open": 0.0, "high": 6.0, "low": 4.5, "close": 5.5, "volume": 1000},
            {"time": "2026-11-27", "open": 5.0, "high": 6.0, "low": 4.5, "close": 5.5, "volume": -10},
        ])
        with patch("firewatch_yfinance.yf.Ticker") as Ticker:
            Ticker.return_value.history.return_value = df
            rows = _fetch_bars("AAPL", datetime(2026, 11, 1).date(), datetime(2026, 11, 30).date(), "day", "raw")
        self.assertEqual(rows, [])


class YFinanceAsyncTests(unittest.IsolatedAsyncioTestCase):
    def _mock_history(self, rows):
        index = [pd.Timestamp(r["time"]) for r in rows]
        data = {k.capitalize(): [r[k] for r in rows] for k in ("open", "high", "low", "close", "volume")}
        return pd.DataFrame(data, index=index)

    async def test_bars_return_actual_adjustment_and_source(self):
        df = self._mock_history([
            {"time": "2026-11-26", "open": 10.0, "high": 11.0, "low": 9.5, "close": 10.5, "volume": 1000},
        ])
        with patch("firewatch_yfinance.yf.Ticker") as Ticker:
            Ticker.return_value.history.return_value = df
            rows, basis, source = await yfinance_bars(
                None, "AAPL", "day", "qfq", datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        self.assertEqual(len(rows), 1)
        self.assertEqual(basis, "qfq")
        self.assertEqual(source, "yfinance://AAPL")

    async def test_unsupported_period_returns_empty(self):
        rows, basis, source = await yfinance_bars(
            None, "AAPL", "quarter", "raw", datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        self.assertEqual((rows, basis, source), ([], None, None))

    async def test_hfq_is_not_supported(self):
        rows, basis, source = await yfinance_bars(
            None, "AAPL", "day", "hfq", datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        self.assertEqual((rows, basis, source), ([], None, None))

    async def test_fetch_exception_returns_empty(self):
        with patch("firewatch_yfinance.yf.Ticker") as Ticker:
            Ticker.return_value.history.side_effect = RuntimeError("network")
            rows, basis, source = await yfinance_bars(
                None, "AAPL", "day", "raw", datetime(2026, 11, 27, 16, tzinfo=timezone.utc))
        self.assertEqual((rows, basis, source), ([], None, None))


if __name__ == "__main__":
    unittest.main()
