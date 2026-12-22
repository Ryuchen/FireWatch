"""Alt-channel adapters: parsers, rate gates and fallback chains."""

from datetime import datetime, timezone
import asyncio
import os
import unittest
from unittest.mock import patch

import httpx

from firewatch_data import (ALL_MARKETS, BAR_CHANNELS, CHAIN, GATES, INTRADAY_CHANNELS, PROVIDERS,
                            QUOTE_CHANNELS, RateGate, YAHOO_UA, call, chain_for, classify,
                            eastmoney_bars, eastmoney_intraday, eastmoney_quotes, fetch_quotes_chain,
                            parse_em_bars, parse_em_quotes, parse_sina, parse_sina_bars, parse_yahoo_bars,
                            sina_bars, sina_code, stamp_quote_quality, yahoo_bars, yahoo_minutes,
                            yahoo_quotes, yahoo_symbol)
from firewatch_breaker import reset_breakers
from firewatch_market import MarketResearch
from firewatch_sources import CN


async def _silent_baostock(client, symbol, period, adjustment, cutoff, limit=1023):
    """Hermetic stand-in for the baostock channel.

    The real channel speaks raw TCP (not httpx), so unit tests that walk the
    CN bars fallback chain would otherwise reach public-api.baostock.com and
    pull live rows through empty windows (B4 forensics, 2026-12-07)."""
    return [], None, None


async def _silent_akshare(client, symbol, period, adjustment, cutoff):
    """Hermetic stand-in for the akshare channel.

    AkShare uses requests (not httpx), so MockTransport 500 responses do not block it.
    This stand-in keeps chain-failure tests hermetic."""
    return [], None, None


async def _silent_yfinance(client, symbol, period, adjustment, cutoff):
    """Hermetic stand-in for the yfinance channel.

    yfinance performs its own HTTP calls, so MockTransport 500 responses do not block it.
    This stand-in keeps chain-failure tests hermetic."""
    return [], None, None


async def _silent_coingecko(client, symbol, period, adjustment, cutoff):
    """Hermetic stand-in for the CoinGecko channel.

    CoinGecko would otherwise call its own public API; this keeps chain-failure tests hermetic."""
    return [], None, None


async def _silent_fred(client, symbol, period, adjustment, cutoff):
    """Hermetic stand-in for the FRED channel.

    FRED would otherwise call the St. Louis Fed API; this keeps chain-failure tests hermetic."""
    return [], None, None


