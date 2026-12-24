"""Unit and contract tests for the market observatory APIs (offline; upstream fetchers mocked)."""

import os

os.environ.setdefault("FIREWATCH_TRACKING_DB", ":memory:")

import unittest
from unittest.mock import AsyncMock, patch

from fastapi.testclient import TestClient

from firewatch_catalog import CatalogStore
from firewatch_observatory import (
    compute_breadth,
    limit_prices,
    parse_astock_row,
    parse_board_row,
)
from firewatch_sqlite import SharedConnection
from server import app


def astock_row(code, name, price, zdf, zd=None, turnover="1000"):
    price_f = float(price)
    zd_f = float(zd) if zd is not None else round(price_f - price_f / (1 + float(zdf) / 100), 2)
    return {
        "code": code, "name": name, "zxj": f"{price_f:.2f}", "zdf": str(zdf),
        "zd": f"{zd_f:.2f}", "turnover": str(turnover),
    }


class PureLogicTests(unittest.TestCase):
    def test_limit_prices_follow_board_and_st_rules(self):
        self.assertEqual(limit_prices("sh600519", "贵州茅台", 100.0), (110.0, 90.0))
        self.assertEqual(limit_prices("sh600123", "ST测试", 100.0), (105.0, 95.0))
        self.assertEqual(limit_prices("sz300750", "宁德时代", 100.0), (120.0, 80.0))
        self.assertEqual(limit_prices("sh688981", "中芯国际", 10.03), (12.04, 8.02))
        self.assertEqual(limit_prices("bj920001", "北交新股", 10.0), (13.0, 7.0))

    def test_breadth_counts_unquoted_separately_and_buckets_sum_to_traded(self):
        raw = [
            astock_row("sh600001", "主板涨", 11.0, 10.0, 1.0),
            astock_row("sh600002", "ST涨停", 5.25, 5.0, 0.25),
            astock_row("sz300001", "创业跌", 80.0, -20.0, -20.0),
            astock_row("sh600003", "平盘股", 10.0, 0.0, 0.0),
            astock_row("sz000001", "小涨", 10.5, 5.0, 0.5),
            astock_row("sh600004", "停牌股", 0.0, 0.0, 0.0),
        ]
        records = [parse_astock_row(r) for r in raw]
        b = compute_breadth(records, reported_total=5584)
        self.assertEqual(b["total"], 5584)
        self.assertEqual(b["traded"], 5)
        self.assertEqual(b["unquoted"], 1)
        self.assertEqual((b["up"], b["down"], b["flat"]), (3, 1, 1))
        self.assertEqual(b["limit_up"], 2)
        self.assertEqual(b["limit_down"], 1)
        self.assertEqual(sum(x["count"] for x in b["buckets"]), b["traded"])
        self.assertEqual(b["buckets"][0]["count"], 3)

    def test_parse_board_row_converts_units_and_lead(self):
        item = {
            "code": "pt01801890", "name": "机械设备", "zxj": "1785.88", "zdf": "2.42", "zdf_d5": "-1.59",
            "zdf_d20": "12.75", "zgb": "389/543", "turnover": "12792349", "zljlr": "410496.24", "hsl": "2.22",
            "lzg": {"code": "sz301160", "name": "翔楼新材", "zd": "6.07", "zdf": "20.00", "zxj": "36.42"},
        }
        parsed = parse_board_row(item)
        self.assertEqual(parsed["up_count"], 389)
        self.assertEqual(parsed["member_count"], 543)
        self.assertEqual(parsed["turnover_amount"], 127923490000.0)
        self.assertAlmostEqual(parsed["main_inflow"], 4104962400.0)
        self.assertEqual(parsed["lead"]["symbol"], "sz301160")
        self.assertEqual(parsed["lead"]["change_pct"], 20.0)
        self.assertIsNone(parse_board_row({"name": "missing id"}))


class CatalogObservationQueryTests(unittest.TestCase):
    def test_membership_and_board_page(self):
        db = SharedConnection(":memory:")
        store = CatalogStore(db)
        db.execute("INSERT INTO catalog_boards(id,name,market,kind,active,expected,listed) VALUES(?,?,?,?,1,?,?)",
                   ("pt1", "电子", "CN", "hy", 2, "2026-01-01"))
        for sym, name in (("sh600001", "甲"), ("sh600002", "乙")):
            db.execute("INSERT INTO catalog_securities VALUES(?,?,?,?,?,?,?,?)",
                       (sym, name, "CN", "CNY", "sh", "GP", sym, "2026-01-01"))
            db.execute("INSERT INTO catalog_members VALUES(?,?)", ("pt1", sym))
        db.commit()
        inds = store.industry_membership(["sh600001", "sh600002", "sz999999"])
        self.assertEqual(inds["sh600001"]["name"], "电子")
        self.assertEqual(inds["sh600002"]["board_id"], "pt1")
        self.assertNotIn("sz999999", inds)
        meta, total, rows = store.board_members_page("pt1", 0, 1)
        self.assertEqual(meta["name"], "电子")
        self.assertEqual(total, 2)
        self.assertEqual(len(rows), 1)
        meta2, _, _ = store.board_members_page("nope", 0, 10)
        self.assertIsNone(meta2)
        db.close()


