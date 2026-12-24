"""Offline tests for batch B adapters: sina futures quotes/bars, yahoo chart meta/bars, binance ticker/klines, coingecko price/bars."""

import os
import unittest
from datetime import date
from unittest.mock import patch

os.environ.setdefault("FIREWATCH_TRACKING_DB", ":memory:")

import httpx

from firewatch_assets import commodity_ref, parse_asset_ref
from firewatch_adapters.binance import BinanceAdapter
from firewatch_adapters.coingecko import CoinGeckoAdapter
from firewatch_adapters.sina import SinaAdapter
from firewatch_adapters.sina_futures import SinaFuturesAdapter, parse_sina_domestic_future, parse_sina_hf_quote
from firewatch_adapters.yahoo import YahooAdapter, parse_yahoo_chart_meta
from firewatch_breaker import reset_breakers

GOLD_44_LINE = ('var hq_str_nf_AU0="黄金2702,150000,779.500,790.100,773.040,788.420,788.420,788.480,788.420,'
                 '780.500,778.900,2,104,159983.000,279989,沪,黄金,2026-12-24,1,,,,,,,,,780.503,788.400,5,788.300,11,'
                 '788.280,1,788.260,1,788.540,1,788.560,1,788.580,1,788.620,1";')

HF_CL_LINE = ('var hq_str_hf_CL="80.754,,80.770,80.790,81.430,80.520,16:25:32,81.290,81.180,0,13,13,2026-12-24,'
              '纽约原油,0";')


def _cffex_if2701_line():
    fields = ["0.000"] * 50
    fields[0] = "3919.200"
    fields[1] = "3925.600"
    fields[2] = "3899.800"
    fields[3] = "3907.000"
    fields[4] = "23034"
    fields[5] = "90103736.200"
    fields[6] = "62187.000"
    fields[13] = "3911.200"
    fields[14] = "3911.600"
    fields[36] = "2026-12-24"
    fields[37] = "15:00:00"
    fields[48] = "3908.000"
    fields[49] = "沪深300指数期货2701"
    return 'var hq_str_nf_IF2701="' + ",".join(fields) + '";'


def _ctx(client):
    from firewatch_adapters.runtime import ProviderRuntime
    from firewatch_adapters.ports import ProviderContext
    return ProviderContext(client=client, runtime=ProviderRuntime())


class SinaFuturesQuoteTests(unittest.TestCase):
    def test_domestic_44_field_gold_quote_exact(self):
        ref = parse_asset_ref("FUT:AU0")
        out = parse_sina_domestic_future(GOLD_44_LINE, {"nf_AU0": ref})
        quote = out["FUT:AU0"]
        self.assertEqual(quote["price"], 788.42)
        self.assertEqual(quote["previous_close"], 778.9)
        self.assertAlmostEqual(quote["change_pct"], (788.42 - 778.9) / 778.9 * 100, places=3)
        self.assertEqual(quote["change_basis"], "prev_settle")
        self.assertEqual(quote["volume"], 279989.0)
        self.assertEqual(quote["open_interest"], 159983.0)
        self.assertEqual(quote["avg_price"], 780.5)
        self.assertEqual(quote["turnover_amount"], round(279989 * 780.5 * 1000, 2))
        self.assertEqual(quote["currency"], "CNY")
        self.assertEqual(quote["source"], "sina_futures")

    def test_cffex_50_field_if2701_quote(self):
        ref = parse_asset_ref("FUT:IF2701")
        out = parse_sina_domestic_future(_cffex_if2701_line(), {"nf_IF2701": ref})
        quote = out["FUT:IF2701"]
        self.assertEqual(quote["price"], 3907.0)
        self.assertEqual(quote["previous_close"], 3911.6)
        self.assertAlmostEqual(quote["change_pct"], (3907.0 - 3911.6) / 3911.6 * 100, places=4)
        self.assertEqual(quote["open_interest"], 62187.0)
        self.assertEqual(quote["volume"], 23034.0)
        self.assertEqual(quote["name"], "沪深300指数期货2701")
        self.assertEqual(quote["as_of"], "2026-12-24T07:00:00+00:00")

    def test_hf_15_field_cl_quote(self):
        ref = parse_asset_ref("FUT:HF_CL")
        out = parse_sina_hf_quote(HF_CL_LINE, {"hf_CL": ref})
        quote = out["FUT:HF_CL"]
        self.assertEqual(quote["price"], 80.754)
        self.assertEqual(quote["previous_close"], 81.29)
        self.assertAlmostEqual(quote["change_pct"], (80.754 - 81.29) / 81.29 * 100, places=2)
        self.assertEqual(quote["change_basis"], "prev_settle")
        self.assertEqual(quote["currency"], "USD")
        self.assertIsNone(quote["volume"])
        self.assertIsNone(quote["turnover_amount"])
        self.assertEqual(quote["as_of"], "2026-12-24T08:25:32+00:00")

    def test_domestic_empty_and_lowercase_contracts_skipped(self):
        ref = parse_asset_ref("FUT:AU0")
        text = 'var hq_str_nf_AU0="";var hq_str_nf_au0="黄金,150000,1,2,3,4,5,6,7,8,9,10,11,12,13,14,2026-12-24";'
        self.assertEqual(parse_sina_domestic_future(text, {"nf_AU0": ref}), {})


class SinaFuturesBarsTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()

    async def test_daily_kline_parse(self):
        payload = ('var _AU02026=([{"d":"2026-12-23","o":"1.0","h":"2.0","l":"0.5","c":"1.5","v":"100",'
                   '"p":"200","s":"0.000"}]);')

        def handler(request):
            return httpx.Response(200, text=payload)

        adapter = SinaFuturesAdapter()
        ref = parse_asset_ref("FUT:AU0")
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            result = await adapter.fetch_bars(_ctx(client), ref, period="day")
        self.assertEqual(result["rows"][0]["time"], "2026-12-23")
        self.assertEqual(result["rows"][0]["close"], 1.5)
        self.assertIsNone(result["rows"][0]["settlement"])
        self.assertEqual(result["source"], "sina_futures")

    async def test_daily_kline_empty_raises(self):
        def handler(request):
            return httpx.Response(200, text="var _X=([]);")

        adapter = SinaFuturesAdapter()
        ref = parse_asset_ref("FUT:AU0")
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            with self.assertRaises(ValueError):
                await adapter.fetch_bars(_ctx(client), ref, period="day")

    async def test_minute_kline_shanghai_iso_time(self):
        payload = '[{"d":"2026-12-24 14:30:00","o":"1.0","h":"2.0","l":"0.5","c":"1.5","v":"10"}]'

        def handler(request):
            return httpx.Response(200, text=payload)

        adapter = SinaFuturesAdapter()
        ref = parse_asset_ref("FUT:AU0")
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            result = await adapter.fetch_bars(_ctx(client), ref, period="m15")
        self.assertEqual(result["rows"][0]["time"], "2026-12-24T14:30:00+08:00")


class SinaQuotesAdapterTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()

    async def test_sina_quotes_end_to_end(self):
        line = ",".join(["贵州茅台", "100.0", "99.0", "101.5", "102.0", "98.5", "0.0", "0.0",
                          "123456", "12345678.0"] + ["0.0"] * 20 + ["2026-12-24", "15:00:00"])
        text = f'var hq_str_sh600519="{line}";'

        def handler(request):
            return httpx.Response(200, content=text.encode("gb18030"))

        adapter = SinaAdapter()
        ref = parse_asset_ref("sh600519")
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            out = await adapter.fetch_quotes(_ctx(client), [ref])
        quote = out["sh600519"]
        self.assertEqual(quote["price"], 101.5)
        self.assertEqual(quote["change_basis"], "prev_close")
        self.assertEqual(quote["asset_class"], "equity")
        self.assertEqual(quote["source"], "sina")


