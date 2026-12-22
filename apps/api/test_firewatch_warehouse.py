"""The local bar warehouse: coverage, gaps, factors and offline degradation."""

from datetime import date, datetime, time, timedelta
import random
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, patch

import httpx

from firewatch_breaker import CircuitOpenError, reset_breakers
from firewatch_market import MarketResearch
from firewatch_sources import CN
from firewatch_station_history import TradingCalendar
from firewatch_warehouse import WarehouseStore, WarehouseSync, last_completed_session

START = date(2026, 11, 20)


def bars(days):
    return [dict(time=str(day), open=9.0, high=11.0, low=8.0, close=10.0, volume=1000.0, amount=10000.0)
            for day in days]


async def _silent_baostock(client, symbol, period, adjustment, cutoff, limit=1023):
    """Hermetic stand-in for the baostock channel.

    The real channel speaks raw TCP (not httpx), so unit tests that walk the
    CN bars fallback chain would otherwise reach public-api.baostock.com and
    pull live rows through empty windows (B4 forensics, 2026-12-07)."""
    return [], None, None


class WarehouseStoreTests(unittest.TestCase):
    def setUp(self):
        self.store = WarehouseStore(":memory:")

    def tearDown(self):
        self.store.close()

    def test_bars_are_keyed_by_symbol_basis_and_date(self):
        added = self.store.upsert("sh600519", "raw", bars([START, START + timedelta(days=1)]), "tencent")
        self.assertEqual(added, 2)
        self.assertEqual(self.store.upsert("sh600519", "raw", bars([START]), "sina"), 0)
        self.assertEqual([row[0] for row in
                          self.store.db.execute("SELECT provider FROM bars WHERE ts=?", (str(START),))], ["sina"])
        self.assertEqual(len(self.store.rows("sh600519", "raw")), 2)
        coverage = self.store.coverage("sh600519", "raw")
        self.assertEqual((coverage["first"], coverage["last"], coverage["rows"]),
                         (str(START), str(START + timedelta(days=1)), 2))

    def test_a_long_weekday_run_without_bars_is_reported_as_a_gap(self):
        days = [START + timedelta(days=n) for n in range(20)]  # Fri 20 Nov through Wed 9 Dec
        self.store.upsert("sz002815", "raw", bars(days[:1]), "tencent")
        self.assertEqual(self.store.gaps("sz002815", "raw", days[0], days[-1]), [("2026-11-23", "2026-12-09")])

    def test_weekends_and_isolated_holidays_are_not_gaps(self):
        days = [START + timedelta(days=n) for n in range(20)]
        self.store.upsert("sz002815", "raw", bars([day for day in days if day.weekday() < 2]), "tencent")
        self.assertEqual(self.store.gaps("sz002815", "raw", days[0], days[-1]), [])

    def test_verified_exchange_closures_are_not_gaps(self):
        self.store.calendar = TradingCalendar(None)
        self.assertEqual(self.store.gaps("sz002815", "qfq", "2025-01-28", "2025-02-04"), [])
        self.assertEqual(self.store.gaps("sz002815", "qfq", "2025-10-01", "2025-10-08"), [])
        self.assertEqual(self.store.gaps("sz002815", "qfq", "2025-10-09", "2025-10-16"),
                         [("2025-10-09", "2025-10-16")])

    def test_week_and_month_candles_come_from_the_stored_day_bars(self):
        days = [START, START + timedelta(days=1), START + timedelta(days=2)]  # Mon..Wed of ISO week 47
        self.store.upsert("sh600519", "raw", bars(days), "tencent")
        rows, deeper = self.store.deepen("sh600519", "raw", "week", [])
        self.assertTrue(deeper)
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["time"], str(days[-1]))

    def test_adjusted_series_is_recomputed_from_raw_bars_and_factors(self):
        self.store.upsert("sh600519", "raw", bars([START]), "tencent")
        self.store.save_factors("sh600519", {str(START): 0.5}, "tencent")
        adjusted = self.store.adjusted("sh600519", self.store.rows("sh600519", "raw"))
        self.assertEqual(adjusted[0]["close"], 5.0)
        self.assertEqual(self.store.adjusted("sh600519", bars([START + timedelta(days=1)]))[0]["adjustment"], "raw")

    def test_pruning_an_open_session_rewrites_coverage(self):
        self.store.upsert("sh600519", "raw", bars([START, START + timedelta(days=1)]), "tencent")
        self.store.upsert("sh600519", "raw", [{"time": str(START + timedelta(days=2)), "open": 9.0, "high": 11.0,
                                               "low": 8.0, "close": 10.0, "volume": 100.0, "amount": None}], "tencent")
        self.assertEqual(self.store.coverage("sh600519", "raw")["last"], str(START + timedelta(days=2)))
        self.assertEqual(self.store.prune("sh600519", "raw", START + timedelta(days=2)), 1)
        coverage = self.store.coverage("sh600519", "raw")
        self.assertEqual((coverage["last"], coverage["rows"]), (str(START + timedelta(days=1)), 2))
        self.assertEqual(self.store.prune("sh600519", "raw", START + timedelta(days=3)), 0)

    def test_feed_health_counts_failures_per_provider(self):
        self.store.health("tencent", True)
        self.store.health("tencent", False, "timeout")
        self.store.health("yahoo", False, "429")
        health = {row["provider"]: row for row in self.store.summary()["health"]}
        self.assertEqual((health["tencent"]["ok"], health["tencent"]["errors"]), (0, 1))
        self.assertEqual(health["yahoo"]["last_error"], "429")


class WarehouseSyncTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        # The breaker registry is process-global, and the paging/factor tests
        # below deliberately trip provider circuits; reset between tests so
        # each one starts with every source closed.
        reset_breakers()
        patcher = patch.dict("firewatch_data.BAR_CHANNELS", {"baostock": _silent_baostock})
        patcher.start()
        self.addCleanup(patcher.stop)

    async def test_daily_cache_distinguishes_the_window_end(self):
        requests = []

        def upstream(request):
            end = request.url.params["param"].split(",")[3]
            requests.append(end)
            return httpx.Response(200, json={"data": {"sh600519": {"day": [
                [end, "9", "10", "11", "8", "100"]]
            }}})

        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            research = MarketResearch(client)
            older, _ = await research.warehouse_page("sh600519", "raw", START, START)
            recent, _ = await research.warehouse_page("sh600519", "raw", START, START + timedelta(days=3))
        self.assertEqual(requests, ["2026-11-20", "2026-11-23"])
        self.assertEqual((older[-1]["time"], recent[-1]["time"]), ("2026-11-20", "2026-11-23"))

    async def test_raw_fallback_cannot_overwrite_adjusted_history(self):
        store = WarehouseStore(":memory:")
        self.addCleanup(store.close)
        old = bars([START])
        store.upsert("sh600519", "qfq", old, "tencent")
        raw = [{**old[0], "close": 10.5}]
        research = SimpleNamespace(warehouse_page=AsyncMock(return_value=(raw, "raw")),
                                   warehouse_alt=AsyncMock(return_value=(raw, "raw", "test")))
        sync = WarehouseSync(research, store, lambda: {"sh600519"})
        rows, _ = await sync.fetch_window("sh600519", "qfq", START, START)
        self.assertEqual(rows, [])
        self.assertEqual(store.rows("sh600519", "qfq")[0]["close"], 10)
        rows, _ = await sync.fetch_window("sh600519", "raw", START, START)
        self.assertEqual(rows, raw)

    async def test_circuit_open_skip_is_not_recorded_as_a_feed_failure(self):
        store = WarehouseStore(":memory:")
        self.addCleanup(store.close)
        research = SimpleNamespace(
            warehouse_page=AsyncMock(side_effect=ValueError("primary down")),
            warehouse_alt=AsyncMock(side_effect=CircuitOpenError("yahoo")),
        )
        sync = WarehouseSync(research, store, lambda: {"sh600519"})
        rows, provider = await sync.page("sh600519", "raw", START, START)
        self.assertEqual((rows, provider), ([], None))
        health = {row["provider"]: row for row in store.summary()["health"]}
        # The primary failure is recorded; breaker skips are deliberate decisions, not failures.
        self.assertEqual(health.get("tencent", {}).get("last_error"), "ValueError")
        self.assertNotIn("eastmoney", health)
        self.assertNotIn("yahoo", health)

    async def test_primary_breaker_skip_is_not_recorded_as_a_feed_failure(self):
        store = WarehouseStore(":memory:")
        self.addCleanup(store.close)
        research = SimpleNamespace(
            warehouse_page=AsyncMock(side_effect=CircuitOpenError("web.ifzq.gtimg.cn")),
            warehouse_alt=AsyncMock(return_value=([{"time": "2026-11-20"}], "raw", None)),
        )
        sync = WarehouseSync(research, store, lambda: {"sh600519"})
        rows, provider = await sync.page("sh600519", "raw", START, START)
        self.assertEqual((rows, provider), ([{"time": "2026-11-20"}], "eastmoney"))
        health = {row["provider"]: row for row in store.summary()["health"]}
        # The primary circuit skip stays out of the panel; the alt channel still serves.
        self.assertNotIn("tencent", health)
        self.assertEqual(health["eastmoney"]["ok"], 1)

    def test_last_completed_session_skips_weekends_and_open_sessions(self):
        closing = time(15, 0)
        self.assertEqual(last_completed_session(datetime(2026, 12, 7, 9, 13, tzinfo=CN), closing),
                         date(2026, 12, 4))
        self.assertEqual(last_completed_session(datetime(2026, 12, 7, 15, 30, tzinfo=CN), closing),
                         date(2026, 12, 7))
        self.assertEqual(last_completed_session(datetime(2026, 12, 5, 20, 0, tzinfo=CN), closing),
                         date(2026, 12, 4))
        self.assertEqual(last_completed_session(datetime(2026, 12, 9, 10, 0, tzinfo=CN), closing),
                         date(2026, 12, 8))

    async def test_a_current_warehouse_skips_the_latest_window_round_trip(self):
        # Frozen at Monday 2026-12-07 09:13 Beijing time, before the close: the newest completed
        # session is Friday 2026-12-04 and the warehouse already holds it, so only the historical
        # gap window may be fetched — the newest-window round-trip is skipped.
        class FrozenDatetime(datetime):
            @classmethod
            def now(cls, tz=None):
                return datetime(2026, 12, 7, 9, 13, tzinfo=tz or CN)

        store = WarehouseStore(":memory:")
        self.addCleanup(store.close)
        for basis in ("raw", "qfq"):
            store.upsert("sh600519", basis, bars([date(2026, 12, 4)]), "tencent")
        research = SimpleNamespace(warehouse_page=AsyncMock(return_value=([], "raw")),
                                   warehouse_alt=AsyncMock(return_value=([], None, "test")))
        sync = WarehouseSync(research, store, lambda: {"sh600519"})
        with patch("firewatch_warehouse.datetime", FrozenDatetime):
            await sync.refresh("sh600519")
        ends = [call.args[3] for call in research.warehouse_page.call_args_list]
        self.assertEqual(len(ends), 2)
        self.assertTrue(all(end < date(2026, 12, 4) for end in ends))

    async def test_a_behind_warehouse_still_fetches_the_latest_window(self):
        class FrozenDatetime(datetime):
            @classmethod
            def now(cls, tz=None):
                return datetime(2026, 12, 7, 9, 13, tzinfo=tz or CN)

        store = WarehouseStore(":memory:")
        self.addCleanup(store.close)
        for basis in ("raw", "qfq"):
            store.upsert("sh600519", basis, bars([START]), "tencent")
        research = SimpleNamespace(warehouse_page=AsyncMock(return_value=([], "raw")),
                                   warehouse_alt=AsyncMock(return_value=([], None, "test")))
        sync = WarehouseSync(research, store, lambda: {"sh600519"})
        with patch("firewatch_warehouse.datetime", FrozenDatetime):
            await sync.refresh("sh600519")
        ends = [call.args[3] for call in research.warehouse_page.call_args_list]
        self.assertIn(date(2026, 12, 7), ends)

    async def test_empty_gap_windows_are_not_refetched_every_round(self):
        class FrozenDatetime(datetime):
            @classmethod
            def now(cls, tz=None):
                return datetime(2026, 12, 7, 9, 13, tzinfo=tz or CN)

        store = WarehouseStore(":memory:")
        self.addCleanup(store.close)
        seeded = [date(2024, 6, 3), date(2026, 12, 4)]
        for basis in ("raw", "qfq"):
            store.upsert("sh600519", basis, bars(seeded), "tencent")
        research = SimpleNamespace(warehouse_page=AsyncMock(return_value=([], "raw")),
                                   warehouse_alt=AsyncMock(return_value=([], None, "test")))
        sync = WarehouseSync(research, store, lambda: {"sh600519"})
        with patch("firewatch_warehouse.datetime", FrozenDatetime):
            sync._round = 1
            await sync.refresh("sh600519")
            first = research.warehouse_page.call_count
            self.assertGreater(first, 0)
            sync._round = 2
            await sync.refresh("sh600519")
            # Both gap windows came back empty last round: no re-fetch until the cooldown expires.
            self.assertEqual(research.warehouse_page.call_count, first)
            sync._round = 1 + WarehouseSync.EMPTY_GAP_ROUNDS
            await sync.refresh("sh600519")
            self.assertEqual(research.warehouse_page.call_count, 2 * first)

    async def test_backfill_pages_backwards_until_the_feed_runs_out(self):
        asked = []
        floor = date(2026, 6, 1)

        def upstream(request):
            param = request.url.params["param"]
            asked.append(param)
            start, end = date.fromisoformat(param.split(",")[2]), date.fromisoformat(param.split(",")[3])
            days = [start + timedelta(days=n) for n in range((end - start).days + 1)]
            days = [day for day in days if day >= floor and day.weekday() < 5]
            return httpx.Response(200, json={"data": {"sh600519": {"day": [
                [str(day), "9.0", "10.0", "11.0", "8.0", "100.0"] for day in days]}}})

        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            research = MarketResearch(client)
            store = WarehouseStore(":memory:")
            research.warehouse = store
            sync = WarehouseSync(research, store, lambda: {"sh600519"}, years=3, cadence=1)
            await sync.refresh("sh600519")
        self.assertGreater(len(asked), 1)
        self.assertTrue(all("day" in param for param in asked))
        coverage = store.coverage("sh600519", "raw")
        self.assertEqual(coverage["first"], str(floor))  # paging stopped where the feed ran out
        self.assertEqual(coverage["provider"], "tencent")
        self.assertEqual(len(store.rows("sh600519", "raw")), coverage["rows"])
        self.assertEqual(store.rows("sh600519", "raw")[0]["volume"], 10000.0)  # lots become shares
        store.close()

    async def test_the_current_session_is_stored_only_after_it_closes(self):
        today = datetime.now(CN).date()
        previous = today - timedelta(days=1)

        def upstream(request):
            return httpx.Response(200, json={"data": {"sh600519": {"day": [
                [str(previous), "9.0", "10.0", "11.0", "8.0", "100.0"],
                [str(today), "10.0", "10.5", "11.0", "9.5", "50.0"]]}}})

        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            research = MarketResearch(client)
            store = WarehouseStore(":memory:")
            research.warehouse = store
            await WarehouseSync(research, store, lambda: {"sh600519"}, years=1).refresh("sh600519")
        closed = datetime.now(CN).hour >= 15  # the mainland session ends at 15:00
        expected = str(today) if closed else str(previous)
        self.assertEqual(store.coverage("sh600519", "raw")["last"], expected)
        stamps = [row["time"] for row in store.rows("sh600519", "raw")]
        # The closed history stays; only the still-open session's candle is withheld.
        self.assertIn(str(previous), stamps)
        self.assertEqual(str(today) in stamps, closed)
        self.assertEqual(stamps[-1], expected)
        store.close()

    async def test_qfq_and_raw_closes_produce_a_per_date_factor(self):
        def upstream(request):
            param = request.url.params["param"]
            key = "qfqday" if param.endswith("qfq") else "day"
            return httpx.Response(200, json={"data": {"sh600519": {key: [
                ["2026-11-20", "18.0", "20.0", "22.0", "16.0", "100.0"]]}}})

        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            research = MarketResearch(client)
            store = WarehouseStore(":memory:")
            research.warehouse = store
            await WarehouseSync(research, store, lambda: {"sh600519"}, years=1).refresh("sh600519")
        self.assertEqual(store.factors("sh600519"), {"2026-11-20": 1.0})
        self.assertIsNotNone(store.coverage("sh600519", "qfq"))
        store.close()

    async def test_alt_channel_backfills_when_the_primary_feed_is_down(self):
        def upstream(request):
            if "gtimg.cn" in request.url.host:
                return httpx.Response(503)
            return httpx.Response(200, json={"data": {"klines": ["2026-11-20,9.0,10.0,11.0,8.0,300,2400"]}})

        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            research = MarketResearch(client)
            store = WarehouseStore(":memory:")
            research.warehouse = store
            await WarehouseSync(research, store, lambda: {"sh600519"}, years=1).refresh("sh600519")
        rows = store.rows("sh600519", "raw")
        self.assertEqual(rows[0]["close"], 10.0)
        self.assertEqual(store.coverage("sh600519", "raw")["provider"], "eastmoney")
        health = {row["provider"]: row for row in store.summary()["health"]}
        self.assertEqual(health["tencent"]["ok"], 0)
        self.assertEqual(health["tencent"]["last_error"], "HTTPStatusError")
        self.assertEqual(health["eastmoney"]["ok"], 1)
        store.close()

    async def test_baostock_backfills_cn_bars_when_eastmoney_answers_empty(self):
        def upstream(request):
            if "gtimg.cn" in request.url.host:
                return httpx.Response(503)
            return httpx.Response(200, json={"data": {"klines": []}})

        async def fake_baostock(client, symbol, period, adjustment, cutoff, limit=1023):
            return bars([START]), adjustment, "baostock://sh.600519"

        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            research = MarketResearch(client)
            store = WarehouseStore(":memory:")
            research.warehouse = store
            with patch.dict("firewatch_data.BAR_CHANNELS", {"baostock": fake_baostock}):
                await WarehouseSync(research, store, lambda: {"sh600519"}, years=1).refresh("sh600519")
        rows = store.rows("sh600519", "raw")
        self.assertEqual(rows[0]["close"], 10.0)
        self.assertEqual(store.coverage("sh600519", "raw")["provider"], "baostock")
        self.assertEqual(store.coverage("sh600519", "qfq")["provider"], "baostock")
        health = {row["provider"]: row for row in store.summary()["health"]}
        self.assertEqual(health["tencent"]["last_error"], "HTTPStatusError")
        self.assertEqual(health["baostock"]["ok"], 1)
        store.close()


    async def test_us_symbols_backfill_through_yahoo_because_the_primary_feed_cannot_page(self):
        asked = []

        def upstream(request):
            asked.append(request.url.host)
            if "gtimg.cn" in request.url.host:
                return httpx.Response(200, json={"data": {"usAAPL": {"day": []}}})
            return httpx.Response(200, json={"chart": {"result": [{
                "timestamp": [1767225600],
                "indicators": {"quote": [{"open": [9.0], "high": [11.0], "low": [8.0], "close": [10.0]}],
                               "volume": [[1200]]}}]}})

        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            research = MarketResearch(client)
            store = WarehouseStore(":memory:")
            research.warehouse = store
            await WarehouseSync(research, store, lambda: {"AAPL"}, years=1).refresh("AAPL")
        rows = store.rows("AAPL", "raw")
        self.assertEqual(rows[0]["close"], 10.0)
        self.assertEqual(store.coverage("AAPL", "raw")["provider"], "yahoo")
        self.assertIn("query1.finance.yahoo.com", asked)
        store.close()


class SeriesDegradationTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        patcher = patch.dict("firewatch_data.BAR_CHANNELS", {"baostock": _silent_baostock})
        patcher.start()
        self.addCleanup(patcher.stop)

    async def test_every_channel_failing_falls_back_to_stored_bars(self):
        store = WarehouseStore(":memory:")
        store.upsert("sh600519", "qfq", bars([START, START + timedelta(days=1)]), "tencent")
        async with httpx.AsyncClient(transport=httpx.MockTransport(lambda request: httpx.Response(500))) as client:
            research = MarketResearch(client)
            research.warehouse = store
            with patch("firewatch_market.chain_for", return_value=[]):
                rows, basis, source, _ = await research.series("sh600519", "day", "qfq",
                                                               datetime(2026, 11, 27, 16, tzinfo=CN))
        self.assertEqual([row["time"] for row in rows], ["2026-11-20", "2026-11-21"])
        self.assertEqual(source, "warehouse")
        store.close()

    async def test_a_live_series_is_extended_with_older_stored_history(self):
        store = WarehouseStore(":memory:")
        store.upsert("sh600519", "qfq", bars([START]), "tencent")

        def upstream(request):
            return httpx.Response(200, json={"data": {"sh600519": {"qfqday": [
                ["2026-11-26", "9.0", "10.0", "11.0", "8.0", "300.0"]]}}})

        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            research = MarketResearch(client)
            research.warehouse = store
            rows, basis, source, _ = await research.series("sh600519", "day", "qfq",
                                                           datetime(2026, 11, 27, 16, tzinfo=CN))
        self.assertEqual([row["time"] for row in rows], ["2026-11-20", "2026-11-26"])
        self.assertIn("+warehouse", source)
        self.assertEqual(rows[-1]["volume"], 30000.0)
        store.close()


