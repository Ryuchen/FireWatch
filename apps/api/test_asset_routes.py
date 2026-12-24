"""Offline contract tests for multi-asset routes with a stubbed facade on app.state."""

import os

os.environ.setdefault("FIREWATCH_TRACKING_DB", ":memory:")

import unittest
from unittest.mock import AsyncMock

from fastapi import FastAPI
from fastapi.testclient import TestClient

from firewatch_adapters.facade import MarketDataFacade
from firewatch_adapters.ports import AllSourcesFailedError, DatasetEnvelope, MarketDataAdapter
from firewatch_asset_routes import router, summarize_crypto_sources


class StubCryptoAdapter(MarketDataAdapter):
    asset_classes = frozenset({"crypto"})
    capabilities = frozenset({"quotes"})

    def __init__(self, aid, price):
        self.id = aid
        self.name = aid
        self.p = price

    async def fetch_quotes(self, ctx, refs):
        if self.p is None:
            raise ValueError("upstream dead")
        return {refs[0].symbol: {"symbol": refs[0].symbol, "price": self.p, "currency": "USD",
                                 "quote_currency": "USD", "change_pct": 1.0, "source": self.id}}


class FakeMarketResearch:
    client = object()

    async def series(self, symbol, period, adjustment, cutoff):
        return [{"time": "2026-12-24", "open": 1, "high": 2, "low": 0.5, "close": 1.5, "volume": 100}], "raw", "fake", None


def make_app(facade):
    app = FastAPI()
    app.include_router(router)
    app.state.market_facade = facade
    app.state.market_research = FakeMarketResearch()
    return app


class AssetRouteTests(unittest.TestCase):
    def test_batch_quotes_and_validation(self):
        facade = MarketDataFacade(adapters={"a": StubCryptoAdapter("a", 100.0)},
                                  chains={("quotes", "crypto"): ("a",)})
        with TestClient(make_app(facade)) as client:
            r = client.post("/api/market/assets/quotes", json={"symbols": ["BTC"], "asset_class": "crypto"})
            self.assertEqual(r.status_code, 200, r.text)
            body = r.json()
            self.assertIn("CRYPTO:BTC", body["quotes"])
            self.assertFalse(body["partial"])
            bad = client.post("/api/market/assets/quotes", json={"symbols": "BTC"})
            self.assertEqual(bad.status_code, 422)

    def test_asset_list_and_fallback_on_502(self):
        facade = MarketDataFacade()
        env = DatasetEnvelope(data=[{"symbol": "BTC"}], source="a", sources=["a"], meta={"total": 1})
        facade.asset_list = AsyncMock(return_value=env)
        with TestClient(make_app(facade)) as client:
            r = client.get("/api/market/assets/list", params={"asset_class": "crypto"})
            self.assertEqual(r.status_code, 200)
            self.assertEqual(r.json()["rows"][0]["symbol"], "BTC")
            self.assertEqual(client.get("/api/market/assets/list", params={"asset_class": "bad"}).status_code, 422)

            facade.asset_list = AsyncMock(side_effect=AllSourcesFailedError(DatasetEnvelope(data=[], degraded=[{"adapter": "x"}])))
            err = client.get("/api/market/assets/list", params={"asset_class": "etf"})
            self.assertEqual(err.status_code, 502)
            self.assertIn("degraded", err.json()["detail"])

    def test_asset_detail_crypto_sources_comparison_and_etf_bars(self):
        crypto_facade = MarketDataFacade(adapters={
            "binance": StubCryptoAdapter("binance", 100.0),
            "yahoo": StubCryptoAdapter("yahoo", 102.0),
            "coingecko": StubCryptoAdapter("coingecko", None),
        })
        crypto_facade.bars = AsyncMock(return_value=DatasetEnvelope(
            data=[{"time": "2026-12-24", "open": 1, "high": 2, "low": 1, "close": 1.5, "volume": 1}],
            source="binance", meta={"basis": "raw", "currency": "USD"},
        ))
        with TestClient(make_app(crypto_facade)) as client:
            r = client.get("/api/market/assets/detail", params={"symbol": "BTC", "asset_class": "crypto"})
            self.assertEqual(r.status_code, 200, r.text)
            body = r.json()
            comp = body["sources_comparison"]
            self.assertEqual(len(comp), 3)
            avail = [c for c in comp if c["available"]]
            dead = [c for c in comp if not c["available"]]
            self.assertEqual(len(avail), 2)
            self.assertEqual(len(dead), 1)
            self.assertIsNotNone(dead[0]["reason"])
            self.assertAlmostEqual(avail[0]["median_price"], 101.0, places=3)

        etf_facade = MarketDataFacade()
        etf_facade.quote_dataset = AsyncMock(return_value=DatasetEnvelope(
            data={"sh510300": {"price": 4.0, "name": "沪深300ETF"}}, source="tencent",
        ))
        with TestClient(make_app(etf_facade)) as client:
            # Patch classify_etf_category import target lazily only if module exists; create minimal stub module entry.
            import sys
            import types
            stub_mod = types.ModuleType("firewatch_adapters.eastmoney")
            stub_mod.classify_etf_category = lambda name: ("broad", "宽基指数")
            prev = sys.modules.get("firewatch_adapters.eastmoney")
            sys.modules["firewatch_adapters.eastmoney"] = stub_mod
            try:
                r = client.get("/api/market/assets/detail", params={"symbol": "sh510300", "asset_class": "etf"})
            finally:
                if prev is not None:
                    sys.modules["firewatch_adapters.eastmoney"] = prev
                else:
                    sys.modules.pop("firewatch_adapters.eastmoney", None)
            self.assertEqual(r.status_code, 200, r.text)
            self.assertEqual(len(r.json()["bars"]), 1)
            self.assertEqual(r.json()["category_label"], "宽基指数")

    def test_summarize_sources_empty_and_degraded_partial(self):
        rows = [{"available": False, "price": None, "reason": "TimeoutError"}]
        self.assertIsNone(summarize_crypto_sources(rows)[0]["median_price"])


class CatalogCoverageTests(unittest.TestCase):
    def test_intl_and_crypto_catalog_entries_parse_and_have_valid_upstream_codes(self):
        from firewatch_assets import INTL_FUTURES_CATALOG, CRYPTO_CATALOG, parse_asset_ref
        for item in INTL_FUTURES_CATALOG:
            ref = parse_asset_ref(f"FUT:{item['key']}")
            self.assertEqual(ref.meta["sina"], item["sina"])
            self.assertTrue(str(item["sina"]).startswith("hf_"))
            self.assertTrue(item["unit"])
        self.assertEqual(next(i for i in INTL_FUTURES_CATALOG if i["key"] == "HF_PL")["sina"], "hf_XPT")
        for item in CRYPTO_CATALOG:
            ref = parse_asset_ref(f"CRYPTO:{item['base']}")
            self.assertEqual(ref.asset_class, "crypto")
            self.assertTrue(item.get("coingecko"))
        self.assertGreaterEqual(len(INTL_FUTURES_CATALOG), 20)
        self.assertGreaterEqual(len(CRYPTO_CATALOG), 35)


if __name__ == "__main__":
    unittest.main()
