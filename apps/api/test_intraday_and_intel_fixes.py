"""Tests for cninfo non-digit orgId fix, intraday avg_price and 5-day line parsing, multi-asset normalize."""

import asyncio
from datetime import datetime
import os

os.environ.setdefault("FIREWATCH_TRACKING_DB", ":memory:")

import unittest

import httpx

from firewatch_market import MarketResearch, intraday_values, parse_five_day_line
from firewatch_sources import CN, normalize


class IntradayEnhancementTests(unittest.TestCase):
    def test_intraday_avg_price_from_cumulative_amount(self):
        node = {
            "data": {"date": "20261224", "data": [
                "0930 100.0 10 1000000", "0931 110.0 30 3200000",
            ]},
            "qt": {"sh600519": ["", "", "", "", "99.0"]},
        }
        rows, prev = intraday_values(node, "sh600519", "sh600519", datetime(2026, 12, 24, 15, tzinfo=CN))
        self.assertEqual(prev, 99.0)
        self.assertEqual(len(rows), 2)
        # 1000000 / (10 hands * 100 shares) = 1000 avg price
        self.assertAlmostEqual(rows[0]["avg_price"], 1000.0)
        self.assertAlmostEqual(rows[1]["avg_price"], 3200000 / 3000)
        self.assertEqual(rows[1]["volume"], 2000)

    def test_parse_five_day_line_flattens_days_and_resets_daily_volume(self):
        data_map = {
            "sh600519": {
                "qt": {"sh600519": ["", "", "", "", "1500.0"]},
                "data": [
                    {"date": "20261223", "data": ["0930 1510.0 10 1510000", "0931 1520.0 25 3780000"]},
                    {"date": "20261224", "data": ["0930 1529.57 5 764785"]},
                ],
            }
        }
        rows, prev = parse_five_day_line(data_map, "sh600519", "sh600519",
                                         datetime(2026, 12, 24, 16, tzinfo=CN))
        self.assertEqual(prev, 1500.0)
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows[0]["volume"], 1000)
        self.assertEqual(rows[2]["volume"], 500)  # daily cumulative volume resets on new day
        self.assertTrue(rows[0]["time"].startswith("2026-12-23T09:30"))
        self.assertTrue(rows[2]["time"].startswith("2026-12-24T09:30"))

    def test_line5_series_endpoint_integration_mock(self):
        def handler(request):
            payload = {"code": 0, "data": {"sh600519": {
                "qt": {"sh600519": ["", "", "", "", "1500.0"]},
                "data": [{"date": "20261224", "data": ["0930 1529.57 91 13919087.00"]}],
            }}}
            return httpx.Response(200, json=payload)

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
                research = MarketResearch(client)
                return await research.series("sh600519", "line5", "raw", datetime(2026, 12, 24, 16, tzinfo=CN))

        rows, basis, source, previous = asyncio.run(run())
        self.assertEqual(len(rows), 1)
        self.assertEqual(basis, "raw")
        self.assertAlmostEqual(previous, 1500.0)
        self.assertIsNotNone(rows[0]["avg_price"])


class MultiAssetNormalizeAndOrgIdTests(unittest.TestCase):
    def test_normalize_accepts_explicit_multi_asset_namespaces(self):
        self.assertEqual(normalize("fut:au0"), "FUT:AU0")
        self.assertEqual(normalize("fut:if2701"), "FUT:IF2701")
        self.assertEqual(normalize("fut:hf_gc"), "FUT:HF_GC")
        self.assertEqual(normalize("crypto:btc"), "CRYPTO:BTC")
        self.assertEqual(normalize("cmdty:gold"), "CMDTY:GOLD")
        self.assertEqual(normalize("600519"), "sh600519")
        self.assertEqual(normalize("sh510300"), "sh510300")

    def test_cninfo_alphanumeric_org_id_returns_announcements(self):
        def handler(request):
            url = str(request.url)
            if "topSearch/query" in url:
                return httpx.Response(200, json=[{"code": "600519", "orgId": "gssh0600519", "zwjc": "贵州茅台"}])
            if "hisAnnouncement/query" in url:
                if request.headers.get("content-type", "").startswith("application/x-www-form-urlencoded"):
                    return httpx.Response(200, json={"announcements": [
                        {"announcementTitle": "贵州茅台2026年半年度报告", "adjunctUrl": "finalpage/2026-08-01/1234567890.PDF",
                         "announcementTime": 1785513600000, "secCode": "600519", "orgId": "gssh0600519"},
                    ]})
                return httpx.Response(200, json={"announcements": []})
            return httpx.Response(404)

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
                research = MarketResearch(client)
                return await research.announcements("sh600519")

        result = asyncio.run(run())
        self.assertEqual(len(result["items"]), 1)
        self.assertIn("2026-08-01", result["items"][0]["date"])
