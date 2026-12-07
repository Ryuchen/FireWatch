"""HKEXnews disclosures and index constituent lists."""
import asyncio
import json
from datetime import datetime
from types import SimpleNamespace
from unittest import TestCase
from zoneinfo import ZoneInfo

from fastapi import HTTPException
import httpx

from firewatch_hkex import _map_cache, hkex_announcements, hkex_ticker, parse_announcements, stock_ids
from firewatch_indices import constituents, constituent_source, parse_csindex_top10, parse_hkex_csv, parse_nasdaq, parse_sina_constituents
from firewatch_market import MarketResearch, constituents_route, disclosures
from firewatch_warehouse import WarehouseStore

CN = ZoneInfo("Asia/Shanghai")
CUTOFF = datetime(2026, 12, 2, 20, 0, tzinfo=CN)


def client_for(handler):
    return httpx.AsyncClient(transport=httpx.MockTransport(handler), timeout=httpx.Timeout(5),
                             headers={"User-Agent": "Mozilla/5.0 FireWatch/1.0"})


def state(client, warehouse=None):
    return SimpleNamespace(app=SimpleNamespace(state=SimpleNamespace(
        market_research=SimpleNamespace(client=client), warehouse=warehouse)))


def hkex_map():
    # The table carries two ids per company; the title search takes `i`, and `s` answers zero rows.
    return [{"i": 5, "c": "00005", "n": "HSBC HOLDINGS", "s": 6994},
            {"i": 7609, "c": "00700", "n": "TENCENT HOLDINGS LTD", "s": 14772}]


def hkex_page(rows):
    cells = []
    for stamp, code, name, headline, title, path in rows:
        cells.append('<tr><td class="text-right text-end release-time"> <span class="mobile-list-heading">Release Time: </span>'
                     + stamp + '</td><td class="text-right text-end stock-short-code"><span class="mobile-list-heading">Stock Code: </span>'
                     + code + '</td><td class="stock-short-name"><span class="mobile-list-heading">Stock Short Name: </span>'
                     + name + '</td><td><div class="headline">' + headline + '</div>'
                     + '<div class="doc-link"><a href="' + path + '" rel="noopener noreferrer" target="_blank"><u> '
                     + title + ' </u></a>'
                     + '(<span class="attachment_filesize">64KB</span>)<span class="pdf"></span></div></td></tr>')
    return "<table>" + "".join(cells) + "</table>"


