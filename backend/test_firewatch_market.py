from datetime import datetime
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs

import httpx

from firewatch_market import MarketResearch, intraday_values, rollup
from firewatch_sources import CN, normalize, quote_details, tencent_code


class MarketWorkspaceTests(unittest.IsolatedAsyncioTestCase):
    async def test_us_raw_fallback_only_accepts_an_unadjusted_day_series(self):
        def upstream(request):
            param = request.url.params["param"]
            symbol = param.split(",")[0]
            key = "day" if symbol == "usAAPL" else "qfqday"
            data = {symbol: {key: [["2026-11-27", "9", "10", "11", "8", "300"]]}}
            return httpx.Response(200, json={"data": data if param.endswith("qfq") else {}})

        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            market = MarketResearch(client)
            cutoff = datetime(2026, 11, 29, tzinfo=CN)
            rows, basis, source, _ = await market.series("AAPL", "day", "raw", cutoff)
            self.assertEqual(rows[0]["close"], 10)
            self.assertEqual(basis, "raw")
            self.assertTrue(source.endswith(",qfq"))
            rows, basis, source, _ = await market.series("TSLA", "day", "raw", cutoff)
            self.assertEqual((rows, basis, source), ([], "raw", None))

    def test_mainland_intraday_counts_regular_session_shares(self):
        node = {"data": {"date": "20261127", "data": [
            "0925 16 0", "0930 16 30", "1130 17 45", "1200 999 45", "1301 18 66",
            "1500 19 80", "1530 99 90",
        ]}, "qt": {"sz002815": ["", "", "", "", "15"]}}
        rows, previous = intraday_values(node, "sz002815", "sz002815", datetime(2026, 11, 27, 14, tzinfo=CN))
        self.assertEqual(previous, 15)
        self.assertEqual([(row["time"][11:16], row["volume"]) for row in rows],
                         [("09:30", 3000), ("11:30", 1500), ("13:01", 2100)])
        completed, _ = intraday_values(node, "sz002815", "sz002815", datetime(2026, 11, 27, 18, tzinfo=CN))
        self.assertEqual(completed[-1]["time"][11:16], "15:00")

    def test_weekly_candles_respect_trading_date_and_ohlcv(self):
        rows = [dict(time="2026-11-23", open=10, high=14, low=9, close=12, volume=150),
                dict(time="2026-11-27", open=12, high=15, low=11, close=13, volume=100),
                dict(time="2026-11-30", open=13, high=14, low=12, close=12, volume=110)]
        result = rollup(rows, "week")
        self.assertEqual(result[0], dict(time="2026-11-27", open=10, high=15, low=9, close=13, volume=250))
        self.assertEqual(result[1], rows[2])
        self.assertEqual(rows[0]["close"], 12)

    def test_quotes_keep_order_book_and_index_fields_distinct(self):
        fields = [""] * 51
        for i, value in {9: "12.02", 10: "2", 19: "12.05", 20: "3", 35: "11/1000/8123456",
                         37: "812", 44: "15", 45: "20", 47: "13.20"}.items():
            fields[i] = value
        quote = quote_details(fields, "sz002815")
        self.assertEqual(quote["bid"][0], {"price": 12.02, "size": 200})
        self.assertEqual(quote["ask"][0], {"price": 12.05, "size": 300})
        self.assertEqual(len(quote["ask"]), 5)
        self.assertEqual(quote["turnover_amount"], 8_123_456)
        self.assertEqual(quote["market_cap"], 2_000_000_000)
        self.assertEqual(tencent_code(normalize("hsi.hk")), "hkHSI")
        self.assertNotIn("bid", quote_details(fields, "HSI.HK"))

    async def test_disclosures_verify_issuer_and_separate_financials(self):
        def record(title, article, code="002815", issuer="1234"):
            return {"secCode": code, "orgId": issuer, "announcementTitle": title,
                    "adjunctUrl": f"finalpage/2026-11-27/{article}.PDF"}

        def upstream(request):
            if "topSearch" in request.url.path:
                return httpx.Response(200, json=[{"code": "000001", "orgId": "2345"}, {"code": "002815", "orgId": "1234"}])
            fields = parse_qs(request.content.decode())
            self.assertEqual(fields["stock"], ["002815,1234"])
            rows = [record("三季度报告", "annual"), record("年度报告摘要", "summary")] if "category" in fields else [
                record("<em>进展公告</em>", "notice"), record("无关公告", "other", issuer="2345"),
                record("无关证券", "other-stock", code="000001"), record("无效文件", "../escape"),
            ]
            return httpx.Response(200, json={"announcements": rows})

        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            result = await MarketResearch(client).announcements("sz002815")
        self.assertEqual([item["title"] for item in result["items"]], ["进展公告"])
        self.assertEqual(result["financials"], [{"title": "三季度报告", "date": "2026-11-27",
                                               "url": "https://static.cninfo.com.cn/finalpage/2026-11-27/annual.PDF"}])