class YahooQuoteTests(unittest.TestCase):
    def test_chart_meta_prefers_regular_market_change_percent(self):
        payload = {"chart": {"result": [{"meta": {
            "regularMarketPrice": 105.0, "previousClose": 100.0, "regularMarketChangePercent": 5.0,
            "regularMarketTime": 1766563200, "currency": "USD", "shortName": "Apple"}}]}}
        quote = parse_yahoo_chart_meta(payload, "AAPL")
        self.assertEqual(quote["change_pct"], 5.0)
        self.assertEqual(quote["previous_close"], 100.0)
        self.assertEqual(quote["as_of"], "2025-12-24T08:00:00+00:00")

    def test_chart_meta_falls_back_to_chart_previous_close(self):
        payload = {"chart": {"result": [{"meta": {
            "regularMarketPrice": 110.0, "chartPreviousClose": 100.0, "currency": "USD"}}]}}
        quote = parse_yahoo_chart_meta(payload, "BTC-USD", change_basis="24h")
        self.assertAlmostEqual(quote["change_pct"], 10.0, places=6)
        self.assertEqual(quote["change_basis"], "24h")
        self.assertIsNone(quote["as_of"])

    def test_chart_meta_invalid_price_returns_none(self):
        payload = {"chart": {"result": [{"meta": {"regularMarketPrice": 0}}]}}
        self.assertIsNone(parse_yahoo_chart_meta(payload, "X"))


class YahooFetchTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()

    async def test_quotes_partial_success_only_returns_ok_refs(self):
        def handler(request):
            url = str(request.url)
            if "BTC-USD" in url:
                return httpx.Response(200, json={"chart": {"result": [{"meta": {
                    "regularMarketPrice": 95000.0, "previousClose": 94000.0, "currency": "USD",
                    "shortName": "Bitcoin"}}]}})
            return httpx.Response(500, json={"error": "boom"})

        btc = parse_asset_ref("CRYPTO:BTC")
        gold = commodity_ref("GOLD")
        adapter = YahooAdapter()
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            out = await adapter.fetch_quotes(_ctx(client), [btc, gold])
        self.assertEqual(set(out.keys()), {"CRYPTO:BTC"})
        self.assertEqual(out["CRYPTO:BTC"]["change_basis"], "24h")

    async def test_quotes_all_fail_raises_for_facade_degradation(self):
        def handler(request):
            return httpx.Response(500, json={"error": "down"})

        refs = [parse_asset_ref("CRYPTO:BTC"), commodity_ref("GOLD")]
        adapter = YahooAdapter()
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            with self.assertRaises(Exception):
                await adapter.fetch_quotes(_ctx(client), refs)

    async def test_bars_skip_none_close_and_use_local_date(self):
        ts = 1766563200
        payload = {"chart": {"result": [{"timestamp": [ts, ts + 86400],
                                          "indicators": {"quote": [{"open": [10.0, 11.0], "high": [12.0, 13.0],
                                                                    "low": [9.0, 10.0], "close": [10.5, None],
                                                                    "volume": [100, 200]}]}}]}}

        def handler(request):
            return httpx.Response(200, json=payload)

        adapter = YahooAdapter()
        ref = parse_asset_ref("sh600519")
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            result = await adapter.fetch_bars(_ctx(client), ref, period="day")
        self.assertEqual(len(result["rows"]), 1)
        self.assertEqual(result["rows"][0]["time"], "2025-12-24")
        self.assertEqual(result["rows"][0]["close"], 10.5)


class BinanceTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()

    async def test_batch_ticker_maps_canonical_and_usdt_fields(self):
        item = {"symbol": "BTCUSDT", "lastPrice": "95000.0", "openPrice": "94000.0", "highPrice": "96000.0",
                "lowPrice": "93000.0", "priceChangePercent": "1.06", "volume": "1234.5", "quoteVolume": "117277500.0",
                "closeTime": 1766563200000}

        def handler(request):
            return httpx.Response(200, json=[item])

        adapter = BinanceAdapter()
        ref = parse_asset_ref("CRYPTO:BTC")
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            out = await adapter.fetch_quotes(_ctx(client), [ref])
        quote = out["CRYPTO:BTC"]
        self.assertEqual(quote["price"], 95000.0)
        self.assertEqual(quote["currency"], "USDT")
        self.assertEqual(quote["turnover_amount"], 117277500.0)
        self.assertEqual(quote["change_basis"], "24h")
        self.assertEqual(quote["as_of"], "2025-12-24T08:00:00+00:00")

    async def test_batch_failure_falls_back_to_single_pair(self):
        item = {"symbol": "ETHUSDT", "lastPrice": "3000.0", "openPrice": "2900.0", "highPrice": "3100.0",
                "lowPrice": "2800.0", "priceChangePercent": "3.45", "volume": "5000", "quoteVolume": "15000000.0",
                "closeTime": 1766563200000}

        def handler(request):
            if "symbols" in str(request.url):
                return httpx.Response(500, json={"error": "batch down"})
            return httpx.Response(200, json=item)

        adapter = BinanceAdapter()
        ref = parse_asset_ref("CRYPTO:ETH")
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            out = await adapter.fetch_quotes(_ctx(client), [ref])
        self.assertEqual(out["CRYPTO:ETH"]["price"], 3000.0)

    async def test_klines_field_indices(self):
        kline = [1766563200000, "100.0", "110.0", "90.0", "105.0", "1000.0", 1766649600000, "105000.0", "0", "0", "0", "0"]

        def handler(request):
            return httpx.Response(200, json=[kline])

        adapter = BinanceAdapter()
        ref = parse_asset_ref("CRYPTO:BTC")
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            result = await adapter.fetch_bars(_ctx(client), ref, period="day")
        row = result["rows"][0]
        self.assertEqual(row["close"], 105.0)
        self.assertEqual(row["turnover_amount"], 105000.0)
        self.assertEqual(row["time"], "2025-12-24")


class CoinGeckoTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()

    async def test_simple_price_parse_back_calculates_previous_close(self):
        payload = {"bitcoin": {"usd": 100.0, "usd_24h_change": 5.0, "usd_24h_vol": 1000000000.0,
                               "usd_market_cap": 2000000000000.0}}

        def handler(request):
            return httpx.Response(200, json=payload)

        adapter = CoinGeckoAdapter()
        ref = parse_asset_ref("CRYPTO:BTC")
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            out = await adapter.fetch_quotes(_ctx(client), [ref])
        quote = out["CRYPTO:BTC"]
        self.assertAlmostEqual(quote["previous_close"], 100.0 / 1.05, places=6)
        self.assertEqual(quote["turnover_amount"], 1000000000.0)
        self.assertEqual(quote["market_cap"], 2000000000000.0)
        self.assertIsNone(quote["as_of"])
        self.assertEqual(quote["change_basis"], "24h")

    async def test_bars_normalizes_date_time_and_source(self):
        rows = [{"time": date(2026, 12, 23), "open": 1.0, "high": 2.0, "low": 0.5, "close": 1.5, "volume": None}]

        async def fake_bars(client, symbol, period, adjustment, cutoff):
            return rows, "raw", "coingecko://bitcoin"

        adapter = CoinGeckoAdapter()
        ref = parse_asset_ref("CRYPTO:BTC")
        with patch("firewatch_adapters.coingecko.coingecko_bars", side_effect=fake_bars):
            result = await adapter.fetch_bars(_ctx(object()), ref, period="day")
        self.assertEqual(result["rows"][0]["time"], "2026-12-23")
        self.assertEqual(result["source"], "coingecko")
        self.assertEqual(result["source_url"], "coingecko://bitcoin")


if __name__ == "__main__":
    unittest.main()
