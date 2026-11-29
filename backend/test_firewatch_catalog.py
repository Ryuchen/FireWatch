import unittest

import httpx

from firewatch_catalog import CatalogStore, hk_ranked, ranked, security
from firewatch_regional import record
from firewatch_tracking import TrackingStore


class CatalogStorageTests(unittest.TestCase):
    def setUp(self):
        state = TrackingStore(":memory:")
        self.addCleanup(state.close)
        self.store = CatalogStore(state.db)

    def test_memberships_and_polymarket_tags_share_canonical_securities(self):
        stock = {"code": "sh688371", "name": "菲沃泰", "stock_type": "GP"}
        for kind, code, title in [("hy", "pt01801080", "电子"), ("hy2", "pt01801081", "电子材料"),
                                  ("dy", "pt01801082", "江苏"), ("gn", "pt02GN2091", "先进封装")]:
            self.store.replace_directory(kind, [{"code": code, "name": title, "zgb": "1/1"}])
            self.store.replace_members(code, [stock], "CN")
        self.store.replace_members("hk-main", [{"code": "hk00700", "name": "腾讯控股"}], "HK", "港股主板")
        self.store.replace_members("us-tech", [{"code": "usAAPL.OQ", "name": "苹果"}], "US", "美股科技股")
        self.assertEqual(self.store.status()["markets"], {"CN": 1, "HK": 1, "US": 1, "JP": 0, "KR": 0, "SG": 0})
        cn = self.store.securities("CN", "pt02GN2091", "688371.SH", 0, 30, "GP-A-KCB")["rows"][0]
        self.assertEqual(self.store.securities("CN", "", "688371.SH", 0, 30, concept="封装")["total"], 1)
        self.assertEqual(self.store.securities("CN", "", "", 0, 30, concept="江苏")["total"], 0)
        self.assertEqual(self.store.securities("HK", "", "", 0, 30, concept="封装")["total"], 0)
        self.assertEqual(cn["boards"][0]["name"], "先进封装")
        self.assertEqual(cn["profile"], {"market": [], "hy": ["电子"], "hy2": ["电子材料"], "dy": ["江苏"]})
        self.assertEqual(self.store.boards("", "", "", 0, 30)["total"], 1)
        self.assertEqual(self.store.securities("CN", "pt01801080", "", 0, 30)["total"], 0)
        self.assertIn("科创板", cn["tags"])
        self.assertEqual(self.store.get_security("0700.HK")["currency"], "HKD")
        self.assertIn("纳斯达克", self.store.get_security("AAPL")["tags"])
        self.assertIn("美股科技股", self.store.get_security("AAPL")["profile"]["market"])

    def test_regional_directory_replaces_profile_memberships(self):
        def reference(name):
            return record("7203.T", "Toyota", "JP", "TSE", "GP", (name,), industry=("Transportation",))
        self.store.replace_reference("jp-reference", "JP", [reference("Growth")])
        self.store.replace_reference("jp-reference", "JP", [reference("Prime")])
        row = self.store.securities("JP", "", "Toyota", 0, 30)["rows"][0]
        self.assertEqual(row["currency"], "JPY")
        self.assertEqual(row["profile"]["market"], ["Prime"])
        self.assertEqual(row["profile"]["hy"], ["Transportation"])
        self.assertEqual(row["boards"], [])

    def test_failed_refresh_preserves_last_complete_membership(self):
        self.store.replace_directory("gn", [{"code": "pt02GN2091", "name": "纳入富时罗素"}])
        self.store.replace_members("pt02GN2091", [{"code": "sz300666", "name": "江丰电子"}], "CN")
        self.store.fail("pt02GN2091", "test failure")
        self.assertEqual(self.store.boards("CN", "gn", "", 0, 30)["rows"][0]["count"], 1)
        self.assertEqual(self.store.status()["boards"], {"total": 1, "synced": 1, "errors": 1})
        with self.assertRaises(ValueError):
            self.store.replace_directory("gn", [{"code": "invalid", "name": "broken"}])
        self.assertEqual(self.store.boards("CN", "gn", "", 0, 30)["rows"][0]["id"], "pt02GN2091")

    def test_security_keeps_market_identity_and_rejects_indices(self):
        self.assertEqual(security("hk00700", "腾讯控股", "HK")[0], "0700.HK")
        self.assertEqual(security("usAAPL.OQ", "苹果", "US")[0], "AAPL")
        with self.assertRaises(ValueError):
            security("sh000001", "上证指数", "CN")


class CatalogTransportTests(unittest.IsolatedAsyncioTestCase):
    async def test_chinese_rank_paginates_and_detects_repeated_symbols(self):
        dupe = False

        def respond(request):
            offset = int(request.url.params["offset"])
            self.assertEqual(request.url.params["_appver"], "11.17.0")
            self.assertEqual(request.url.params["board_code"], "aStock")
            ids = list(range(1, 101)) if offset == 0 else [1 if dupe else 101]
            return httpx.Response(200, json={"code": 0, "data": {"offset": offset, "total": 101,
                "rank_list": [{"code": f"sz{i:06d}", "name": "样例"} for i in ids]}})

        async with httpx.AsyncClient(transport=httpx.MockTransport(respond)) as client:
            self.assertEqual(len(await ranked(client, "hs/getBoardRankList", "aStock")), 101)
            dupe = True
            with self.assertRaisesRegex(ValueError, "Duplicate"):
                await ranked(client, "hs/getBoardRankList", "aStock")

    async def test_hong_kong_lists_parse_the_public_wrapper_as_json(self):
        def respond(request):
            self.assertEqual(request.url.params["board"], "gem_all")
            return httpx.Response(200, text='list_data={"code":0,"data":{"page":0,"stock_count":1,'
                                  '"page_data":["08083~有赞~0.13"]}};')

        async with httpx.AsyncClient(transport=httpx.MockTransport(respond)) as client:
            self.assertEqual(await hk_ranked(client, "gem_all"),
                             [{"code": "08083", "name": "有赞", "stock_type": "GP"}])