class ParseTests(unittest.TestCase):
    def test_sina_quote_fields_become_share_counted_quotes(self):
        raw = ('hq_str_sh600519="贵州茅台,1470.580,1481.060,1486.070,1494.740,1462.000,1486.000,1486.060,'
               '2372746,3502655779.000,100,1486.000,500,1485.000,100,1484.650,100,1484.570,200,1484.190,'
               '300,1486.060,600,1486.070,200,1486.810,200,1486.820,200,1486.900,2026-12-02,11:30:00,00,"\n')
        quote = parse_sina(raw, {"sh600519"})
        self.assertEqual(list(quote), ["sh600519"])
        found = quote["sh600519"]
        self.assertEqual(found["price"], 1486.07)
        self.assertEqual(found["previous_close"], 1481.06)
        self.assertEqual(found["volume"], 2372746)
        self.assertEqual(found["turnover_amount"], 3502655779.0)
        self.assertEqual(found["source"], "sina")
        self.assertEqual(found["as_of"], "2026-12-02T03:30:00+00:00")
        self.assertEqual(sina_code("0700.HK"), "hk00700")

    def test_sina_hong_kong_rows_use_their_own_field_layout(self):
        raw = ('hq_str_hk00700="TENCENT,腾讯控股,347.200,350.000,351.400,339.000,340.200,-9.800,-2.800,'
               '340.00000,340.20001,3528086593,10256665,0.000,0.000,631.641,333.000,2026/12/02,11:21";\n')
        found = parse_sina(raw, {"0700.HK"})["0700.HK"]
        self.assertEqual(found["price"], 340.2)
        self.assertEqual(found["previous_close"], 350.0)
        self.assertEqual(found["volume"], 10256665)
        self.assertEqual(found["currency"], "HKD")
        self.assertEqual(found["name"], "腾讯控股")
        self.assertEqual(found["as_of"], "2026-12-02T03:21:00+00:00")

    def test_sina_carries_the_hong_kong_indices_under_their_ticker(self):
        self.assertEqual(sina_code("HSI.HK"), "hkHSI")
        self.assertEqual(sina_code("HSCEI.HK"), "hkHSCEI")
        self.assertIsNone(sina_code("HSI.HK.SI"))
        raw = ('hq_str_hkHSI="HSI,恒生指数,22635.020,22800.889,22721.590,22466.870,22599.330,-201.559,'
               '-0.884,0.00000,0.00000,115968950,6781905447,0.000,0.000,28056.100,21915.880,2026/12/02,13:22";\n')
        found = parse_sina(raw, {"HSI.HK"})["HSI.HK"]
        self.assertEqual(found["price"], 22599.33)
        self.assertEqual(found["previous_close"], 22800.889)
        self.assertEqual(found["source"], "sina")
        self.assertEqual(found["as_of"], "2026-12-02T05:22:00+00:00")

    def test_eastmoney_quote_rows_normalise_units_and_markets(self):
        payload = {"data": {"diff": [
            {"f13": 1, "f12": "600519", "f14": "贵州茅台", "f2": 1486.07, "f3": 0.34, "f5": 23727,
             "f6": 3502655779.0, "f15": 1494.74, "f16": 1462.0, "f17": 1470.58, "f18": 1481.06,
             "f20": 185000000000.0, "f21": 185000000000.0},
            {"f13": 128, "f12": "00700", "f14": "腾讯控股", "f2": 341.2, "f3": -2.51, "f5": 10526845,
             "f6": 3580000000.0, "f15": 351.4, "f16": 339.0, "f17": 347.2, "f18": 350.0},
            {"f13": 10, "f12": "AAPL", "f2": 10.0},
        ]}}
        found = parse_em_quotes(payload, {"sh600519", "0700.HK", "AAPL"})
        self.assertEqual(sorted(found), ["0700.HK", "sh600519"])
        self.assertEqual(found["sh600519"]["volume"], 2372700)
        self.assertEqual(found["sh600519"]["currency"], "CNY")
        self.assertEqual(found["0700.HK"]["volume"], 10526845)
        self.assertEqual(found["0700.HK"]["currency"], "HKD")
        self.assertEqual(found["0700.HK"]["confidence"], "medium")

    def test_bare_symbols_drop_out_of_secids_without_touching_the_network(self):
        """em_secid needs a market prefix; a bare code is skipped, a mixed list still fetches the valid one.

        The B3 forensics read this early empty return as a parse bug — the live ulist payload shape
        (f13 as int, f12 as str) is pinned by the test above and verified against push2 on 2026-12-07.
        """
        seen = []

        def upstream(request):
            seen.append(str(request.url.params.get("secids")))
            return httpx.Response(200, json={"data": {"diff": [
                {"f13": 1, "f12": "600519", "f14": "贵州茅台", "f2": 1529.78, "f3": 1.11,
                 "f5": 35573, "f18": 1513.0}]}})

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                bare = await eastmoney_quotes(client, ["600519"])
                mixed = await eastmoney_quotes(client, ["sh600519", "600519"])
                return bare, mixed

        bare, mixed = asyncio.run(run())
        self.assertEqual(bare, {})
        self.assertEqual(seen, ["1.600519"])
        self.assertEqual(list(mixed), ["sh600519"])

    def test_eastmoney_kline_rows_validate_and_drop_future_dates(self):
        payload = {"data": {"klines": [
            "2026-11-27,9.00,10.00,11.00,8.00,300,2400,1.0,0.1,0.2",
            "2026-11-28,9.00,10.00,11.00,8.00,300,2400,1.0,0.1,0.2",
            "2026-11-25,-312.68,-300.0,-290.0,-320.0,100,1000,1.0,0.1,0.2",
            "2026-11-26,9.00,10.00,11.00,8.00",
        ]}}
        rows = parse_em_bars(payload, "sh600519", datetime(2026, 11, 27, 16, tzinfo=CN))
        self.assertEqual([row["time"][:10] for row in rows], ["2026-11-27"])
        self.assertEqual(rows[0]["volume"], 30000)
        self.assertEqual(rows[0]["amount"], 2400)

    def test_sina_kline_accepts_unquoted_keys(self):
        text = '[{day:"2026-11-26 00:00:00",open:9,high:11,low:8,close:10,volume:3000},' \
               '{day:"2026-11-27 00:00:00",open:9,high:11,low:8,close:10,volume:3000}]'
        rows = parse_sina_bars(text, "sh600519", datetime(2026, 11, 27, 16, tzinfo=CN))
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0]["close"], 10)
        self.assertEqual(parse_sina_bars("not json", "sh600519", datetime(2026, 11, 27, tzinfo=CN)), [])

    def test_yahoo_chart_rows_use_exchange_timezones(self):
        payload = {"chart": {"result": [{
            "meta": {"regularMarketPrice": 10.0},
            "timestamp": [1764259200, 1764345600],
            "indicators": {"quote": [{"open": [9.0, 9.0], "high": [11.0, None],
                                     "low": [8.0, 8.0], "close": [10.0, 10.0], "volume": [3000, 2500]}]},
        }]}}
        rows, price = parse_yahoo_bars(payload, "AAPL", datetime(2026, 11, 28, 20, tzinfo=timezone.utc))
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["volume"], 3000)
        self.assertEqual(price, 10.0)
        separated = {"chart": {"result": [{
            "timestamp": [1764259200],
            "indicators": {"quote": [{"open": [9.0], "high": [11.0], "low": [8.0], "close": [10.0]}],
                           "volume": [[3000]]}}]}}
        self.assertEqual(parse_yahoo_bars(separated, "AAPL", datetime(2026, 11, 28, 20, tzinfo=timezone.utc))[0][0]["volume"], 3000)
        self.assertEqual(yahoo_symbol("sh600519"), "600519.SS")
        self.assertEqual(yahoo_symbol("0700.HK"), "0700.HK")