class DailyFallbackTests(unittest.IsolatedAsyncioTestCase):
    async def test_qfq_degrades_to_raw_when_alt_channels_only_serve_raw(self):
        calls = []

        async def eastmoney(client, symbol, period, basis, cutoff):
            calls.append(("eastmoney", basis))
            raise httpx.ConnectError("server disconnected")

        async def sina(client, symbol, period, basis, cutoff):
            calls.append(("sina", basis))
            if basis != "raw":
                return [], None, None
            row = dict(time="2026-12-04T00:00:00", open=9.0, high=11.0, low=8.0, close=10.0, volume=1000.0)
            return [row], "raw", "https://sina.test/day"

        async with httpx.AsyncClient() as client:
            market = MarketResearch(client)
            with patch("firewatch_market.BAR_CHANNELS", {"eastmoney": eastmoney, "sina": sina}):
                rows, basis, source, _ = await market.daily_fallback(
                    "sh600519", "day", "qfq", datetime(2026, 12, 5, tzinfo=CN))
        self.assertEqual(basis, "raw")
        self.assertEqual(rows[0]["close"], 10.0)
        self.assertEqual(source, "https://sina.test/day")
        self.assertEqual(calls, [("eastmoney", "qfq"), ("sina", "qfq"),
                                 ("eastmoney", "raw"), ("sina", "raw")])

    async def test_a_raw_request_tries_the_chain_once(self):
        calls = []

        async def eastmoney(client, symbol, period, basis, cutoff):
            calls.append(("eastmoney", basis))
            raise httpx.ConnectError("server disconnected")

        async def sina(client, symbol, period, basis, cutoff):
            calls.append(("sina", basis))
            row = dict(time="2026-12-04T00:00:00", open=9.0, high=11.0, low=8.0, close=10.0, volume=1000.0)
            return [row], "raw", "https://sina.test/day"

        async with httpx.AsyncClient() as client:
            market = MarketResearch(client)
            with patch("firewatch_market.BAR_CHANNELS", {"eastmoney": eastmoney, "sina": sina}):
                rows, basis, source, _ = await market.daily_fallback(
                    "sh600519", "day", "raw", datetime(2026, 12, 5, tzinfo=CN))
        self.assertEqual(basis, "raw")
        self.assertEqual(calls, [("eastmoney", "raw"), ("sina", "raw")])

    async def test_nothing_available_still_falls_back_to_the_warehouse(self):
        async def empty(client, symbol, period, basis, cutoff):
            return [], None, None

        async with httpx.AsyncClient() as client:
            market = MarketResearch(client)
            with patch("firewatch_market.BAR_CHANNELS", {"eastmoney": empty, "sina": empty}):
                rows, basis, source, _ = await market.daily_fallback(
                    "sh600519", "day", "qfq", datetime(2026, 12, 5, tzinfo=CN))
        self.assertEqual((rows, basis, source), ([], "qfq", None))