class RecomputeFactorsPitTests(unittest.TestCase):
    """recompute_factors derives exactly one factor per date, from that date's
    raw and qfq closes. The point-in-time property is pinned here: the factor
    at date d — and therefore the adjusted series at d — must not depend on
    anything that happens after d. A refactor to cumulative or vendor-vintage
    factors would break these tests."""

    def setUp(self):
        self.store = WarehouseStore(":memory:")
        self.sync = WarehouseSync(None, self.store, lambda: [])

    @staticmethod
    def rows_for(days, closes):
        return [dict(time=str(day), open=close, high=close, low=close,
                     close=close, volume=1000.0, amount=None)
                for day, close in zip(days, closes)]

    def test_factors_are_the_pointwise_raw_to_qfq_ratios(self):
        days = [START, START + timedelta(days=1), START + timedelta(days=2)]
        raws = [10.0, 11.0, 12.0]
        qfqs = [5.0, 6.0, 6.0]
        self.store.upsert("sh600519", "raw", self.rows_for(days, raws), "tencent")
        self.store.upsert("sh600519", "qfq", self.rows_for(days, qfqs), "tencent")
        self.sync.recompute_factors("sh600519")
        self.assertEqual(self.store.factors("sh600519"),
                         {str(d): q / r for d, r, q in zip(days, raws, qfqs)})

    def test_a_later_date_change_never_moves_an_earlier_factor(self):
        rng = random.Random(20261207)
        days = [START + timedelta(days=i) for i in range(12)]
        raws = [round(8 + rng.random() * 6, 2) for _ in days]
        qfqs = [round(r * (0.4 + rng.random() * 0.5), 2) for r in raws]
        self.store.upsert("sh600519", "raw", self.rows_for(days, raws), "tencent")
        self.store.upsert("sh600519", "qfq", self.rows_for(days, qfqs), "tencent")
        self.sync.recompute_factors("sh600519")
        before = dict(self.store.factors("sh600519"))
        cut = str(days[6])
        # a corporate action after the cut must not reach back before it
        new_qfqs = [q if str(d) < cut else round(q * 0.7, 2) for d, q in zip(days, qfqs)]
        self.store.upsert("sh600519", "qfq", self.rows_for(days, new_qfqs), "tencent")
        self.sync.recompute_factors("sh600519")
        after = self.store.factors("sh600519")
        self.assertEqual({k: v for k, v in before.items() if k < cut},
                         {k: v for k, v in after.items() if k < cut})
        self.assertNotEqual(after[cut], before[cut])

    def test_stamps_missing_one_side_or_with_nonpositive_raw_are_skipped(self):
        days = [START + timedelta(days=i) for i in range(4)]
        self.store.upsert("sh600519", "raw", self.rows_for(days[:3], [10.0, 0.0, 12.0]), "tencent")
        self.store.upsert("sh600519", "qfq", self.rows_for(days[1:], [5.0, 6.0, 7.0]), "tencent")
        self.sync.recompute_factors("sh600519")
        # day 0 has no qfq, day 1 raw close is 0, day 3 has no raw: only day 2 survives
        self.assertEqual(self.store.factors("sh600519"), {str(days[2]): 0.5})

    def test_non_cn_symbols_never_get_factors(self):
        days = [START]
        for symbol in ("AAPL", "0700.HK"):
            self.store.upsert(symbol, "raw", self.rows_for(days, [10.0]), "tencent")
            self.store.upsert(symbol, "qfq", self.rows_for(days, [5.0]), "tencent")
            self.sync.recompute_factors(symbol)
            self.assertEqual(self.store.factors(symbol), {})