class HkexTests(TestCase):
    def setUp(self):
        self.saved = dict(_map_cache)
        _map_cache.update(at=0.0, ids={})

    def tearDown(self):
        _map_cache.update(**self.saved)

    def test_only_listed_hk_codes_get_a_ticker(self):
        self.assertEqual(hkex_ticker("0700.HK"), "00700")
        self.assertEqual(hkex_ticker("700.HK"), "00700")
        self.assertEqual(hkex_ticker("HSI.HK"), None)
        self.assertEqual(hkex_ticker("sh600519"), None)

    def test_the_stock_table_maps_codes_to_search_ids(self):
        self.assertEqual(stock_ids(hkex_map()), {"00005": 5, "00700": 7609})
        self.assertEqual(stock_ids(None), {})

    def test_rows_read_the_release_time_code_and_pdf_link(self):
        rows = parse_announcements(hkex_page([
            ("02/12/2026 14:53", "00700", "TENCENT", "公告及通告 - [季度业绩]", "二零二六年第三季度业绩",
             "/listedco/listconews/sehk/2026/1202/2026120200446_c.pdf"),
            ("01/12/2026 19:35", "00700", "TENCENT", "公告及通告 - [内幕消息]", "内幕消息",
             "/listedco/listconews/sehk/2026/1201/2026120100031.pdf"),
        ]), CUTOFF)
        self.assertEqual([row["date"] for row in rows], ["2026-12-02T14:53:00+08:00", "2026-12-01T19:35:00+08:00"])
        self.assertEqual(rows[0]["symbol"], "00700.HK")
        self.assertEqual(rows[0]["title"], "二零二六年第三季度业绩")
        self.assertEqual(rows[0]["category"], "公告及通告 - [季度业绩]")
        self.assertEqual(rows[0]["url"],
                         "https://www1.hkexnews.hk/listedco/listconews/sehk/2026/1202/2026120200446_c.pdf")

    def test_a_release_after_the_cutoff_is_not_presented(self):
        rows = parse_announcements(hkex_page([("05/12/2026 09:00", "00700", "TENCENT", "公告", "未来", "/x/y.pdf")]), CUTOFF)
        self.assertEqual(rows, [])

    def test_a_duplicate_pdf_is_presented_once(self):
        path = "/listedco/listconews/sehk/2026/1202/2026120200446_c.pdf"
        page = hkex_page([("02/12/2026 14:53", "00700", "TENCENT", "公告", "同一文件", path),
                          ("02/12/2026 14:53", "00700", "TENCENT", "公告", "同一文件", path)])
        self.assertEqual(len(parse_announcements(page, CUTOFF)), 1)

    def test_a_row_without_a_pdf_link_is_not_presented(self):
        self.assertEqual(parse_announcements('<tr><td class="release-time">02/12/2026 14:53</td>'
                                             '<td class="stock-short-code">00700</td></tr>', CUTOFF), [])

    def test_the_single_company_form_is_a_get_with_the_search_id(self):
        seen = []

        def handler(request):
            seen.append(request)
            if request.url.path.endswith("activestock_sehk_e.json"):
                return httpx.Response(200, json=hkex_map())
            return httpx.Response(200, text=hkex_page(
                [("02/12/2026 14:53", "00700", "TENCENT", "公告及通告", "业绩",
                  "/listedco/listconews/sehk/2026/1202/2026120200446_c.pdf")]))

        async def run():
            async with client_for(handler) as client:
                return await hkex_announcements(client, "0700.HK", CUTOFF)

        rows = asyncio.run(run())
        self.assertEqual(len(rows), 1)
        search = [request for request in seen if request.url.path.endswith("titlesearch.xhtml")]
        self.assertEqual(search[0].method, "GET")
        self.assertEqual(search[0].url.params["stockId"], "7609")
        self.assertEqual(search[0].url.params["market"], "SEHK")
        self.assertEqual(search[0].headers["referer"], "https://www1.hkexnews.hk/search/titlesearch.xhtml?lang=zh")

    def test_a_code_missing_from_the_table_answers_empty(self):
        def handler(request):
            if request.url.path.endswith("activestock_sehk_e.json"):
                return httpx.Response(200, json=hkex_map())
            return httpx.Response(200, text=hkex_page([]))

        async def run():
            async with client_for(handler) as client:
                return await hkex_announcements(client, "99999.HK", CUTOFF)

        self.assertEqual(asyncio.run(run()), [])


