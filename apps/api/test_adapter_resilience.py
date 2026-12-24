"""Regression tests for real-upstream failure modes discovered during live verification."""

import os

os.environ.setdefault("FIREWATCH_TRACKING_DB", ":memory:")

import unittest

import httpx

from firewatch_adapters.eastmoney import EastmoneyAdapter
from firewatch_adapters.facade import MarketDataFacade
from firewatch_adapters.ports import MarketDataAdapter, ProviderContext
from firewatch_adapters.runtime import ProviderRuntime
from firewatch_adapters.sina_futures import SinaFuturesAdapter
from firewatch_assets import parse_asset_ref
from firewatch_breaker import reset_breakers


class ResilienceRegressionTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()

    def test_yahoo_one_hour_period_mapped_for_crypto_fallback(self):
        from firewatch_adapters.yahoo import _BAR_PERIODS
        self.assertEqual(_BAR_PERIODS.get("1h"), ("1h", "1mo"))

    async def test_eastmoney_mirror_failover_and_ut_param(self):
        hosts_seen = []

        def handler(request):
            hosts_seen.append(request.url.host)
            self.assertEqual(request.url.params.get("ut"), "fa5fd1943c7b34063ba97b0210095135")
            if request.url.host == "push2.eastmoney.com":
                raise httpx.RemoteProtocolError("RST primary", request=request)
            return httpx.Response(200, json={"data": {"total": 1, "diff": [
                {"f12": "510300", "f13": 1, "f14": "沪深300ETF", "f2": 4.0, "f3": 1.0, "f6": 1e8},
            ]}})

        adapter = EastmoneyAdapter()
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            ctx = ProviderContext(client=client, runtime=ProviderRuntime(), extra={"facade": None})
            out = await adapter.fetch_asset_list(ctx, "etf", category="all", limit=10)
        self.assertIn("31.push2.eastmoney.com", hosts_seen)
        self.assertEqual(out["rows"][0]["symbol"], "sh510300")
        self.assertEqual(out["total"], 1)

    async def test_eastmoney_limit_pool_rc102_raises_to_trigger_facade_fallback(self):
        def handler(request):
            return httpx.Response(200, json={"rc": 102, "data": None})

        adapter = EastmoneyAdapter()
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            ctx = ProviderContext(client=client, runtime=ProviderRuntime())
            with self.assertRaises(ValueError):
                await adapter.fetch_limit_pool(ctx, "zt")

    async def test_sina_daily_kline_sends_symbol_param(self):
        seen_params = []

        def handler(request):
            seen_params.append(request.url.params.get("symbol"))
            body = 'var _AU0=( [{"d":"2026-12-23","o":"1","h":"2","l":"0.5","c":"1.5","v":"10","p":"5","s":"1.4"}]);'
            return httpx.Response(200, content=body.encode("utf-8"))

        adapter = SinaFuturesAdapter()
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            ctx = ProviderContext(client=client, runtime=ProviderRuntime())
            ref = parse_asset_ref("FUT:AU0")
            out = await adapter.fetch_bars(ctx, ref, period="day")
        self.assertEqual(seen_params, ["AU0"])
        self.assertEqual(out["rows"][0]["close"], 1.5)

    async def test_sina_global_daily_bars_supports_commodity_ref(self):
        def handler(request):
            self.assertEqual(request.url.params.get("symbol"), "GC")
            body = 'var _g=([{"date":"2026-12-23","open":"3600","high":"3660","low":"3590","close":"3660","volume":"12"}]);'
            return httpx.Response(200, content=body.encode("utf-8"))

        adapter = SinaFuturesAdapter()
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            ctx = ProviderContext(client=client, runtime=ProviderRuntime())
            ref = parse_asset_ref("CMDTY:GOLD")
            out = await adapter.fetch_bars(ctx, ref, period="day")
        self.assertEqual(out["rows"][0]["close"], 3660.0)

    async def test_partial_flag_only_when_data_missing_not_when_failover_fills_all(self):
        class FlakyFirst(MarketDataAdapter):
            id = "f1"
            capabilities = frozenset({"quotes"})
            asset_classes = frozenset({"equity"})

            async def fetch_quotes(self, ctx, refs):
                raise httpx.ConnectError("down")

        class GoodSecond(MarketDataAdapter):
            id = "f2"
            capabilities = frozenset({"quotes"})
            asset_classes = frozenset({"equity"})

            async def fetch_quotes(self, ctx, refs):
                return {r.symbol: {"price": 10, "change_pct": 1.0} for r in refs}

        facade = MarketDataFacade(adapters={"f1": FlakyFirst(), "f2": GoodSecond()},
                                  chains={("quotes", "stock"): ("f1", "f2")})
        env = await facade.quote_dataset(object(), ["sh600001", "sh600002"])
        self.assertFalse(env.partial)  # all requested symbols filled by fallback
        self.assertTrue(env.degraded)  # degradation trail preserved for transparency
        self.assertEqual(env.sources, ["f2"])



    async def test_etf_category_cache_continues_when_page_short_of_total_and_finds_bond(self):
        page1 = [{"f12": f"510{i:03d}", "f13": 1, "f14": f"行业ETF{i}", "f2": 2.0, "f3": 9 - i * 0.01, "f6": 1e8}
                 for i in range(50)]
        page2 = [{"f12": f"511{i:03d}", "f13": 1, "f14": f"国债ETF{i}", "f2": 100.0, "f3": 0.1, "f6": 5e7}
                 for i in range(50)]

        async def handler(request):
            pn = int(request.url.params.get("pn", 1))
            # Deliberately return 50 items per page even though pz=200, total=100.
            diff = page1 if pn == 1 else (page2 if pn == 2 else [])
            return httpx.Response(200, json={"data": {"total": 100, "diff": diff}})

        adapter = EastmoneyAdapter()
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            ctx = ProviderContext(client=client, runtime=ProviderRuntime())
            out = await adapter.fetch_asset_list(ctx, "etf", category="bond", limit=20)
        self.assertEqual(out["total"], 50)
        self.assertTrue(all(r["category"] == "bond" for r in out["rows"]))

    async def test_futures_contracts_exact_total_and_excludes_continuous_alias(self):
        raw_rows = [
            {"f12": "aum", "f13": 113, "f14": "沪金主连", "f2": 788.0, "f3": 1.0, "f4": 8.0, "f5": 10, "f6": 1e6, "f108": 50},
            {"f12": "au2702", "f13": 113, "f14": "沪金2702", "f2": 788.0, "f3": 1.0, "f4": 8.0, "f5": 10, "f6": 1e7, "f108": 50},
            {"f12": "cu2702", "f13": 113, "f14": "沪铜2702", "f2": 90000.0, "f3": 1.0, "f4": 900, "f5": 20, "f6": 2e7, "f108": 60},
        ]

        async def handler(request):
            return httpx.Response(200, json={"data": {"total": 3, "diff": raw_rows}})

        adapter = EastmoneyAdapter()
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            ctx = ProviderContext(client=client, runtime=ProviderRuntime())
            out = await adapter.fetch_asset_list(ctx, "futures", category="contracts", limit=10)
        self.assertEqual(out["total"], 2)
        self.assertEqual({r["symbol"] for r in out["rows"]}, {"FUT:AU2702", "FUT:CU2702"})


if __name__ == "__main__":
    unittest.main()
