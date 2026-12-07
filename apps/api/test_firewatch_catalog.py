import sqlite3
import unittest
from contextlib import closing
from datetime import date, datetime
from types import SimpleNamespace
from unittest.mock import patch

import httpx
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

from firewatch_catalog import CatalogStore, hk_ranked, ranked, router, security, tencent_candidates
from firewatch_regional import record
from firewatch_sources import CN
from firewatch_station_history import TradingCalendar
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

    def test_concept_snapshot_requires_full_membership_and_does_not_apply_page_filters(self):
        concept = "pt02GN2091"
        self.store.replace_directory("gn", [{"code": concept, "name": "港口", "zgb": "2/2"}])
        self.store.replace_directory("hy", [{"code": "pt01801080", "name": "运输", "zgb": "1/1"}])
        with self.assertRaises(HTTPException) as incomplete:
            self.store.concept_members(concept, 100)
        self.assertEqual(incomplete.exception.status_code, 409)
        self.store.replace_members(concept, [{"code": code, "name": code} for code in ("sh600018", "sh600017")], "CN")
        snapshot = self.store.concept_members(concept, 100)
        self.assertEqual(snapshot["name"], "港口")
        self.assertEqual(snapshot["symbols"], ["sh600017", "sh600018"])
        self.assertIsInstance(date.fromisoformat(snapshot["as_of"]), date)
        with self.assertRaises(HTTPException) as oversized:
            self.store.concept_members(concept, 1)
        self.assertEqual(oversized.exception.status_code, 422)
        with self.assertRaises(HTTPException) as industry:
            self.store.concept_members("pt01801080", 100)
        self.assertEqual(industry.exception.status_code, 404)

    def test_historical_directory_uses_only_complete_observations_available_at_shanghai_close(self):
        board, spare = "pt02111369", "pt02000002"
        day = date.fromisoformat
        ports = [{"code": "sh600017", "name": "日照港"}]
        spare_row = {"code": spare, "name": "其他"}
        def directory(name="港口"):
            self.store.replace_directory("gn", [{"code": board, "name": name}, spare_row])
        def past(at):
            return self.store.concept_members(board, 100, day(at))

        with patch("firewatch_catalog.timestamp", return_value="2026-11-06T07:00:00+00:00"):
            directory()
            self.store.replace_members(board, ports, "CN")
        with self.assertRaisesRegex(HTTPException, "最早归档于 2026-11-06 15:00"):
            past("2026-11-05")
        with patch("firewatch_catalog.timestamp", return_value="2026-11-09T07:00:00.000001+00:00"):
            directory("港口运输")
            self.store.replace_members(board, [*ports, {"code": "sh600018", "name": "上港集团"}], "CN")
        self.assertEqual(past("2026-11-09")["name"], "港口")
        self.assertEqual(past("2026-11-09")["symbols"], ["sh600017"])
        self.assertEqual(past("2026-11-10")["symbols"], ["sh600017", "sh600018"])
        with patch("firewatch_catalog.timestamp", return_value="2026-11-11T04:00:00+00:00"):
            self.store.replace_members(board, [*ports, {"code": "bad", "name": "错误代码"}], "CN")
        self.assertEqual(past("2026-11-11"), past("2026-11-10"))
        with patch("firewatch_catalog.timestamp", return_value="2026-11-12T03:00:00+00:00"):
            self.store.replace_directory("gn", [spare_row])
        self.assertEqual(self.store.boards("CN", "gn", "港口", 0, 10, day("2026-11-09"))["rows"][0]["name"], "港口")
        self.assertEqual(self.store.boards("CN", "gn", "港口", 0, 10, day("2026-11-12"))["total"], 0)
        with self.assertRaisesRegex(HTTPException, "已退出"):
            past("2026-11-12")
        history = self.store.concept_timeline(board, ["2026-11-09", "2026-11-10", "2026-11-11", "2026-11-12"], 100)
        self.assertEqual([(point["date"], point["listed"], len(point["symbols"])) for point in history["membership"]],
                         [("2026-11-09", True, 1), ("2026-11-10", True, 2), ("2026-11-12", False, 0)])
        with self.assertRaisesRegex(HTTPException, "超过 1 只"):
            self.store.concept_timeline(board, ["2026-11-09", "2026-11-10"], 1)
        with patch("firewatch_catalog.timestamp", return_value="2026-11-13T04:00:00+00:00"):
            directory()
            with self.assertRaisesRegex(HTTPException, "尚未完整同步"):
                self.store.concept_members(board, 100)
            self.store.replace_members(board, ports, "CN")
        self.assertEqual(past("2026-11-13")["symbols"], ["sh600017"])
        self.assertEqual(self.store.db.execute("SELECT COUNT(*) FROM catalog_concept_lists").fetchone()[0], 2)

    def test_legacy_backfill_uses_original_observation_and_never_promotes_partial_membership(self):
        good, bad = "pt02111369", "pt02000002"
        with patch("firewatch_catalog.timestamp", return_value="2026-11-06T05:30:00+00:00"):
            self.store.replace_directory("gn", [{"code": good, "name": "港口"}, {"code": bad, "name": "其他"}])
            rows = [{"code": "sh600017", "name": "日照港"}]
            self.store.replace_members(good, rows, "CN")
            self.store.replace_members(bad, [*rows, {"code": "bad", "name": "错误代码"}], "CN")
        with self.store.db:
            self.store.db.execute("DROP TABLE catalog_concept_history")
            self.store.db.execute("DROP TABLE catalog_concept_lists")
        reopened = CatalogStore(self.store.db)
        self.assertEqual(reopened.concept_members(good, 100, date(2026, 11, 6))["observed_at"],
                         "2026-11-06T13:30:00+08:00")
        with self.assertRaisesRegex(HTTPException, "尚无"):
            reopened.concept_members(bad, 100, date(2026, 11, 6))
        CatalogStore(self.store.db)
        self.assertEqual(self.store.db.execute("SELECT COUNT(*) FROM catalog_concept_history").fetchone()[0], 1)

    def test_api_search_uses_the_first_trading_close_and_reports_the_archive_boundary(self):
        with closing(sqlite3.connect(":memory:", check_same_thread=False)) as db:
            db.row_factory = sqlite3.Row
            catalog = CatalogStore(db)
            code = "pt02111369"
            with patch("firewatch_catalog.timestamp", return_value="2026-11-09T06:00:00+00:00"):
                catalog.replace_directory("gn", [{"code": code, "name": "港口"}])
                catalog.replace_members(code, [{"code": "sh600017", "name": "日照港"}], "CN")
            app = FastAPI()
            app.include_router(router)
            app.state.catalog_sync = SimpleNamespace(store=catalog)
            app.state.station_history = SimpleNamespace(calendar=TradingCalendar(None))
            with TestClient(app) as client, patch("firewatch_catalog.datetime", wraps=datetime) as clock:
                clock.now.return_value = datetime(2026, 12, 1, 16, tzinfo=CN)
                listing = "/api/universe/boards"
                search = client.get(listing, params={"session_start": "2026-11-08", "q": "港口"}).json()
                self.assertEqual((search["as_of"], search["total"]), ("2026-11-09", 1))
                early = client.get(listing, params={"session_start": "2026-10-01", "q": "港口"}).json()
                self.assertEqual((early["as_of"], early["total"], early["rows"]), ("2026-10-08", 0, []))
                self.assertEqual(early["first_observed"], "2026-11-09T06:00:00.000000+00:00")
                path = f"{listing}/{code}/members"
                self.assertEqual(client.get(path, params={"as_of": "2026-11-08"}).status_code, 409)
                self.assertEqual(client.get(path, params={"as_of": "2026-11-09"}).json()["symbols"], ["sh600017"])
                self.assertEqual(client.get(path, params={"as_of": "2099-12-01"}).status_code, 422)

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

    def test_directory_ordering_filters_before_pagination_and_keeps_unknowns_last(self):
        names = [("sh600001", "B Beta"), ("sh600002", "A Beta"),
                 ("sz000002", "C Beta"), ("sz000001", "Other")]
        boards = [("pt02111369", "Medium"), ("pt02000002", "First"),
                  ("pt02000003", "Largest"), ("pt02000004", "Unsynced")]
        self.store.replace_directory("gn", [{"code": key, "name": label} for key, label in boards])
        for (key, _), stocks in zip(boards, [names[:2], names[:1], names[:3]]):
            self.store.replace_members(key, [{"code": code, "name": label} for code, label in stocks], "CN")
        self.store.save_lookup(security(*names[-1], "CN"))

        def ordered_securities(sort, direction):
            return [self.store.securities("CN", "", "Beta", page, 1, sort=sort, direction=direction)["rows"][0]["symbol"]
                    for page in range(3)]

        self.assertEqual(ordered_securities("name", "asc"), ["sh600002", "sh600001", "sz000002"])
        self.assertEqual(ordered_securities("code", "asc"), ["sz000002", "sh600001", "sh600002"])
        self.assertEqual(ordered_securities("code", "desc"), ["sh600002", "sh600001", "sz000002"])
        self.assertEqual(self.store.securities("CN", "", "", 3, 1, sort="profile", direction="desc")["rows"][0]["symbol"], "sz000001")
        for direction, expected in [("asc", ["First", "Medium", "Largest", "Unsynced"]),
                                    ("desc", ["Largest", "Medium", "First", "Unsynced"])]:
            actual = [self.store.boards("CN", "", "", page, 1, sort="count", direction=direction)["rows"][0]["name"]
                      for page in range(4)]
            self.assertEqual(actual, expected)

    def test_sort_parameters_are_whitelisted_without_changing_default_order(self):
        with closing(sqlite3.connect(":memory:", check_same_thread=False)) as db:
            db.row_factory = sqlite3.Row
            store = CatalogStore(db)
            store.replace_members("cn-all", [{"code": "sh600001", "name": "B"}, {"code": "sz000001", "name": "A"}], "CN", "All")
            app = FastAPI()
            app.include_router(router)
            app.state.catalog_sync = SimpleNamespace(store=store)
            with TestClient(app) as client:
                listing = "/api/universe/securities"
                self.assertEqual(client.get(listing).json()["rows"][0]["name"], "B")
                self.assertEqual(client.get(listing, params={"sort": "name", "direction": "asc"}).json()["rows"][0]["name"], "A")
                self.assertEqual(client.get(listing, params={"sort": "count"}).status_code, 422)
                self.assertEqual(client.get(listing, params={"sort": "name", "direction": "random"}).status_code, 422)

    def test_security_keeps_market_identity_and_rejects_indices(self):
        self.assertEqual(security("hk00700", "腾讯控股", "HK")[0], "0700.HK")
        self.assertEqual(security("usAAPL.OQ", "苹果", "US")[0], "AAPL")
        with self.assertRaises(ValueError):
            security("sh000001", "上证指数", "CN")


class CatalogTransportTests(unittest.IsolatedAsyncioTestCase):
    async def test_candidates_use_provider_order_and_market_units(self):
        for market, code in [("CN", "sz002815"), ("HK", "hk00700"), ("US", "usNVDA.OQ")]:
            for kind, sort in [("recommended", "priceRatio"), ("trending", "turnover")]:
                def respond(request):
                    self.assertEqual(request.url.host, "proxy.finance.qq.com")
                    self.assertEqual(request.url.params["sort_type"], sort)
                    row = {"code": code, "name": "示例", "turnover": "25", "volume": "2", "zdf": "3.2"}
                    return httpx.Response(200, json={"code": 0, "data": {"rank_list": [row]}})
                async with httpx.AsyncClient(transport=httpx.MockTransport(respond)) as client:
                    result = await tencent_candidates(client, client, market, kind, "all")
                quote = result["rows"][0]["quote"]
                self.assertEqual(quote["turnover_amount"], 250000 if market == "CN" else 25)
                self.assertEqual(quote["volume"], 200 if market == "CN" else 2)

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
