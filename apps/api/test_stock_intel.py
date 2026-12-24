"""Offline MockTransport tests for per-stock extension intel routes and independent block errors."""

import os
from datetime import date
from types import SimpleNamespace

os.environ.setdefault("FIREWATCH_TRACKING_DB", ":memory:")

import unittest

import httpx
from fastapi import FastAPI
from fastapi.testclient import TestClient

from firewatch_adapters.facade import MarketDataFacade
from firewatch_stock_intel import router, parse_business, parse_dividends, parse_reports

CUTOFF = date(2026, 12, 24)


class StockIntelParserTests(unittest.TestCase):
    def test_reports_real_fields_and_safe_url(self):
        payload = {"hits": 1, "data": [{
            "title": "利润略超预期，盈利筑底企稳", "orgSName": "中邮证券",
            "publishDate": "2026-11-19 00:00:00.000", "emRatingName": "买入",
            "predictThisYearEps": "66.8700000000", "predictNextYearEps": "70.6600000000",
            "indvAimPriceT": "", "indvAimPriceL": "", "encodeUrl": "wEsqWOL04ay2K6=",
            "researcher": "蔡雪昱,张子健",
        }]}
        items = parse_reports(payload, CUTOFF)
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0]["rating"], "买入")
        self.assertAlmostEqual(items[0]["eps_this_year"], 66.87)
        self.assertIsNone(items[0]["target_price_high"])
        self.assertTrue(items[0]["url"].startswith("https://data.eastmoney.com/report/zw_stock.jshtml?encodeUrl="))

    def test_dividends_real_fields(self):
        payload = {"result": {"count": 1, "data": [{
            "REPORT_DATE": "2026-09-30 00:00:00", "EX_DIVIDEND_DATE": "2026-12-18 00:00:00",
            "EQUITY_RECORD_DATE": "2026-12-17 00:00:00", "PRETAX_BONUS_RMB": 256,
            "IMPL_PLAN_PROFILE": "10派256.00元(含税,扣税后230.40元)", "ASSIGN_PROGRESS": "实施分配",
        }]}}
        items = parse_dividends(payload)
        self.assertEqual(items[0]["ex_date"], "2026-12-18")
        self.assertEqual(items[0]["cash_per_10"], 256.0)
        self.assertEqual(items[0]["progress"], "实施分配")

    def test_business_latest_period_and_total_row_removed(self):
        payload = {"zygcfx": [
            {"REPORT_DATE": "2026-09-30 00:00:00", "MAINOP_TYPE": "2", "ITEM_NAME": "茅台酒",
             "MAIN_BUSINESS_INCOME": 112925452300, "MBI_RATIO": 0.862219, "GROSS_RPOFIT_RATIO": 0.91},
            {"REPORT_DATE": "2026-09-30 00:00:00", "MAINOP_TYPE": "2", "ITEM_NAME": "合计",
             "MAIN_BUSINESS_INCOME": 130000000000, "MBI_RATIO": 1.0},
            {"REPORT_DATE": "2026-06-30 00:00:00", "MAINOP_TYPE": "2", "ITEM_NAME": "茅台酒",
             "MAIN_BUSINESS_INCOME": 60000000000, "MBI_RATIO": 0.85},
        ]}
        out = parse_business(payload, CUTOFF)
        self.assertEqual(out["selected_date"], "2026-09-30")
        self.assertEqual(len(out["items"]), 1)
        self.assertAlmostEqual(out["items"][0]["income_ratio_pct"], 86.2219)
        self.assertAlmostEqual(out["items"][0]["gross_margin_pct"], 91.0)
        self.assertEqual(out["report_dates"], ["2026-09-30", "2026-06-30"])


class StockIntelEndpointTests(unittest.TestCase):
    def _app(self, handler):
        app = FastAPI()
        app.include_router(router)
        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        app.state.market_facade = MarketDataFacade()
        app.state.market_research = SimpleNamespace(client=client)
        return app

    def test_blocks_independent_failure_and_422_validation(self):
        def handler(request):
            if request.url.params.get("reportName") == "RPT_SHAREBONUS_DET":
                return httpx.Response(200, json={"result": {"count": 1, "data": [{
                    "REPORT_DATE": "2026-09-30", "IMPL_PLAN_PROFILE": "10派10元", "ASSIGN_PROGRESS": "实施分配",
                    "EX_DIVIDEND_DATE": "2026-12-01", "PRETAX_BONUS_RMB": 10,
                }]}})
            if "report/list" in str(request.url):
                return httpx.Response(502, json={})
            return httpx.Response(404)

        with TestClient(self._app(handler)) as client:
            rep = client.get("/api/market/company-intel/reports", params={"symbol": "600519"})
            self.assertEqual(rep.status_code, 502)
            div = client.get("/api/market/company-intel/dividends", params={"symbol": "sh600519"})
            self.assertEqual(div.status_code, 200, div.text)
            self.assertEqual(len(div.json()["items"]), 1)
            self.assertEqual(client.get("/api/market/company-intel/bad", params={"symbol": "600519"}).status_code, 422)
            self.assertEqual(client.get("/api/market/company-intel/dividends", params={"symbol": "00700.HK"}).status_code, 422)

    def test_reports_success_offline_mock(self):
        def handler(request):
            return httpx.Response(200, json={"data": [{
                "title": "研报标题", "orgSName": "某券商", "publishDate": "2026-12-01 00:00:00.000",
                "emRatingName": "增持", "encodeUrl": "abc==",
            }]})

        with TestClient(self._app(handler)) as client:
            r = client.get("/api/market/company-intel/reports", params={"symbol": "sh600519"})
            self.assertEqual(r.status_code, 200)
            self.assertEqual(r.json()["items"][0]["org"], "某券商")


if __name__ == "__main__":
    unittest.main()
