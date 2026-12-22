from datetime import datetime
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs

import httpx
from fastapi.testclient import TestClient

from firewatch_market import MarketResearch, board_of, intraday_values, limit_violations, rollup
from server import app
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
            with patch("firewatch_market.chain_for", return_value=[]):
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


class QcTests(unittest.TestCase):
    def test_board_of_maps_cn_prefixes_and_skips_indices_bshares_foreign(self):
        self.assertEqual(board_of("sh600519"), "main")
        self.assertEqual(board_of("sz000001"), "main")
        self.assertEqual(board_of("sz002815"), "main")
        self.assertEqual(board_of("sh688111"), "star")
        self.assertEqual(board_of("sz300750"), "chinext")
        self.assertEqual(board_of("bj920748"), "bse")
        self.assertEqual(board_of("bj430047"), "bse")
        self.assertIsNone(board_of("sh000001"))  # index
        self.assertIsNone(board_of("sz399001"))  # index
        self.assertIsNone(board_of("sh900901"))  # B-share
        self.assertIsNone(board_of("0700.HK"))
        self.assertIsNone(board_of("AAPL"))

    def test_main_band_flags_one_tick_over_but_not_at_limit(self):
        rows = [{"time": "2026-12-01", "close": 10.00},
                {"time": "2026-12-02", "close": 11.00},   # +10.00% exactly → clean
                {"time": "2026-12-03", "close": 12.11}]   # 11×1.1=12.10, one tick over → flagged
        self.assertEqual(limit_violations(rows, "sh600519"),
                         [{"time": "2026-12-03", "close": 12.11, "previous_close": 11.00,
                           "limit": 0.10, "board": "main"}])

    def test_star_and_bse_bands(self):
        star = [{"time": "d1", "close": 10.0}, {"time": "d2", "close": 12.0}, {"time": "d3", "close": 14.41}]
        self.assertEqual([v["board"] for v in limit_violations(star, "sh688111")], ["star"])
        bse = [{"time": "d1", "close": 10.0}, {"time": "d2", "close": 13.0}, {"time": "d3", "close": 16.91}]
        self.assertEqual([v["board"] for v in limit_violations(bse, "bj920748")], ["bse"])

    def test_exchange_rounding_edge_is_clean_at_limit_and_flagged_a_tick_over(self):
        # prev 10.05 → exchange limit-up 11.06 (11.055 rounded); at-limit clean, then 12.18 over 11.06×1.1=12.166
        edge = [{"time": "d1", "close": 10.05}, {"time": "d2", "close": 11.06}, {"time": "d3", "close": 12.18}]
        self.assertEqual([v["time"] for v in limit_violations(edge, "sz000001")], ["d3"])
        # downside: 9.90 → limit-down 8.91; at-limit 8.91 clean, one tick under 8.90 flagged
        at_limit = [{"time": "d1", "close": 11.00}, {"time": "d2", "close": 9.90}, {"time": "d3", "close": 8.91}]
        self.assertEqual(limit_violations(at_limit, "sz000001"), [])
        down = [{"time": "d1", "close": 11.00}, {"time": "d2", "close": 9.90}, {"time": "d3", "close": 8.90}]
        out = limit_violations(down, "sz000001")
        self.assertEqual([v["time"] for v in out], ["d3"])
        self.assertEqual(out[0]["previous_close"], 9.90)

    def test_first_row_single_row_and_broken_chain_stay_quiet(self):
        self.assertEqual(limit_violations([{"time": "d1", "close": 99.0}], "sh600519"), [])
        broken = [{"time": "d1", "close": 10.0}, {"time": "d2", "close": None}, {"time": "d3", "close": 99.0}]
        self.assertEqual(limit_violations(broken, "sh600519"), [])
        flagged = [{"time": "d1", "close": True}, {"time": "d2", "close": 99.0}]
        self.assertEqual(limit_violations(flagged, "sh600519"), [])

    def test_indices_bshares_and_non_cn_symbols_are_never_qc_ed(self):
        rows = [{"time": "d1", "close": 10.0}, {"time": "d2", "close": 99.0}]
        for symbol in ("sh000001", "sz399001", "sh900901", "0700.HK", "AAPL", "600519.T"):
            self.assertEqual(limit_violations(rows, symbol), [], symbol)


class ProviderRouteTests(unittest.TestCase):
    def test_providers_serializes_registry_with_sorted_markets(self):
        with TestClient(app, base_url="http://localhost") as client:
            response = client.get("/api/market/providers")
        self.assertEqual(response.status_code, 200, response.text)
        payload = response.json()
        self.assertIn("providers", payload)
        self.assertTrue(any(p["id"] == "tencent" for p in payload["providers"]))
        tencent = next(p for p in payload["providers"] if p["id"] == "tencent")
        self.assertEqual(tencent["name"], "腾讯财经")
        self.assertFalse(tencent["requires_key"])
        self.assertIn("capabilities", tencent)
        bars = next(c for c in tencent["capabilities"] if c["name"] == "bars")
        self.assertIn("CN", bars["markets"])
        self.assertEqual(sorted(bars["markets"]), bars["markets"])