class GateTests(unittest.TestCase):
    def test_classify_separates_blocking_retry_and_schema(self):
        request = httpx.Request("GET", "https://push2.eastmoney.com/api")
        blocked = httpx.Response(403, request=request, headers={"cf-mitigated": "challenge"})
        throttled = httpx.Response(429, request=request)
        missing = httpx.Response(404, request=request)
        self.assertEqual(classify(httpx.HTTPStatusError("x", request=request, response=blocked)), "blocked")
        self.assertEqual(classify(httpx.HTTPStatusError("x", request=request, response=throttled)), "retry")
        self.assertEqual(classify(httpx.HTTPStatusError("x", request=request, response=missing)), "schema")
        self.assertEqual(classify(httpx.ConnectError("x")), "retry")
        self.assertEqual(classify(ValueError("bad json")), "schema")

    def test_blocked_provider_gets_a_cooldown(self):
        async def upstream(request):
            return httpx.Response(429, request=request)

        async def attempt():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                with self.assertRaises(httpx.HTTPStatusError):
                    await call(client, "sina", "https://hq.sinajs.cn/list=sh600519")

        gate = RateGate(10, 5)
        saved = GATES.get("sina")
        GATES["sina"] = gate
        try:
            asyncio.run(attempt())
            self.assertFalse(gate.ready())
        finally:
            if saved:
                GATES["sina"] = saved

    def test_chains_are_primary_first(self):
        self.assertEqual(chain_for("quote", "CN"), ("tencent", "sina", "eastmoney"))
        self.assertEqual(chain_for("bars", "HK")[0], "tencent")
        self.assertEqual(chain_for("quote", "HK"), ("tencent", "sina", "eastmoney"))
        self.assertEqual(chain_for("quote", "SG"), ("yahoo",))
        self.assertEqual(chain_for("bars", "unknown"), chain_for("bars", "CN"))

    def test_preferred_provider_is_moved_to_front(self):
        self.assertEqual(chain_for("bars", "CN", preferred="apilot")[0], "apilot")
        us = chain_for("bars", "US", preferred="apilot")
        self.assertEqual(us[0], "apilot")
        self.assertIn("tencent", us)
        self.assertEqual(chain_for("bars", "HK", preferred="apilot"), chain_for("bars", "HK"))