class ConstituentsTests(TestCase):
    def test_only_supported_indices_have_a_source(self):
        self.assertEqual(constituent_source("sh000300"), ("sina", "hs300", "full"))
        self.assertEqual(constituent_source("sh000905"), ("csindex", "000905", "top10"))
        self.assertEqual(constituent_source("NASDAQ100"), ("nasdaq", None, "full"))
        self.assertEqual(constituent_source("HKEXT100"), ("hkex", "HKEXT100", "full"))
        for index in ("HSI.HK", "HSCEI.HK", "HSTECH.HK", "IXIC", "sz399006"):
            self.assertEqual(constituent_source(index), (None, None, None))

    async def run_constituents(self, handler, index):
        async with client_for(handler) as client:
            return await constituents(client, index, CUTOFF)

    def test_an_index_the_official_page_has_no_list_for_is_not_invented(self):
        def handler(request):
            return httpx.Response(200, json={"code": "200", "data": {"weightList": None}})
        self.assertEqual(asyncio.run(self.run_constituents(handler, "sh000001")), None)

    def test_sina_board_rows_are_normalised_without_weights(self):
        payload = [{"symbol": "sh600000", "name": "浦发银行", "trade": "10.26"},
                   {"symbol": "sz300604", "name": "长川科技", "trade": "60.1"}]
        self.assertEqual(parse_sina_constituents(payload, CUTOFF),
                         [{"symbol": "sh600000", "name": "浦发银行", "weight": None},
                          {"symbol": "sz300604", "name": "长川科技", "weight": None}])

    def test_csindex_answers_top_ten_with_weights(self):
        payload = {"code": "200", "data": {"updateDate": "2026-12-01", "weightList":
                   [{"securityCode": "600519", "securityName": "贵州茅台", "weight": 3.98},
                    {"securityCode": "000001", "securityName": "平安银行", "weight": 2.1}]}}
        self.assertEqual(parse_csindex_top10(payload, CUTOFF),
                         [{"symbol": "sh600519", "name": "贵州茅台", "weight": 3.98},
                          {"symbol": "sz000001", "name": "平安银行", "weight": 2.1}])

    def test_csindex_without_data_is_not_reported_as_a_list(self):
        self.assertEqual(parse_csindex_top10({"code": "200", "data": {"weightList": None}}, CUTOFF), [])

    def test_nasdaq_list_keeps_market_cap_without_the_currency_signs(self):
        payload = {"data": {"date": "Dec 1, 2026", "data": {"rows":
                   [{"symbol": "AAPL", "companyName": "Apple Inc. Common Stock", "marketCap": "5,103,556,996,580"}]}}}
        self.assertEqual(parse_nasdaq(payload, CUTOFF),
                         [{"symbol": "AAPL", "name": "Apple Inc. Common Stock", "weight": None,
                           "market_cap": 5103556996580.0}])

    def test_hkex_csv_names_the_index_and_its_date(self):
        text = ("HKEX Tech 100 Index,,\nData as of 01 Dec 2026,,\n,,\n"
                "Security RIC,Security Name,Index Weighting\n"
                "1810.HK,XIAOMI CORP,8.93%\n0700.HK,TENCENT HOLDINGS LTD,7.64%\n")
        rows, as_of = parse_hkex_csv(text, CUTOFF)
        self.assertEqual(as_of, "2026-12-01")
        self.assertEqual(rows, [{"symbol": "1810.HK", "name": "XIAOMI CORP", "weight": 8.93},
                                {"symbol": "0700.HK", "name": "TENCENT HOLDINGS LTD", "weight": 7.64}])

    def test_sina_pages_are_walked_until_the_declared_count(self):
        seen = []

        def handler(request):
            seen.append(request.url.params.get("node"))
            if "getHQNodeStockCount" in request.url.path:
                return httpx.Response(200, content=b"300")
            page = int(request.url.params["page"])
            rows = [{"symbol": "sh60%04d" % (page * 10 + index), "name": "股票"} for index in range(80 if page < 4 else 60)]
            return httpx.Response(200, content=json.dumps(rows, ensure_ascii=False).encode("gbk"),
                                  headers={"content-type": "application/json; charset=gbk"})

        async def run():
            async with client_for(handler) as client:
                return await constituents(client, "sh000300", CUTOFF)

        result = asyncio.run(run())
        self.assertEqual(result["source"], "sina")
        self.assertEqual(result["declared_count"], 300)
        self.assertEqual(len(result["rows"]), 300)
        self.assertEqual(seen, ["hs300"] * 5)  # 一次计数请求 + 四页榜单

    def test_hkex_walks_back_to_the_last_published_csv(self):
        seen = []

        def handler(request):
            seen.append(request.url.path)
            if request.url.path.endswith("HKEXT100-cons_20261202.csv"):
                return httpx.Response(404, text="not found")
            return httpx.Response(200, text="HKEX Tech 100 Index,,\nData as of 01 Dec 2026,,\n"
                                             "Security RIC,Security Name,Index Weighting\n0700.HK,TENCENT,7.64%\n")

        async def run():
            async with client_for(handler) as client:
                return await constituents(client, "HKEXT100", CUTOFF)

        result = asyncio.run(run())
        self.assertEqual(result["as_of"], "2026-12-01")
        self.assertEqual(len(result["rows"]), 1)
        self.assertTrue(seen[0].endswith("HKEXT100-cons_20261202.csv"))
        self.assertTrue(seen[1].endswith("HKEXT100-cons_20261201.csv"))


