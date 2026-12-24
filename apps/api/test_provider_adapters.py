"""Core tests for asset model, host-breaker runtime and facade merge/failover contracts."""

import asyncio
import os

os.environ.setdefault("FIREWATCH_TRACKING_DB", ":memory:")

import unittest
from unittest.mock import patch

import httpx

from firewatch_assets import AssetClass, parse_asset_ref
from firewatch_adapters.facade import MarketDataFacade
from firewatch_adapters.ports import AllSourcesFailedError, MarketDataAdapter
from firewatch_adapters.runtime import ProviderRuntime
from firewatch_breaker import breaker_for, reset_breakers


class FakeQuoteAdapter(MarketDataAdapter):
    def __init__(self, adapter_id, asset_classes, behavior):
        self.id = adapter_id
        self.name = adapter_id
        self.asset_classes = frozenset(asset_classes)
        self.capabilities = frozenset({"quotes"})
        self.behavior = behavior
        self.calls = []
        self.default_timeout = 0.2

    async def fetch_quotes(self, ctx, refs):
        self.calls.append([r.symbol for r in refs])
        result = self.behavior(refs)
        if asyncio.iscoroutine(result):
            result = await result
        return result


class FakeBoardAdapter(MarketDataAdapter):
    def __init__(self, adapter_id, behavior):
        self.id = adapter_id
        self.name = adapter_id
        self.capabilities = frozenset({"board_rank"})
        self.behavior = behavior

    async def fetch_board_rank(self, ctx, kind="hy", direction="down", limit=40):
        return self.behavior(kind, limit)


class AssetModelTests(unittest.TestCase):
    def test_parse_stock_etf_and_new_namespaces(self):
        s = parse_asset_ref("600519")
        self.assertEqual((s.symbol, s.asset_class, s.market), ("sh600519", "equity", "CN"))
        e = parse_asset_ref("sh510300")
        self.assertEqual((e.symbol, e.asset_class), ("sh510300", "etf"))
        f = parse_asset_ref("fut:au2702")
        self.assertEqual((f.symbol, f.asset_class, f.meta["sina"], f.meta["em_code"]),
                         ("FUT:AU2702", "futures", "nf_AU2702", "au2702"))
        f_if = parse_asset_ref("FUT:IF0")
        self.assertEqual((f_if.meta["sina"], f_if.meta["em_code"]), ("nf_IF0", "IF0"))
        hf = parse_asset_ref("FUT:HF_GC")
        self.assertEqual((hf.asset_class, hf.meta["yahoo"], hf.meta["tencent"]),
                         ("futures", "GC=F", "hf_GC"))
        c = parse_asset_ref("BTC", AssetClass.CRYPTO)
        self.assertEqual((c.symbol, c.meta["binance"], c.meta["yahoo"], c.meta["coingecko"]),
                         ("CRYPTO:BTC", "BTCUSDT", "BTC-USD", "bitcoin"))
        cmd = parse_asset_ref("GOLD", AssetClass.COMMODITY)
        self.assertEqual((cmd.symbol, cmd.meta["yahoo"], cmd.meta["catalog"]["etf"]),
                         ("CMDTY:GOLD", "GC=F", "sh518880"))
        with self.assertRaises(ValueError):
            parse_asset_ref("FUT:UNKNOWN9")
        with self.assertRaises(ValueError):
            parse_asset_ref("CMDTY:NOTREAL")


class FacadeQuoteMergeTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()

    async def test_primary_timeout_falls_back_and_partial_results_merge_per_symbol(self):
        async def slow_primary(refs):
            await asyncio.sleep(0.5)
            return {}

        def partial_second(refs):
            return {r.symbol: {"price": 10.0, "change_pct": 1.0} for r in refs if r.symbol == "sh600001"}

        def third_only_missing(refs):
            self.assertEqual([r.symbol for r in refs], ["sh600002"])
            return {"sh600002": {"price": 20.0, "change_pct": -1.5}}

        a1 = FakeQuoteAdapter("p1", ("equity",), slow_primary)
        a2 = FakeQuoteAdapter("p2", ("equity",), partial_second)
        a3 = FakeQuoteAdapter("p3", ("equity",), third_only_missing)
        facade = MarketDataFacade(adapters={"p1": a1, "p2": a2, "p3": a3},
                                  chains={("quotes", "stock"): ("p1", "p2", "p3")})
        env = await facade.quote_dataset(object(), ["sh600001", "sh600002", "BAD!!"])
        self.assertEqual(set(env.data.keys()), {"sh600001", "sh600002"})
        self.assertEqual(env.data["sh600001"]["source"], "p2")
        self.assertEqual(env.data["sh600002"]["source"], "p3")
        self.assertEqual(env.missing, ["BAD!!"])
        self.assertTrue(env.partial)
        self.assertEqual(set(env.sources), {"p2", "p3"})
        self.assertEqual(len(a1.calls), 1)  # slow primary timed out and never retried

    async def test_multi_source_partial_fill_within_same_round(self):
        def only_a(refs):
            return {r.symbol: {"price": 5} for r in refs if r.symbol == "sh600001"}

        def only_b(refs):
            return {r.symbol: {"price": 6} for r in refs if r.symbol == "sh600002"}

        facade = MarketDataFacade(adapters={"a": FakeQuoteAdapter("a", ("equity",), only_a),
                                           "b": FakeQuoteAdapter("b", ("equity",), only_b)},
                                  chains={("quotes", "stock"): ("a", "b")})
        out = await facade.quotes(object(), ["sh600001", "sh600002"])
        self.assertEqual(len(out), 2)
        self.assertEqual(out["sh600001"]["source"], "a")
        self.assertEqual(out["sh600002"]["source"], "b")

    async def test_board_rank_failover_and_stale_cache(self):
        good_row = [{"board_id": "pt1", "name": "电子", "change_pct": 1.2}]
        calls = {"count": 0}

        def fail_first(kind, limit):
            raise httpx.ConnectError("down")

        def ok_second(kind, limit):
            calls["count"] += 1
            return good_row

        def dead_second(kind, limit):
            raise httpx.ConnectError("also down")

        b1 = FakeBoardAdapter("t1", fail_first)
        b2 = FakeBoardAdapter("t2", ok_second)
        facade = MarketDataFacade(adapters={"t1": b1, "t2": b2}, catalog_store=None)
        facade.chains[("board_rank", "boards")] = ("t1", "t2")
        env = await facade.board_rank(object(), kind="hy")
        self.assertEqual(env.source, "t2")
        self.assertEqual(env.data[0]["name"], "电子")
        self.assertTrue(env.degraded)

        # Now break all sources and expire cache TTL manually -> stale cached snapshot served.
        b2.behavior = dead_second
        for key, (ts, payload) in list(facade._cache.items()):
            facade._cache[key] = (ts - 999, payload)
        stale = await facade.board_rank(object(), kind="hy")
        self.assertTrue(stale.stale)
        self.assertEqual(stale.data[0]["board_id"], "pt1")

        # Fresh facade with all failing -> raises AllSourcesFailedError.
        dead = MarketDataFacade(adapters={"t1": b1, "t2": FakeBoardAdapter("t2", dead_second)})
        dead.chains[("board_rank", "boards")] = ("t1", "t2")
        with self.assertRaises(AllSourcesFailedError):
            await dead.board_rank(object(), kind="hy")


class HostCircuitIsolationTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()

    def _adapter(self):
        adapter = MarketDataAdapter()
        adapter.id = "eastmoney"
        adapter.rate_limit = 500.0
        adapter.burst = 100
        return adapter

    async def test_runtime_host_breaker_open_does_not_block_sibling_host(self):
        host_a = breaker_for("broken.example.com")
        for _ in range(5):
            host_a.record_failure()
        self.assertTrue(host_a.is_open())
        calls = []

        def handler(request):
            calls.append(str(request.url))
            return httpx.Response(200, json={"ok": True})

        runtime = ProviderRuntime()
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            with patch("firewatch_adapters.runtime.GATES", {}):
                with self.assertRaises(Exception):
                    await runtime.get_json(client, "https://broken.example.com/api/qt/test", adapter=self._adapter())
                self.assertEqual(calls, [], "open host circuit must skip before network IO")
                out = await runtime.get_json(client, "https://healthy-sibling.example.com/api/qt/test",
                                             adapter=self._adapter())
                self.assertEqual(out["ok"], True)
                self.assertEqual(len(calls), 1)

    async def test_runtime_records_aggregate_health_counts_and_resets_on_success(self):
        def handler(request):
            if "fail" in str(request.url):
                raise httpx.RemoteProtocolError("RST", request=request)
            return httpx.Response(200, json={"ok": 1})

        runtime = ProviderRuntime()
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            with patch("firewatch_adapters.runtime.GATES", {}):
                with self.assertRaises(httpx.RemoteProtocolError):
                    await runtime.get_json(client, "https://h1.example.com/fail", adapter=self._adapter())
                self.assertEqual(breaker_for("eastmoney").failures, 1)
                self.assertEqual(breaker_for("h1.example.com").failures, 1)
                await runtime.get_json(client, "https://h2.example.com/ok", adapter=self._adapter())
                self.assertEqual(breaker_for("eastmoney").failures, 0)
                self.assertEqual(breaker_for("h2.example.com").failures, 0)

    async def test_provider_runtime_http_and_host_gate(self):
        def handler(request):
            return httpx.Response(200, json={"v": 42})

        runtime = ProviderRuntime(host_rates={})
        adapter = self._adapter()
        adapter.id = "testprov"
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            j = await runtime.get_json(client, "https://rt-test.example.com/data", adapter=adapter)
            self.assertEqual(j["v"], 42)
            breaker = breaker_for("rt-test.example.com")
            breaker.record_failure()
            breaker.record_failure()
            breaker.record_failure()
            with self.assertRaises(Exception):
                await runtime.get_json(client, "https://rt-test.example.com/data", adapter=adapter)