class FetchTests(unittest.IsolatedAsyncioTestCase):
    async def test_eastmoney_daily_bars_are_returned_with_their_own_provenance(self):
        def upstream(request):
            self.assertEqual(request.headers["Referer"], "https://quote.eastmoney.com/")
            self.assertEqual(request.url.params["klt"], "101")
            return httpx.Response(200, json={"data": {"klines": ["2026-11-27,9.0,10.0,11.0,8.0,300,2400"]}})
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            rows, basis, url = await eastmoney_bars(client, "sh600519", "day", "qfq",
                                                    datetime(2026, 11, 27, 16, tzinfo=CN))
        self.assertEqual(rows[0]["close"], 10.0)
        self.assertEqual(basis, "qfq")
        self.assertIn("push2his.eastmoney.com", url)

    async def test_sina_and_yahoo_only_serve_unadjusted_series(self):
        async with httpx.AsyncClient(transport=httpx.MockTransport(lambda request: httpx.Response(200, json={}))) as client:
            self.assertEqual(await sina_bars(client, "sh600519", "day", "qfq", datetime(2026, 11, 27, tzinfo=CN)),
                             ([], None, None))
            self.assertEqual(await yahoo_bars(client, "AAPL", "day", "qfq", datetime(2026, 11, 27, tzinfo=CN)),
                             ([], None, None))
            self.assertEqual(await eastmoney_bars(client, "AAPL", "day", "qfq", datetime(2026, 11, 27, tzinfo=CN)),
                             ([], None, None))

    async def test_yahoo_channels_send_a_declared_user_agent(self):
        """Yahoo's edge 429s the python-httpx default UA (verified live 2026-12-07), so every
        yahoo channel declares a tool UA — otherwise the warehouse alt loop and the US minute
        fallback keep failing and trip the yahoo breaker."""
        seen = []

        def upstream(request):
            seen.append(request.headers.get("user-agent"))
            return httpx.Response(200, json={"chart": {"result": [{
                "meta": {"regularMarketPrice": 10.0, "regularMarketPreviousClose": 9.0,
                         "regularMarketTime": 1764259200},
                "timestamp": [1764259200],
                "indicators": {"quote": [{"open": [9.0], "high": [11.0], "low": [8.0],
                                          "close": [10.0], "volume": [3000]}]},
            }]}})

        reset_breakers()
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            await yahoo_minutes(client, "AAPL", datetime(2026, 11, 28, 20, tzinfo=timezone.utc))
            await yahoo_bars(client, "AAPL", "day", "raw", datetime(2026, 11, 28, 20, tzinfo=timezone.utc))
            await yahoo_quotes(client, ["AAPL"])
        self.assertEqual(len(seen), 3)
        for ua in seen:
            self.assertEqual(ua, YAHOO_UA)

    async def test_eastmoney_intraday_returns_minutes_and_previous_close(self):
        def upstream(request):
            return httpx.Response(200, json={"data": {"preClose": 15.0,
                                                      "klines": ["2026-11-27 09:31,16.0,16.2,16.4,15.9,1200,0.0"]}})
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            rows, previous, url = await eastmoney_intraday(client, "sz002815", datetime(2026, 11, 27, 15, tzinfo=CN))
        self.assertEqual(previous, 15.0)
        self.assertEqual(rows[0]["close"], 16.2)
        self.assertEqual(rows[0]["volume"], 120000)
        self.assertIn("trends2", url)

    async def test_yahoo_minutes_keep_only_the_fields_the_minute_view_needs(self):
        def upstream(request):
            self.assertEqual(request.url.params["interval"], "1m")
            self.assertEqual(request.url.params["range"], "1month")
            return httpx.Response(200, json={"chart": {"result": [{
                "meta": {"chartPreviousClose": 190.0, "regularMarketPrice": 195.0},
                "timestamp": [1764259200, 1764259260],
                "indicators": {"quote": [{"open": [190.0, 194.0], "high": [192.0, 196.0],
                                          "low": [189.0, 193.0], "close": [191.0, 195.0],
                                          "volume": [1000, 2000]}]}}]}})
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            rows, previous, url = await yahoo_minutes(client, "AAPL", datetime(2026, 11, 28, 21, tzinfo=CN))
        self.assertEqual(previous, 190.0)
        # 1764259200 is 2025-11-27T16:00Z, stamped in the exchange timezone.
        self.assertEqual([row["time"] for row in rows], ["2025-11-27T11:00-05:00", "2025-11-27T11:01-05:00"])
        self.assertEqual(rows[1]["close"], 195.0)
        self.assertEqual(rows[1]["volume"], 2000)
        self.assertEqual(sorted(rows[0]), ["close", "time", "volume"])
        self.assertIn("query1.finance.yahoo.com", url)

    async def test_yahoo_minutes_are_not_offered_for_mainland_symbols(self):
        async with httpx.AsyncClient(transport=httpx.MockTransport(lambda request: httpx.Response(200, json={}))) as client:
            self.assertEqual(await yahoo_minutes(client, "sh600519", datetime(2026, 11, 27, tzinfo=CN)),
                             ([], None, None))

    async def test_quote_chain_falls_back_and_reports_the_failed_channel(self):
        def upstream(request):
            if "qt.gtimg.cn" in request.url.host:
                return httpx.Response(503)
            if "push2.eastmoney.com" in request.url.host:
                return httpx.Response(200, json={"data": {"diff": []}})
            self.assertEqual(request.headers["Referer"], "https://finance.sina.com.cn/")
            return httpx.Response(200, text='v_sh600519="贵州茅台,1470,1481,1477,1481,1470,1,1,7103000,1,'
                                            '0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,2026-11-27,15:00:00,9"\n')
        report = {}
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            found = await fetch_quotes_chain(client, {"sh600519"}, report)
        self.assertEqual(list(found), ["sh600519"])
        self.assertEqual(found["sh600519"]["source"], "sina")
        self.assertEqual(report, {"tencent": "HTTPStatusError"})


class SeriesFallbackTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        patcher = patch.dict("firewatch_data.BAR_CHANNELS", {"baostock": _silent_baostock})
        patcher.start()
        self.addCleanup(patcher.stop)

    async def test_market_series_degrades_to_eastmoney(self):
        def upstream(request):
            if "gtimg.cn" in request.url.host:
                return httpx.Response(200, json={"data": {"sz002815": {}}})
            return httpx.Response(200, json={"data": {"klines": ["2026-11-27,9.0,10.0,11.0,8.0,300,2400"]}})
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            market = MarketResearch(client)
            rows, basis, source, _ = await market.series("sz002815", "day", "qfq",
                                                          datetime(2026, 11, 27, 16, tzinfo=CN))
        self.assertEqual(rows[0]["close"], 10.0)
        self.assertEqual(basis, "qfq")
        self.assertIn("eastmoney", source)

    async def test_market_minute_degrades_to_eastmoney(self):
        def upstream(request):
            if "gtimg.cn" in request.url.host:
                return httpx.Response(200, json={"data": {"sz002815": {"m15": []}}})
            return httpx.Response(200, json={"data": {"preClose": 15.0,
                                                      "klines": ["2026-11-27 09:31,16.0,16.2,16.4,15.9,1200,0.0"]}})
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            market = MarketResearch(client)
            rows, basis, source, previous = await market.series("sz002815", "m15", "raw",
                                                                 datetime(2026, 11, 27, 15, tzinfo=CN))
        self.assertEqual(rows[0]["close"], 16.2)
        self.assertEqual(previous, 15.0)
        self.assertIn("trends2", source)

    async def test_hong_kong_minutes_degrade_to_yahoo(self):
        def upstream(request):
            if "gtimg.cn" in request.url.host:
                return httpx.Response(200, json={"data": {"hk00700": {"m15": []}}})
            return httpx.Response(200, json={"chart": {"result": [{
                "meta": {"chartPreviousClose": 340.0},
                "timestamp": [1764259260],
                "indicators": {"quote": [{"open": [341.0], "high": [342.0], "low": [340.0],
                                          "close": [341.5], "volume": [3000]}]}}]}})
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            market = MarketResearch(client)
            rows, basis, source, previous = await market.series("0700.HK", "m15", "raw",
                                                                 datetime(2026, 11, 28, 16, tzinfo=CN))
        self.assertEqual(rows[0]["close"], 341.5)
        self.assertEqual(previous, 340.0)
        self.assertIn("yahoo", source)

    async def test_every_channel_failing_still_reports_no_rows(self):
        with patch.dict("firewatch_data.BAR_CHANNELS",
                        {"baostock": _silent_baostock, "akshare": _silent_akshare,
                         "yfinance": _silent_yfinance, "coingecko": _silent_coingecko,
                         "fred": _silent_fred},
                        clear=False):
            async with httpx.AsyncClient(transport=httpx.MockTransport(lambda request: httpx.Response(500))) as client:
                market = MarketResearch(client)
                rows, basis, source, _ = await market.series("sh600519", "day", "qfq",
                                                              datetime(2026, 11, 27, 16, tzinfo=CN))
        self.assertEqual((rows, basis, source), ([], "qfq", None))
        self.assertEqual(set(BAR_CHANNELS), {
            "eastmoney", "sina", "yahoo", "baostock", "akshare",
            "apilot", "yfinance", "coingecko", "fred"
        })

    async def test_preferred_provider_skips_primary_and_uses_named_channel(self):
        seen = []

        async def fake_apilot(client, symbol, period, adjustment, cutoff):
            seen.append("apilot")
            return [{"time": "2026-11-27T00:00:00+00:00", "open": 9.0, "high": 10.0,
                     "low": 8.0, "close": 9.5, "volume": 1000.0,
                     "source": "apilot", "source_url": "https://data.alphapilot.tech"}], "raw", "https://data.alphapilot.tech"

        with patch.dict("firewatch_data.BAR_CHANNELS", {"apilot": fake_apilot}, clear=False):
            async with httpx.AsyncClient(transport=httpx.MockTransport(lambda request: httpx.Response(500))) as client:
                market = MarketResearch(client)
                rows, basis, source, _ = await market.series("sh600519", "day", "raw",
                                                              datetime(2026, 11, 27, 16, tzinfo=CN),
                                                              preferred="apilot")
        self.assertEqual(seen, ["apilot"])
        self.assertEqual(rows[0]["close"], 9.5)
        self.assertEqual(basis, "raw")
        self.assertIn("alphapilot", source)