class RouteTests(TestCase):
    def test_route_returns_the_provider_list(self):
        def handler(request):
            return httpx.Response(200, json={"code": "200", "data": {"updateDate": "2026-12-01",
                                     "weightList": [{"securityCode": "600519", "securityName": "贵州茅台",
                                                     "weight": 3.98}]}})

        async def run():
            async with client_for(handler) as client:
                return await constituents_route(state(client), "sh000905")

        result = asyncio.run(run())
        self.assertEqual(result["index"], "sh000905")
        self.assertEqual(result["source"], "csindex")
        self.assertEqual(result["coverage"], "top10")
        self.assertEqual(result["rows"], [{"symbol": "sh600519", "name": "贵州茅台", "weight": 3.98}])

    def test_route_says_so_for_an_unsupported_index(self):
        def handler(request):
            return httpx.Response(200, json={})

        async def run(index):
            async with client_for(handler) as client:
                try:
                    await constituents_route(state(client), index)
                except HTTPException as exc:
                    return (exc.status_code, exc.detail)
            return None

        self.assertEqual(asyncio.run(run("IXIC"))[0], 422)
        self.assertEqual(asyncio.run(run("sh000001"))[0], 422)
        status, detail = asyncio.run(run("HSTECH.HK"))
        self.assertEqual(status, 422)
        self.assertIn("恒生系列", detail)

    def test_a_read_that_answers_marks_the_channel_healthy(self):
        store = WarehouseStore(":memory:")

        def handler(request):
            return httpx.Response(200, json={"code": "200", "data": {"updateDate": "2026-12-01",
                                     "weightList": [{"securityCode": "600519", "securityName": "贵州茅台",
                                                     "weight": 3.98}]}})

        async def run():
            async with client_for(handler) as client:
                return await constituents_route(state(client, store), "sh000905")

        asyncio.run(run())
        health = {row["provider"]: row for row in store.summary()["health"]}
        self.assertEqual(health["csindex"]["ok"], 1)
        store.close()

    def test_a_channel_that_hangs_is_recorded_as_failing_not_as_an_empty_list(self):
        store = WarehouseStore(":memory:")

        def handler(request):
            raise httpx.ReadTimeout("Akamai never answered")

        async def run():
            async with client_for(handler) as client:
                try:
                    await constituents_route(state(client, store), "NASDAQ100")
                except HTTPException as exc:
                    return (exc.status_code, exc.detail)
                return None

        status, detail = asyncio.run(run())
        self.assertEqual(status, 502)
        self.assertEqual(detail, "成分数据源暂未返回可用数据")
        health = {row["provider"]: row for row in store.summary()["health"]}
        self.assertEqual(health["nasdaq"]["ok"], 0)
        self.assertEqual(health["nasdaq"]["last_error"], "ReadTimeout")
        store.close()

    def test_hk_disclosures_record_hkex_health(self):
        store = WarehouseStore(":memory:")

        def handler(request):
            if request.url.path.endswith("activestock_sehk_e.json"):
                return httpx.Response(200, json=hkex_map())
            return httpx.Response(200, text=hkex_page(
                [("02/12/2026 14:53", "00700", "TENCENT", "公告及通告 - [季度业绩]", "业绩",
                  "/listedco/listconews/sehk/2026/1202/2026120200446_c.pdf")]))

        async def run():
            async with client_for(handler) as client:
                research = MarketResearch(client)
                return await disclosures(SimpleNamespace(app=SimpleNamespace(state=SimpleNamespace(
                    market_research=research, warehouse=store))), "0700.HK")

        result = asyncio.run(run())
        self.assertEqual(len(result["items"]), 1)
        self.assertEqual(result["financials"][0]["title"], "业绩")
        health = {row["provider"]: row for row in store.summary()["health"]}
        self.assertEqual(health["hkex"]["ok"], 1)
        store.close()
