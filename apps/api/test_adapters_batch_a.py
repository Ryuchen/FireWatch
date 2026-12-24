"""Offline tests for the batch-A adapters: Tencent, Eastmoney and local catalog compute."""

import os

os.environ.setdefault("FIREWATCH_TRACKING_DB", ":memory:")

import unittest
from datetime import datetime, timezone
from unittest.mock import patch

import httpx

from firewatch_adapters.eastmoney import EastmoneyAdapter, classify_etf_category
from firewatch_adapters.local_compute import LocalComputeAdapter, limit_prices
from firewatch_adapters.ports import DatasetEnvelope, ProviderContext
from firewatch_adapters.runtime import ProviderRuntime
from firewatch_adapters.tencent import TencentAdapter
from firewatch_assets import parse_asset_ref
from firewatch_breaker import reset_breakers
from firewatch_catalog import CatalogStore
from firewatch_sqlite import SharedConnection


def tencent_stock_raw():
    fields = [""] * 60
    fields[1] = "沪深300ETF"
    fields[2] = "510300"
    fields[3] = "4.50"
    fields[4] = "4.45"
    fields[5] = "4.48"
    fields[6] = "10000"
    fields[30] = "20261224150000"
    fields[33] = "4.55"
    fields[34] = "4.40"
    fields[37] = "450000"
    fields[38] = "0.5"
    fields[39] = "15"
    fields[44] = "500"
    fields[45] = "600"
    fields[46] = "2"
    fields[47] = "4.95"
    fields[48] = "4.05"
    fields[49] = "1.2"
    return 'v_sh510300="' + "~".join(fields) + '";'


class TencentAdapterTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()
        self.runtime = ProviderRuntime()
        self.adapter = TencentAdapter()

    def ctx(self, handler):
        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        return ProviderContext(client=client, runtime=self.runtime)

    async def test_intl_futures_14_field_parse(self):
        raw = ('v_hf_GC="3667.95,1.36,3666.90,3667.20,3676.60,3621.40,16:20:05,3618.60,3641.60,0,1,1,'
               '2026-12-24,纽约黄金";')

        async def handler(request):
            return httpx.Response(200, text=raw)

        ref = parse_asset_ref("FUT:HF_GC")
        out = await self.adapter.fetch_quotes(self.ctx(handler), [ref])
        quote = out["FUT:HF_GC"]
        self.assertEqual(quote["price"], 3667.95)
        self.assertEqual(quote["prev_settle"], 3618.60)
        self.assertEqual(quote["previous_close"], 3618.60)
        self.assertEqual(quote["change_basis"], "prev_settle")
        self.assertEqual(quote["change_pct"], 1.36)
        self.assertEqual(quote["open"], 3641.60)
        self.assertEqual(quote["high"], 3676.60)
        self.assertEqual(quote["low"], 3621.40)
        self.assertEqual(quote["currency"], "USD")
        self.assertEqual(quote["source"], "tencent")
        self.assertEqual(quote["as_of"], "2026-12-24T08:20:05+00:00")

    async def test_stock_quote_parse_tencent_integration(self):
        async def handler(request):
            return httpx.Response(200, text=tencent_stock_raw())

        ref = parse_asset_ref("sh510300", "etf")
        out = await self.adapter.fetch_quotes(self.ctx(handler), [ref])
        quote = out["sh510300"]
        self.assertEqual(quote["price"], 4.50)
        self.assertEqual(quote["previous_close"], 4.45)
        self.assertEqual(quote["source"], "tencent")
        self.assertEqual(quote["asset_class"], "etf")
        self.assertEqual(quote["change_basis"], "prev_close")
        self.assertIsNotNone(quote["as_of"])

    async def test_board_rank_pt_getrank_units_and_lead(self):
        payload = {"code": 0, "data": {"rank_list": [
            {"code": "pt000001", "name": "半导体", "zxj": "3200.50", "zdf": "1.25", "zdf_d5": "3.10",
             "zdf_d20": "-2.20", "zgb": "389/543", "turnover": "123456.78", "zljlr": "5000.50", "hsl": "1.5",
             "lzg": {"code": "sh600519", "name": "贵州茅台", "zxj": "1800.00", "zdf": "2.0"}},
            {"code": "pt000002", "name": "白酒", "zxj": "1500.00", "zdf": "-0.85", "zdf_d5": None,
             "zdf_d20": None, "zgb": "10/30", "turnover": "20000", "zljlr": None, "hsl": "0.8", "lzg": None},
        ]}}

        async def handler(request):
            return httpx.Response(200, json=payload)

        rows = await self.adapter.fetch_board_rank(self.ctx(handler), kind="hy")
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0]["name"], "半导体")
        self.assertEqual(rows[0]["turnover_amount"], 1234567800.0)
        self.assertEqual(rows[0]["main_inflow"], 50005000.0)
        self.assertEqual(rows[0]["up_count"], 389.0)
        self.assertEqual(rows[0]["member_count"], 543.0)
        self.assertEqual(rows[0]["lead"]["symbol"], "sh600519")
        self.assertIsNone(rows[1]["main_inflow"])

    async def test_board_rank_bad_payload_raises(self):
        async def handler(request):
            return httpx.Response(200, json={"code": 1, "data": {"rank_list": []}})

        with self.assertRaises(ValueError):
            await self.adapter.fetch_board_rank(self.ctx(handler))

    async def test_board_rank_unknown_kind_raises(self):
        async def handler(request):
            return httpx.Response(200, json={})

        with self.assertRaises(ValueError):
            await self.adapter.fetch_board_rank(self.ctx(handler), kind="dy")


class EastmoneyAdapterTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()
        self.runtime = ProviderRuntime()
        self.adapter = EastmoneyAdapter()

    def ctx(self, handler):
        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        return ProviderContext(client=client, runtime=self.runtime)

    async def test_futures_quote_prev_settle_and_units(self):
        payload = {"data": {"total": 1, "diff": [{"f12": "IF0", "f14": "沪深300股指", "f2": 4000.0, "f3": -0.85,
                                                  "f4": -34.0, "f5": 12345, "f6": 987654321.0, "f15": 4050.0,
                                                  "f16": 3980.0, "f17": 4010.0, "f18": 3990.0, "f108": 250000,
                                                  "f124": 1766640000}]}}

        async def handler(request):
            return httpx.Response(200, json=payload)

        ref = parse_asset_ref("FUT:IF0")
        out = await self.adapter.fetch_quotes(self.ctx(handler), [ref])
        quote = out["FUT:IF0"]
        self.assertEqual(quote["previous_close"], 4034.0)
        self.assertEqual(quote["prev_settle"], 4034.0)
        self.assertEqual(quote["change_pct"], -0.85)
        self.assertEqual(quote["change_basis"], "prev_settle")
        self.assertEqual(quote["open_interest"], 250000)
        self.assertEqual(quote["turnover_amount"], 987654321.0)
        self.assertEqual(quote["as_of"], datetime.fromtimestamp(1766640000, timezone.utc).isoformat())

    async def test_board_rank_clist_units_and_lead_prefix(self):
        payload = {"data": {"total": 2, "diff": [
            {"f12": "BK0420", "f14": "半导体", "f3": -0.85, "f6": 500000000.0, "f62": "-", "f104": "-",
             "f140": "600519", "f128": "贵州茅台", "f136": "-"},
            {"f12": "0477", "f14": "光伏", "f3": 2.3, "f6": 300000000.0, "f62": 12345678.0, "f104": 120,
             "f140": "300750", "f128": "宁德时代", "f136": 5.6},
        ]}}

        async def handler(request):
            return httpx.Response(200, json=payload)

        rows = await self.adapter.fetch_board_rank(self.ctx(handler), kind="hy")
        self.assertEqual(rows[0]["name"], "光伏")
        self.assertEqual(rows[0]["change_pct"], 2.3)
        self.assertEqual(rows[0]["board_id"], "BK0477")
        self.assertEqual(rows[0]["lead"]["symbol"], "sz300750")
        self.assertEqual(rows[1]["board_id"], "BK0420")
        self.assertEqual(rows[1]["change_pct"], -0.85)
        self.assertIsNone(rows[1]["up_count"])
        self.assertIsNone(rows[1]["main_inflow"])

    async def test_etf_pagination_offset_across_pages_exact(self):
        items = [{"f12": f"510{i:03d}", "f13": 1, "f14": f"ETF{i}", "f2": 4.0 + i, "f3": 10.0 - i * 0.1,
                  "f6": 1000000.0 * (100 - i)} for i in range(10)]

        async def handler(request):
            pn = int(request.url.params.get("pn", 1))
            pz = int(request.url.params.get("pz", 200))
            page_items = items[(pn - 1) * pz: pn * pz]
            return httpx.Response(200, json={"data": {"total": len(items), "diff": page_items}})

        result = await self.adapter.fetch_asset_list(self.ctx(handler), "etf", category="all",
                                                    sort="-change_pct", offset=3, limit=4)
        self.assertEqual(result["total"], 10)
        self.assertEqual([r["symbol"] for r in result["rows"]], ["sh510003", "sh510004", "sh510005", "sh510006"])

    def test_etf_classification_rules(self):
        self.assertEqual(classify_etf_category("华夏现金添益")[0], "money")
        self.assertEqual(classify_etf_category("国泰上证5年期国债ETF")[0], "bond")
        self.assertEqual(classify_etf_category("华夏黄金ETF")[0], "commodity")
        self.assertEqual(classify_etf_category("易方达中证海外中国互联网50ETF")[0], "cross_border")
        self.assertEqual(classify_etf_category("华宝中证1000ETF")[0], "broad")
        self.assertEqual(classify_etf_category("南方中证全指证券公司ETF")[0], "industry")

    async def test_etf_asset_list_pagination_total(self):
        payload = {"data": {"total": 250, "diff": [{"f12": "510300", "f13": 1, "f14": "沪深300ETF", "f2": 4.5,
                                                    "f3": 1.2, "f4": 0.05, "f5": 1000000, "f6": 4500000000.0,
                                                    "f15": 4.6, "f16": 4.4, "f17": 4.45, "f18": 4.44,
                                                    "f62": 120000000.0, "f124": 1766640000}]}}

        async def handler(request):
            return httpx.Response(200, json=payload)

        result = await self.adapter.fetch_asset_list(self.ctx(handler), "etf", category="all", limit=20)
        self.assertEqual(result["total"], 250)
        self.assertEqual(len(result["rows"]), 1)
        row = result["rows"][0]
        self.assertEqual(row["symbol"], "sh510300")
        self.assertEqual(row["category"], "broad")
        self.assertEqual(row["currency"], "CNY")
        self.assertEqual(row["source"], "eastmoney")

    async def test_limit_pool_parse_wrapper(self):
        payload = {"data": {"qdate": "20261224", "tc": 1, "pool": [
            {"code": "600519", "market": 0, "name": "贵州茅台", "p": 20.0, "zdp": 10.0, "fund": 1200000000.0,
             "lbc": 3, "t1": "09:30", "t2": "14:55", "hyr": "白酒"}]}}

        async def handler(request):
            return httpx.Response(200, json=payload)

        result = await self.adapter.fetch_limit_pool(self.ctx(handler), "zt")
        self.assertEqual(result["kind"], "zt")
        self.assertEqual(result["basis"], "provider_pool")
        self.assertEqual(result["date"], "2026-12-24")
        self.assertEqual(result["rows"][0]["symbol"], "sh600519")
        self.assertEqual(result["rows"][0]["streak"], 3)
        self.assertEqual(result["rows"][0]["turnover_amount"], 1200000000.0)

    async def test_limit_pool_upstream_error_propagates(self):
        async def handler(request):
            return httpx.Response(500, json={"error": "boom"})

        with patch("firewatch_adapters.runtime.GATES", {}):
            with self.assertRaises(httpx.HTTPStatusError):
                await self.adapter.fetch_limit_pool(self.ctx(handler), "zt")


class LocalComputeAdapterTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()
        self.db = SharedConnection(":memory:")
        self.store = CatalogStore(self.db)
        with self.db:
            self.db.execute("INSERT INTO catalog_boards VALUES ('hy1','电子','CN','hy',1,NULL,'2026-12-24',NULL)")
            self.db.execute("INSERT INTO catalog_boards VALUES ('hy2','医药','CN','hy',1,NULL,'2026-12-24',NULL)")
            self.db.execute("INSERT INTO catalog_securities VALUES ('sh600001','A公司','CN','CNY','sh','sh600001',"
                            "'sh600001','2026-12-24')")
            self.db.execute("INSERT INTO catalog_securities VALUES ('sh600002','B公司','CN','CNY','sh','sh600002',"
                            "'sh600002','2026-12-24')")
            self.db.execute("INSERT INTO catalog_securities VALUES ('sh510300','沪深300ETF','CN','CNY','sh','sh510300',"
                            "'sh510300','2026-12-24')")
            self.db.execute("INSERT INTO catalog_members VALUES ('hy1','sh600001')")
            self.db.execute("INSERT INTO catalog_members VALUES ('hy1','sh600002')")
            self.db.execute("INSERT INTO catalog_members VALUES ('hy2','sh600001')")
            for index in range(80):
                symbol = f"sh6001{index:02d}"
                self.db.execute("INSERT INTO catalog_securities VALUES (?,?,'CN','CNY','sh',?,?,'2026-12-24')",
                                (symbol, f"样本股{index}", symbol, symbol))
                self.db.execute("INSERT INTO catalog_members VALUES ('hy1',?)", (symbol,))

    def ctx(self, facade):
        return ProviderContext(client=object(), runtime=ProviderRuntime(), catalog_store=self.store,
                                extra={"facade": facade})

    async def test_local_board_rank_equal_weight_and_order(self):
        quotes = {"sh600001": {"symbol": "sh600001", "name": "A公司", "price": 10.0, "change_pct": 2.0,
                               "turnover_amount": 100000000.0},
                  "sh600002": {"symbol": "sh600002", "name": "B公司", "price": 8.0, "change_pct": -1.0,
                               "turnover_amount": 50000000.0}}

        class FakeFacade:
            async def quote_dataset(self, client, symbols, **kwargs):
                return DatasetEnvelope(data={s: quotes[s] for s in symbols if s in quotes})

        rows = await LocalComputeAdapter().fetch_board_rank(self.ctx(FakeFacade()), kind="hy")
        self.assertEqual(len(rows), 2)
        hy1 = next(r for r in rows if r["board_id"] == "hy1")
        self.assertEqual(hy1["change_pct"], 0.5)
        self.assertEqual(hy1["up_count"], 1)
        self.assertEqual(hy1["basis"], "sampled_equal_weight")
        self.assertEqual(hy1["lead"]["symbol"], "sh600001")
        self.assertEqual(hy1["turnover_amount"], 150000000.0)
        self.assertIsNone(hy1["main_inflow"])
        hy2 = next(r for r in rows if r["board_id"] == "hy2")
        self.assertEqual(hy2["change_pct"], 2.0)
        self.assertEqual(hy2["basis"], "equal_weight")

    async def test_local_board_rank_no_quotes_raises(self):
        class EmptyFacade:
            async def quote_dataset(self, client, symbols, **kwargs):
                return DatasetEnvelope(data={})

        with self.assertRaises(ValueError):
            await LocalComputeAdapter().fetch_board_rank(self.ctx(EmptyFacade()), kind="hy")

    async def test_local_limit_pool_price_match(self):
        with self.db:
            self.db.execute("INSERT INTO catalog_securities VALUES ('sh600000','浦发银行','CN','CNY','sh','sh600000',"
                            "'sh600000','2026-12-24')")
            self.db.execute("INSERT INTO catalog_securities VALUES ('sz300750','宁德时代','CN','CNY','sz','sz300750',"
                            "'sz300750','2026-12-24')")
            self.db.execute("INSERT INTO catalog_securities VALUES ('sh600003','ST某某','CN','CNY','sh','sh600003',"
                            "'sh600003','2026-12-24')")
        quotes = {"sh600000": {"symbol": "sh600000", "name": "浦发银行", "price": 11.0, "change_pct": 10.0,
                               "previous_close": 10.0, "turnover_amount": 1e9, "source": "tencent"},
                  "sz300750": {"symbol": "sz300750", "name": "宁德时代", "price": 60.0, "change_pct": 20.0,
                               "previous_close": 50.0, "turnover_amount": 2e9, "source": "eastmoney"},
                  "sh600003": {"symbol": "sh600003", "name": "ST某某", "price": 8.40, "change_pct": 5.0,
                               "previous_close": 8.0, "turnover_amount": 5e8, "source": "tencent"}}

        class FakeFacade:
            async def quotes(self, client, symbols):
                return {s: quotes[s] for s in symbols if s in quotes}

        result = await LocalComputeAdapter().fetch_limit_pool(self.ctx(FakeFacade()), "zt")
        self.assertEqual(result["kind"], "zt")
        self.assertEqual(result["basis"], "price-limit-derived")
        self.assertEqual(result["count"], 3)
        self.assertEqual(result["rows"][0]["symbol"], "sz300750")
        self.assertIsNone(result["rows"][0]["streak"])
        self.assertEqual(result["rows"][0]["provider"], "eastmoney")

    def test_limit_prices_pure_function(self):
        self.assertEqual(limit_prices("bj430047", "某股", 10.0), (13.0, 7.0))
        self.assertEqual(limit_prices("sh688001", "某股", 10.0), (12.0, 8.0))
        self.assertEqual(limit_prices("sz300750", "宁德时代", 50.0), (60.0, 40.0))
        self.assertEqual(limit_prices("sh600001", "ST某某", 8.0), (8.4, 7.6))
        self.assertEqual(limit_prices("sh600000", "浦发银行", 10.0), (11.0, 9.0))

    async def test_local_etf_list_with_classification(self):
        quotes = {"sh510300": {"symbol": "sh510300", "name": "沪深300ETF", "price": 4.5, "change_pct": 1.2,
                               "turnover_amount": 4.5e9, "currency": "CNY", "source": "tencent",
                               "as_of": "2026-12-24T07:00:00+00:00"}}

        class FakeFacade:
            async def quote_dataset(self, client, symbols, **kwargs):
                return DatasetEnvelope(data={s: quotes[s] for s in symbols if s in quotes})

        result = await LocalComputeAdapter().fetch_asset_list(self.ctx(FakeFacade()), "etf", category="all")
        self.assertEqual(result["total"], 1)
        row = result["rows"][0]
        self.assertEqual(row["symbol"], "sh510300")
        self.assertEqual(row["category"], "broad")
        self.assertEqual(row["source"], "tencent")


if __name__ == "__main__":
    unittest.main()