class ChainPriorityTests(unittest.TestCase):
    def test_default_order_is_unchanged(self):
        self.assertEqual(chain_for("quote", "CN"), ("tencent", "sina", "eastmoney"))
        self.assertEqual(chain_for("bars", "US"), ("tencent", "yahoo", "apilot", "yfinance", "coingecko", "fred"))

    def test_priority_reorders_the_chain(self):
        with patch.dict(os.environ, {"FIREWATCH_PRIORITY_TENCENT": "5"}):
            self.assertEqual(chain_for("quote", "CN"), ("sina", "eastmoney", "tencent"))

    def test_negative_priority_moves_a_provider_forward(self):
        with patch.dict(os.environ, {"FIREWATCH_PRIORITY_SINA": "-1"}):
            self.assertEqual(chain_for("quote", "CN"), ("sina", "tencent", "eastmoney"))

    def test_invalid_priority_falls_back_to_zero(self):
        with patch.dict(os.environ, {"FIREWATCH_PRIORITY_TENCENT": "abc"}):
            self.assertEqual(chain_for("quote", "CN"), ("tencent", "sina", "eastmoney"))

    def test_single_provider_chain_is_untouched(self):
        with patch.dict(os.environ, {"FIREWATCH_PRIORITY_YAHOO": "9"}):
            self.assertEqual(chain_for("quote", "SG"), ("yahoo",))


class ChainChannelConsistencyTests(unittest.TestCase):
    def test_every_chained_provider_has_a_channel(self):
        # Convention pinned by the CHAIN comment: chain[0] is the _get primary, chain[1:]
        # are channel fallbacks; quote chains use every provider. A provider without a
        # channel is silently skipped by daily_fallback/minute_fallback — a dead entry.
        for (capability, market), providers in CHAIN.items():
            if capability == "quote":
                for provider in providers:
                    self.assertIn(provider, QUOTE_CHANNELS,
                                    f"quote/{market} chains {provider} with no channel")
            elif capability in ("bars", "intraday"):
                channels = BAR_CHANNELS if capability == "bars" else INTRADAY_CHANNELS
                for provider in providers[1:]:
                    self.assertIn(provider, channels,
                                    f"{capability}/{market} fallback chains {provider} with no channel")

    def test_us_intraday_chain_has_a_yahoo_fallback(self):
        # ("intraday","US") used to be ("yahoo",) alone: minute_fallback walks [1:], so
        # US m15/m30/m60 always came back empty. tencent's LINE_URL is the _get primary.
        self.assertEqual(chain_for("intraday", "US"), ("tencent", "yahoo"))

    def test_baostock_joins_the_cn_bars_chain_last(self):
        # Baostock is near the end: the wire protocol is the most fragile channel, but
        # besides eastmoney it is a native qfq source. AkShare sits ahead as a free,
        # stable, native-qfq A-share source. apilot, yfinance and fred follow as
        # additional optional daily sources after the existing free channels.
        self.assertEqual(chain_for("bars", "CN"), ("tencent", "eastmoney", "sina", "akshare", "baostock", "apilot", "yfinance", "fred"))
        self.assertIn("baostock", BAR_CHANNELS)
        self.assertIn("akshare", BAR_CHANNELS)
        self.assertIsNotNone(PROVIDERS["baostock"].supports("bars", "CN"))
        self.assertIsNotNone(PROVIDERS["akshare"].supports("bars", "CN"))