class EndpointContractTests(unittest.TestCase):
    def test_overview_returns_breadth_and_boards(self):
        from types import SimpleNamespace
        from firewatch_adapters.ports import DatasetEnvelope
        from firewatch_adapters.runtime import ProviderRuntime

        board = parse_board_row({
            "code": "pt01801890", "name": "机械设备", "zdf": "2.42", "zgb": "389/543", "turnover": "1000", "zljlr": "10",
        })
        env = DatasetEnvelope(data=[board], source="tencent", sources=["tencent"])
        sample_breadth = compute_breadth([parse_astock_row(astock_row("sh600001", "A", 11, 10, 1))], 5584)
        fake_facade = SimpleNamespace(board_rank=AsyncMock(side_effect=[env, env]),
                                      runtime=ProviderRuntime())
        with TestClient(app) as client:
            client.app.state.observatory_cache = {}
            client.app.state.observatory_locks = {}
            with patch.object(client.app.state, "market_facade", fake_facade), \
                 patch("firewatch_observatory._fetch_full_breadth", new=AsyncMock(return_value=sample_breadth)):
                r = client.get("/api/market/observatory/overview", params={"market": "CN"})
            self.assertEqual(r.status_code, 200, r.text)
            body = r.json()
            self.assertEqual(body["market"], "CN")
            self.assertFalse(body["stale"])
            self.assertEqual(body["breadth"]["total"], 5584)
            self.assertEqual(body["industries"][0]["name"], "机械设备")
            self.assertEqual(body["industries"][0]["canonical_board_id"], "pt01801890")
            self.assertEqual(body["concepts"][0]["board_id"], "pt01801890")
            bad = client.get("/api/market/observatory/overview", params={"market": "XX"})
            self.assertEqual(bad.status_code, 422)

    def test_watchlist_enrich_and_board_members(self):
        from types import SimpleNamespace
        from firewatch_adapters.ports import DatasetEnvelope
        from firewatch_adapters.runtime import ProviderRuntime

        q = {
            "sh600001": {"symbol": "sh600001", "name": "甲", "price": 12.3, "change_pct": 2.5, "source": "tencent",
                         "as_of": "2026-12-24T07:00:00+00:00"},
        }
        fake_env = DatasetEnvelope(data=q, source="tencent", sources=["tencent"], missing=["sh600002"])
        fake_facade = SimpleNamespace(quote_dataset=AsyncMock(return_value=fake_env), runtime=ProviderRuntime())
        with TestClient(app) as client:
            store = client.app.state.catalog_sync.store
            db = store.db
            db.execute("INSERT OR IGNORE INTO catalog_boards(id,name,market,kind,active,expected,listed) VALUES(?,?,?,?,1,?,?)",
                       ("ptObsTest", "测试行业", "CN", "hy", 2, "2026-01-01"))
            for sym in ("sh600001", "sh600002"):
                db.execute("INSERT OR IGNORE INTO catalog_securities VALUES(?,?,?,?,?,?,?,?)",
                           (sym, "甲" if sym == "sh600001" else "乙", "CN", "CNY", "sh", "GP", sym, "2026-01-01"))
                db.execute("INSERT OR IGNORE INTO catalog_members VALUES(?,?)", ("ptObsTest", sym))
            db.commit()
            with patch.object(client.app.state, "market_facade", fake_facade):
                w = client.post("/api/market/observatory/watchlist-enrich",
                                json={"symbols": ["sh600001", "SH600001", "sh600002", "FUT:AU0", "bad code!!"]})
                self.assertEqual(w.status_code, 200, w.text)
                wb = w.json()
                self.assertEqual(list(wb["quotes"].keys()), ["sh600001"])
                self.assertIn("bad code!!", wb["missing"])
                self.assertEqual(wb["asset_classes"].get("FUT:AU0"), "futures")

                b = client.get("/api/market/observatory/board-members", params={"board": "ptObsTest", "limit": 10})
                self.assertEqual(b.status_code, 200, b.text)
                bb = b.json()
                self.assertEqual(bb["total"], 2)
                self.assertEqual(bb["rows"][0]["symbol"], "sh600001")
                self.assertIsNone(bb["rows"][1]["price"])
                self.assertEqual(bb["missing_quotes"], 1)

            nf = client.get("/api/market/observatory/board-members", params={"board": "ptNotExist"})
            self.assertEqual(nf.status_code, 404)


if __name__ == "__main__":
    unittest.main()
