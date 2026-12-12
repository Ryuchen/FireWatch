"""Regression coverage for quote provenance, licensed adapters and offline reads."""

import asyncio
from datetime import datetime
import tempfile
from pathlib import Path
import unittest
from unittest.mock import AsyncMock, patch

import httpx

import firewatch_data as feeds
from firewatch_breaker import reset_breakers
from firewatch_financial_series import financial_series
from firewatch_market import MarketResearch, financial_data
from firewatch_sources import CN
from firewatch_warehouse import WarehouseStore
from server import Market

AT = datetime(2026, 11, 27, 11, tzinfo=CN)
STOCK = "sz000001"


class MarketReliability(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()
        self.addCleanup(reset_breakers)

    def test_em_preserves_zero_market_and_exchange_time(self):
        def row(code, market):
            return {"f12": code, "f13": market, "f124": int(AT.timestamp()), "f2": 10, "f18": 9, "f5": 100}

        rows = [row("000001", 0), row("000001", 1), row("920001", 0), row("920002", 0)]
        result = feeds.parse_em_quotes({"data": {"diff": rows}}, {STOCK, "sh000001", "bj920001"})
        self.assertEqual(set(result), {STOCK, "sh000001", "bj920001"})
        self.assertEqual(result[STOCK]["as_of"], "2026-11-27T03:00:00+00:00")
        rows[0].pop("f124")
        unstamped = feeds.parse_em_quotes({"data": {"diff": rows}}, {STOCK})[STOCK]
        self.assertIsNone(unstamped["as_of"])
        self.assertFalse(unstamped["timestamp_verified"])

    async def test_timeout_and_cooldown_do_not_block_the_next_source(self):
        seen = []

        def upstream(request):
            seen.append(request.extensions["timeout"]["read"])
            return httpx.Response(429)

        with patch.dict(feeds.GATES, {"sina": feeds.RateGate(1, 1)}):
            async with httpx.AsyncClient(timeout=2, transport=httpx.MockTransport(upstream)) as client:
                with self.assertRaises(httpx.HTTPStatusError):
                    await feeds.call(client, "sina", feeds.SINA_QUOTE)
                with self.assertRaises(ValueError):
                    await asyncio.wait_for(feeds.call(client, "sina", feeds.SINA_QUOTE), 0.5)
        self.assertEqual(seen, [2])

    async def test_incomplete_quotes_and_unrequested_symbols_are_not_live(self):
        first = AsyncMock(return_value={STOCK: {"symbol": STOCK, "as_of": None}, "extra": {}})
        backup = AsyncMock(return_value={STOCK: {"symbol": STOCK, "price": 12, "source": "sina", "as_of": AT.isoformat()}})
        yahoo = AsyncMock(return_value={})
        with patch.dict(feeds.QUOTE_CHANNELS, tencent=first, sina=backup, yahoo=yahoo):
            result = await feeds.fetch_quotes_chain(None, [STOCK, "D05.SI"], at=AT)
        first.assert_awaited_once_with(None, {STOCK})
        backup.assert_awaited_once_with(None, {STOCK})
        yahoo.assert_awaited_once_with(None, {"D05.SI"})
        self.assertEqual(result[STOCK]["channel"], "sina")

    async def test_session_compares_a_stalled_primary_without_replacing_it_with_an_older_quote(self):
        def quote(provider, minute):
            return AsyncMock(return_value={STOCK: {"symbol": STOCK, "price": 12, "source": provider,
                                                    "as_of": AT.replace(hour=10, minute=minute).isoformat()}})

        with patch.dict(feeds.QUOTE_CHANNELS, tencent=quote("tencent", 52), sina=quote("sina", 51),
                        eastmoney=quote("eastmoney", 59)):
            result = await feeds.fetch_quotes_chain(None, [STOCK], at=AT)
            self.assertEqual(result[STOCK]["source"], "eastmoney")

    async def test_single_close_can_be_replaced_by_full_raw_history_and_replayed_offline(self):
        research = MarketResearch(None)
        research.warehouse = WarehouseStore(":memory:")
        self.addCleanup(research.warehouse.close)
        research._get = AsyncMock(return_value={"data": {"bj920001": {"day": [["2026-11-26", 10, 11, 12, 9, 2]]}}})
        rows = [dict(time=day, open=10, high=12, low=9, close=11, volume=200)
                for day in ("2026-11-25", "2026-11-26")]
        with patch.dict(feeds.BAR_CHANNELS, {"sina": AsyncMock(return_value=(rows, "raw", "sina"))}, clear=True):
            result = await research.series("bj920001", "day", "qfq", AT)
            self.assertEqual(result[:3], (rows, "raw", "sina"))
        self.assertEqual(research.cached_daily("bj920001", "qfq", "day", AT)[1:3], ("raw", "warehouse"))
        self.assertIsNone(research.warehouse.coverage("bj920001", "qfq"))

    async def test_licensed_adapter_can_supply_all_three_missing_datasets(self):
        for registry in (feeds.CHAIN, feeds.PROVIDERS, feeds.GATES, feeds.QUOTE_CHANNELS, feeds.BAR_CHANNELS,
                         feeds.FINANCIAL_CHANNELS):
            self.enterContext(patch.dict(registry))
        cn = frozenset({"CN"})
        spec = feeds.ProviderSpec("licensed", "Test", "licensed", False, True, 2, 2, (
            feeds.CAPS["quote"](cn), feeds.CAPS["bars"](cn, "5y"), feeds.CAPS["fundamentals"](cn)))
        quotes = AsyncMock(return_value={STOCK: {"symbol": STOCK, "price": 12, "source": "licensed", "as_of": AT.isoformat()}})
        bars = AsyncMock(return_value=([{"time": "2026-11-26", "close": 4}], "qfq", "licensed"))
        reports = AsyncMock(return_value=[{"provider": "licensed", "period": "2026Q3"}])
        feeds.register_cn_provider(spec, quotes=quotes, bars=bars, fundamentals=reports)
        for capability in ("quote", "bars", "fundamentals"):
            feeds.CHAIN[capability, "CN"] = ("licensed",)
        self.assertEqual((await feeds.fetch_quotes_chain(None, {STOCK}, at=AT))[STOCK]["channel"], "licensed")
        self.assertEqual((await MarketResearch(None).daily_fallback(STOCK, "day", "qfq", AT))[2], "licensed")
        self.assertEqual((await financial_series(None, STOCK, AT))[0]["provider"], "licensed")

    async def test_restart_replays_stale_data_without_feeding_execution_or_changing_basis(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "market.sqlite3"
            store = WarehouseStore(path)
            market = Market(None)
            market.warehouse = store
            market.remember(STOCK, {"symbol": STOCK, "price": 12, "source": "sina", "as_of": AT.isoformat()})
            research = MarketResearch(None)
            research.warehouse = store
            records = [dict(time=day, open=10, high=12, low=9, close=11, volume=100)
                       for day in ("2026-11-26", "2026-11-27")]
            with patch.dict(feeds.BAR_CHANNELS, eastmoney=AsyncMock(return_value=(records, "qfq", "feed"))):
                result = await research.daily_fallback(STOCK, "week", "qfq", AT)
                self.assertEqual(result[0][0]["volume"], 100)
            research.company.section = AsyncMock(side_effect=ValueError)
            report = {"provider": "sina", "report_date": "2026-09-30", "period": "2026Q3", "roe": 8, "as_of": "2026-11-01"}
            with patch("firewatch_market.financial_series", AsyncMock(return_value=[report])):
                result = await financial_data(research, STOCK, AT, company=True)
                self.assertEqual(result["provider"], "sina")
                self.assertIsNone(result["items"][0]["published"])
            store.close()
            store = WarehouseStore(path)
            try:
                restored = Market(None)
                restored.warehouse = store
                quote, = restored.snapshot({STOCK})
                self.assertTrue(quote["stale"])
                self.assertIsNone(restored.quote_lookup(STOCK))
                self.assertIsNone(restored.quote_at(STOCK, quote["as_of"]))
                research.warehouse = store
                with patch.dict(feeds.BAR_CHANNELS, {}, clear=True):
                    result = await research.daily_fallback(STOCK, "day", "qfq", AT)
                    self.assertEqual(result[2], "warehouse")
                    self.assertEqual([r["time"] for r in result[0]], ["2026-11-26"])
                    self.assertFalse((await research.daily_fallback(STOCK, "day", "raw", AT))[0])
                with patch("firewatch_market.financial_series", AsyncMock(side_effect=ValueError)):
                    for company in (False, True):
                        result = await financial_data(research, STOCK, AT, company=company)
                        self.assertTrue(result["stale"])
                        self.assertIn("cached_at", result)
            finally:
                store.close()