class CoverageMatrixTests(unittest.TestCase):
    """The capability boundary is a test, not a doc. Every chain entry must be
    registered in PROVIDERS and support its capability×market; every registered
    provider must earn a chain slot; and the covered matrix is pinned here —
    today's gaps (intraday JP/KR/SG, fundamentals outside CN, disclosures and
    constituents outside CN/US/HK, pool outside CN) are deliberate, so adding
    or dropping a chain forces a deliberate matrix edit."""

    EXPECTED_COVERAGE = (
        {("quote", market) for market in ALL_MARKETS}
        | {("bars", market) for market in ALL_MARKETS}
        | {("intraday", "CN"), ("intraday", "HK"), ("intraday", "US")}
        | {("fundamentals", "CN")}
        | {("disclosures", "CN"), ("disclosures", "US"), ("disclosures", "HK")}
        | {("pool", "CN")}
        | {("constituents", "CN"), ("constituents", "US"), ("constituents", "HK")}
    )

    def test_coverage_matrix_is_pinned(self):
        self.assertEqual(set(CHAIN), self.EXPECTED_COVERAGE)

    def test_every_chained_provider_supports_the_capability_and_market(self):
        for (capability, market), providers in CHAIN.items():
            for provider in providers:
                self.assertIn(provider, PROVIDERS,
                              f"{capability}/{market} chains unregistered {provider}")
                self.assertIsNotNone(PROVIDERS[provider].supports(capability, market),
                                     f"{provider} does not support {capability}/{market}")

    def test_every_registered_provider_appears_in_a_chain(self):
        chained = {provider for chain in CHAIN.values() for provider in chain}
        self.assertEqual(set(PROVIDERS) - chained, set(),
                         "registered providers never chained: " + str(set(PROVIDERS) - chained))


class QualityMetadataTests(unittest.TestCase):
    """dsa-style quote quality pair: additive keys stamped at the single store entrance."""

    def complete(self, source="tencent", symbol="sh600519", **overrides):
        row = {"source": source, "symbol": symbol, "price": 10.0, "previous_close": 9.5,
               "open": 9.6, "high": 10.2, "low": 9.5, "volume": 1000,
               "as_of": "2026-12-07T07:00:00+00:00"}
        row.update(overrides)
        return row

    def test_complete_row_from_an_undeclared_delay_source_is_live(self):
        row = stamp_quote_quality(self.complete(), "sh600519")
        self.assertEqual(row["data_quality"], "live")
        self.assertEqual(row["missing_fields"], [])

    def test_declared_delay_outranks_missing_fields(self):
        row = self.complete(source="yahoo", symbol="AAPL")
        row.pop("high")
        stamp_quote_quality(row, "AAPL")   # Yahoo declares a 15-second lag for US quotes
        self.assertEqual(row["data_quality"], "delayed")
        self.assertEqual(row["missing_fields"], ["high"])

    def test_missing_fields_follow_canonical_order(self):
        row = self.complete()
        for name in ("open", "high", "low"):
            row.pop(name)
        stamp_quote_quality(row, "sh600519")
        self.assertEqual(row["data_quality"], "partial")
        self.assertEqual(row["missing_fields"], ["open", "high", "low"])

    def test_remember_stamps_every_row_entering_the_store(self):
        from server import Market
        market = Market(client=None)
        market.remember("sh600519", self.complete())
        stored = market.quotes["sh600519"]
        self.assertEqual(stored["data_quality"], "live")
        self.assertEqual(stored["missing_fields"], [])

    def test_prefer_rejected_rows_are_neither_stored_nor_stamped(self):
        from server import Market
        market = Market(client=None)
        market.remember("sh600519", self.complete())
        older = self.complete(price=9.0, as_of="2026-12-07T06:00:00+00:00")
        market.remember("sh600519", older)
        self.assertNotIn("data_quality", older)
        self.assertEqual(market.quotes["sh600519"]["price"], 10.0)
