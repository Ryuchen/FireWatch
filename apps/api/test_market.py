import unittest
from datetime import datetime, timedelta

import httpx

from firewatch_chat import Research, parse_daily, parse_intraday
from firewatch_sources import CN, DataSources, normalize, now, parse_tencent, present


def quote_fixture(symbol, price, previous, volume, stamp):
    fields = [""] * 31
    for index, value in {1: symbol, 3: price, 4: previous, 6: volume, 30: stamp}.items():
        fields[index] = value
    return f'v_{symbol}="' + "~".join(fields) + '";'


def minute_fixture():
    return {"data": {"sz002815": {"m15": [
        ["202611270945", "12", "12.5", "13", "11", "20"],
        ["202611271000", "12.5", "13", "14", "12", "21"],
        ["202611271015", "13", "14", "15", "13", "22"],
    ]}}}


class MarketContractTests(unittest.IsolatedAsyncioTestCase):
    def test_tencent_quotes_across_three_exchanges(self):
        raw = "\n".join([
            quote_fixture("sz002815", "16.79", "15.26", "2182590", "20261127150000"),
            quote_fixture("hk00700", "352", "341", "21000.0", "2026/11/27 16:09:04"),
            quote_fixture("usAAPL", "358.54", "355.58", "22683910", "2026-11-27 13:00:01"),
        ])
        result = parse_tencent(raw, {"sz002815", "0700.HK", "AAPL"})
        self.assertEqual(set(result), {"sz002815", "0700.HK", "AAPL"})
        self.assertEqual(result["sz002815"]["volume"], 218259000)
        self.assertEqual(result["0700.HK"]["volume"], 21000)
        self.assertEqual(result["AAPL"]["as_of"], "2026-11-27T18:00:01+00:00")
        self.assertEqual(result["AAPL"]["currency"], "USD")
        self.assertEqual(result["0700.HK"]["source"], "tencent")
        self.assertTrue(present(result["0700.HK"], now() + timedelta(days=2))["stale"])

    def test_canonical_ticker_aliases(self):
        self.assertEqual(normalize("002815.SZ"), "sz002815")
        self.assertEqual(normalize("700.HK"), "0700.HK")
        self.assertEqual(normalize("920001"), "bj920001")
        with self.assertRaises(ValueError):
            normalize("002815.SH")

    def test_hong_kong_dual_counter_preserves_the_quoted_currency(self):
        raw = quote_fixture("hk80700", "320", "316", "10500", "2026/11/27 16:09:04").removesuffix('\";')
        raw += "~" * 45 + 'CNY\";'
        quote = parse_tencent(raw, {"80700.HK"})["80700.HK"]
        self.assertEqual(quote["currency"], "HKD")
        self.assertEqual(quote["quote_currency"], "CNY")

    def test_intraday_respects_completed_tencent_bar_end(self):
        result = parse_intraday(minute_fixture(), "sz002815", datetime(2026, 11, 27, 10, 5, tzinfo=CN))
        interval = result["intervals"]["30"]
        self.assertEqual(interval["last_bar"]["time"], "2026-11-27T10:00:00+08:00")
        self.assertEqual(interval["last_bar"]["close"], 13)
        self.assertEqual(interval["last_bar"]["volume"], 41)

    def test_hong_kong_daily_bar_is_withheld_before_auction_ends(self):
        response = {"data": {"hk00700": {"day": [
            ["2026-11-26", "339", "341", "345", "337", "120"],
            ["2026-11-27", "340", "352", "354", "339", "135"],
        ]}}}
        result, adjustment = parse_daily(response, "0700.HK", datetime(2026, 11, 27, 16, 5, tzinfo=CN))
        self.assertEqual([bar["date"] for bar in result], ["2026-11-26"])
        self.assertEqual(adjustment, "raw")

    async def test_disabled_sources_do_not_fetch(self):
        requests = []

        def reply(request):
            requests.append(str(request.url))
            return httpx.Response(200, json=minute_fixture())

        async with httpx.AsyncClient(transport=httpx.MockTransport(reply)) as client:
            sources = DataSources.parse({"quotes": False, "daily": False, "intraday": True})
            result = await Research().evidence(client, ["sz002815"], sources)
        self.assertEqual(len(requests), 1)
        self.assertIn("ifzq.gtimg.cn/appstock/app/kline/mkline", requests[0])
        self.assertEqual(result[0]["intraday"]["intervals"]["15"]["last_bar"]["close"], 14)
        self.assertIsNone(result[0]["quote"])
        self.assertNotIn("daily_source", result[0])
        with self.assertRaises(ValueError):
            DataSources.parse({"provider": "sina"})
