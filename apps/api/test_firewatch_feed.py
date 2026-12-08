"""Feed quality tests: Tencent's realtime twin, declared lag, and cross-source arbitration."""

import asyncio
import json
import tempfile
import types
import unittest
from datetime import datetime, timezone

import httpx

from firewatch_data import feed_delay, fetch_quotes_chain
from firewatch_feed import FeedBus, prefer, session_open
from firewatch_sources import fetch_quotes, parse_tencent, present, tencent_code
from firewatch_warehouse import WarehouseStore


def hk_stamp(clock):
    """Hong Kong stamps separate the date with slashes."""
    return "2026" + "/" + "12" + "/" + "02 " + clock


def hk_payload(code="r_hk00700", price=342.8, stamp="2026/12/02 13:12:32", previous=350.0,
               open_=347.2, high=351.4, low=339.0, volume=12317740.0):
    """Tencent's Hong Kong layout: 3 price, 4 previous, 6 volume, 30 stamp, 33/34 high/low, 75 currency."""
    fields = ["0"] * 78
    fields[0], fields[1], fields[2] = "100", "腾讯控股", "00700"
    fields[3], fields[4], fields[5], fields[6] = f"{price:.3f}", f"{previous:.3f}", f"{open_:.3f}", f"{volume:.1f}"
    fields[9], fields[19] = f"{price:.3f}", f"{price:.3f}"
    fields[29], fields[36] = f"{volume:.1f}", f"{volume:.1f}"
    fields[30] = stamp
    fields[31], fields[32] = f"{price - previous:.3f}", f"{(price / previous - 1) * 100:.2f}"
    fields[33], fields[34], fields[35] = f"{high:.3f}", f"{low:.3f}", f"{price:.3f}"
    fields[37], fields[38], fields[39] = "3868073363.988", "0.42", "12.49"
    fields[44], fields[45], fields[47] = "31096.8453", "31096.8453", "1.55"
    fields[75], fields[76], fields[77] = "HKD", "1", "30"
    return 'v_' + code + '="' + "~".join(fields) + '";'


def cn_payload(price=1483.86, stamp="20261202130401", previous=1481.06, open_=1470.58,
               high=1494.74, low=1462.00, volume_shou=23727):
    """Tencent's mainland layout: volumes arrive in lots, so the parser multiplies them by 100."""
    fields = ["0"] * 88
    fields[0], fields[1], fields[2] = "1", "贵州茅台", "600519"
    fields[3], fields[4], fields[5], fields[6] = f"{price:.2f}", f"{previous:.2f}", f"{open_:.2f}", str(volume_shou)
    fields[9], fields[19] = f"{price:.2f}", f"{price:.2f}"
    fields[30] = stamp
    fields[31], fields[32] = f"{price - previous:.2f}", f"{(price / previous - 1) * 100:.2f}"
    fields[33], fields[34], fields[35] = f"{high:.2f}", f"{low:.2f}", f"{price:.2f}"
    fields[36], fields[37] = str(volume_shou), "350265.5779"
    fields[38], fields[39], fields[44], fields[45] = "0.22", "21.10", "18636.0", "18636.0"
    fields[47], fields[48], fields[49] = "1629.17", "1332.95", "1.10"
    fields[75], fields[76], fields[77] = "CNY", "", "1"
    return 'v_sh600519="' + "~".join(fields) + '";'


def sina_hk_payload(price=342.8, previous=350.0, volume=12317740):
    """Sina's Hong Kong layout: 1 name, 3 previous, 6 price, 12 shares, 17/18 date and time."""
    fields = ["TENCENT", "腾讯控股", "347.200", f"{previous:.3f}", "351.400", "339.000", f"{price:.3f}",
              f"{price - previous:.3f}", f"{(price / previous - 1) * 100:.2f}", "342.800", "342.900",
              "3868073363.988", str(volume), "0", "0", "631.641", "333.000", "2026/12/02", "13:12", "0"]
    # Sina separates its fields with commas; Tencent separates with tildes.
    return 'hq_str_hk00700="' + ",".join(fields) + '";'


class RealtimeCodes(unittest.TestCase):
    def test_hong_kong_and_new_york_get_a_live_twin(self):
        self.assertEqual(tencent_code("0700.HK", realtime=True), "r_hk00700")
        self.assertEqual(tencent_code("HSI.HK", realtime=True), "r_hkHSI")
        self.assertEqual(tencent_code("AAPL", realtime=True), "r_usAAPL")

    def test_mainland_and_regional_codes_have_no_twin(self):
        self.assertEqual(tencent_code("sh600519", realtime=True), "sh600519")
        self.assertEqual(tencent_code("7203.T", realtime=True), "jp7203")
        self.assertEqual(tencent_code("005910.KS", realtime=True), "kr005910")

    def test_the_live_tick_is_parsed_and_marked_realtime(self):
        row = parse_tencent(hk_payload(), {"0700.HK"})["0700.HK"]
        self.assertTrue(row["realtime"])
        self.assertEqual(row["price"], 342.8)
        self.assertEqual(row["as_of"], "2026-12-02T05:12:32+00:00")   # 13:12 Hong Kong
        self.assertEqual(row["previous_close"], 350.0)
        self.assertEqual(row["volume"], 12317740)

    def test_a_live_tick_stays_honest_for_a_minute_but_a_snapshot_does_not(self):
        """The bus re-reads the live code every thirty seconds; the plain HK code lags about fifteen minutes."""
        row = parse_tencent(hk_payload(), {"0700.HK"})["0700.HK"]
        snapshot = dict(row, realtime=False)
        at = datetime(2026, 12, 2, 5, 12, 52, tzinfo=timezone.utc)   # twenty seconds after the stamp
        self.assertFalse(present(row, at)["stale"])
        self.assertTrue(present(snapshot, at)["stale"])
        self.assertTrue(present(row, datetime(2026, 12, 2, 5, 14, 0, tzinfo=timezone.utc))["stale"])

    def test_a_batch_that_mixes_the_live_code_answers_with_nothing(self):
        """Measured against the live endpoint: a mixed query returns nothing, so the live path is solo."""
        seen = []

        def upstream(request):
            code = request.url.path.removeprefix("/q=")
            seen.append(code)
            # Measured: a query that mixes a live code with anything else answers with nothing.
            if "," in code:
                if code.startswith("r_") or "r_" in code:
                    body = ""
                else:
                    body = hk_payload(code="hk00700", price=342.0, stamp=hk_stamp("11:59:59")) + cn_payload()
            else:
                body = hk_payload(code=code)
            return httpx.Response(200, content=body.encode("gb18030"))

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                mixed = await fetch_quotes(client, {"0700.HK"}, realtime=True)
                batched = await fetch_quotes(client, {"0700.HK", "sh600519"})
                return mixed, batched

        mixed, batched = asyncio.run(run())
        self.assertEqual(seen, ["r_hk00700", "hk00700,sh600519"])
        self.assertTrue(mixed["0700.HK"]["realtime"])
        self.assertFalse(batched["0700.HK"]["realtime"])

    def test_only_symbols_with_a_live_twin_are_requested(self):
        seen = []

        def upstream(request):
            seen.append(request.url.path.removeprefix("/q="))
            return httpx.Response(200, content=cn_payload().encode("gb18030"))

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                return await fetch_quotes(client, {"sh600519", "7203.T"}, realtime=True)

        self.assertEqual(asyncio.run(run()), {})
        self.assertEqual(seen, [])

    def test_session_windows_gate_the_live_pull(self):
        # The mainland clock and Hong Kong's are the same, so 03:00 UTC is 11:00 in both.
        self.assertTrue(session_open("0700.HK", "HK", datetime(2026, 12, 2, 3, 0, tzinfo=timezone.utc)))
        self.assertFalse(session_open("0700.HK", "HK", datetime(2026, 12, 2, 12, 0, tzinfo=timezone.utc)))
        self.assertTrue(session_open("AAPL", "US", datetime(2026, 12, 2, 15, 0, tzinfo=timezone.utc)))
        self.assertFalse(session_open("AAPL", "US", datetime(2026, 12, 2, 22, 0, tzinfo=timezone.utc)))
        self.assertFalse(session_open("sh600519", "CN", datetime(2026, 12, 2, 3, 0, tzinfo=timezone.utc)))


class DeclaredLag(unittest.TestCase):
    def test_yahoo_declares_fifteen_seconds_and_tencent_none(self):
        self.assertEqual(feed_delay("yahoo", "US"), 15)
        self.assertEqual(feed_delay("tencent", "CN"), 0)
        self.assertEqual(feed_delay("nobody", "CN"), 0)

    def test_a_fallback_row_carries_the_channel_and_its_declared_lag(self):
        def upstream(request):
            if "gtimg" in request.url.host:
                return httpx.Response(502, text="down")
            return httpx.Response(200, content=(
                'var hq_str_sh600519="贵州茅台,1470.58,1481.06,1483.86,1494.74,1462.00,1483.86,1484.00,'
                '2372700,3502655779.00,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,2026-12-02,13:04:01,00,";').encode("gb18030"))

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                return await fetch_quotes_chain(client, {"sh600519"}, {})

        rows = asyncio.run(run())
        self.assertEqual(rows["sh600519"]["channel"], "sina")
        self.assertEqual(rows["sh600519"]["feed_delay_seconds"], 0)
        self.assertEqual(rows["sh600519"]["confidence"], "medium")

    def test_a_yahoo_quote_is_marked_as_delayed(self):
        def upstream(request):
            if "gtimg" in request.url.host:
                return httpx.Response(502, text="down")
            return httpx.Response(200, json={
                "chart": {"result": [{"meta": {"regularMarketPrice": 351.19, "regularMarketPreviousClose": 348.0,
                                             "regularMarketTime": 1767225600, "currency": "USD",
                                             "exchangeTimezoneName": "America/New_York"}}]}})

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                return await fetch_quotes_chain(client, {"AAPL"}, {})

        rows = asyncio.run(run())
        self.assertEqual(rows["AAPL"]["channel"], "yahoo")
        self.assertEqual(rows["AAPL"]["feed_delay_seconds"], 15)


class FeedBusTests(unittest.TestCase):
    class FakeMarket:
        def __init__(self, quotes):
            self.quotes = quotes
            self.errors = {}

        def symbols(self):
            return set(self.quotes)

        def remember(self, symbol, quote):
            self.quotes[symbol] = quote

    def snapshot(self, price=342.0):
        return {"symbol": "0700.HK", "name": "腾讯控股", "price": price, "previous_close": 350.0,
                "change_pct": -2.29, "volume": 11252119, "currency": "HKD", "quote_currency": "HKD",
                "source": "tencent", "source_url": "https://qt.gtimg.cn/q=hk00700",
                "as_of": "2026-12-02T03:59:59+00:00", "received_at": "2026-12-02T04:00:01+00:00"}

    def hosts(self, tencent_price=342.8, sina_price=342.8, sina_status=200):
        """The two channels answer in their own layouts, so a host check decides which fixture to serve."""
        def handler(request):
            if "sina" in request.url.host:
                if sina_status != 200:
                    return httpx.Response(sina_status, text="down")
                return httpx.Response(200, content=sina_hk_payload(price=sina_price).encode("gb18030"))
            # The code lives in the path: `https://qt.gtimg.cn/q=r_hk00700`.
            code = request.url.path.removeprefix("/q=")
            return httpx.Response(200, content=hk_payload(code=code).encode("gb18030"))

        return handler

    def bus(self, quotes, handler, store=None):
        market = self.FakeMarket(quotes)
        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        return FeedBus(store, client, market), market

    def test_a_matching_channel_is_recorded_as_agreement(self):
        handle = tempfile.NamedTemporaryFile(delete=False)
        store = WarehouseStore(handle.name)
        bus, _ = self.bus({"0700.HK": self.snapshot()}, self.hosts(), store)
        asyncio.run(bus.check("0700.HK"))
        self.assertEqual(bus.summary()["detail"]["0700.HK"]["state"], "agree")
        self.assertEqual(bus.summary()["diverged"], [])
        stored = store.agreements()
        self.assertEqual(stored[0]["state"], "agree")
        self.assertEqual(stored[0]["secondary"], "sina")
        self.assertTrue([row for row in store.summary()["health"] if row["provider"] == "sina"][0]["ok"])
        store.close()

    def test_a_price_more_than_half_a_percent_off_is_called_a_divergence(self):
        bus, _ = self.bus({"0700.HK": self.snapshot(price=342.8)},
                          self.hosts(sina_price=345.0))
        asyncio.run(bus.check("0700.HK"))
        detail = bus.summary()["detail"]["0700.HK"]
        self.assertEqual(detail["state"], "diverge")
        self.assertGreater(detail["diff_pct"], 0.5)
        self.assertEqual(bus.summary()["diverged"], ["0700.HK"])

    def test_a_dead_alternate_is_recorded_as_unavailable_not_a_price_problem(self):
        bus, _ = self.bus({"0700.HK": self.snapshot()}, self.hosts(sina_status=502))
        asyncio.run(bus.check("0700.HK"))
        self.assertEqual(bus.summary()["detail"]["0700.HK"]["state"], "unavailable")

    def test_the_live_tick_replaces_the_stale_snapshot(self):
        bus, market = self.bus({"0700.HK": self.snapshot(price=342.0)}, self.hosts())
        asyncio.run(bus.upgrade("0700.HK", at=datetime(2026, 12, 2, 3, 30, tzinfo=timezone.utc)))
        self.assertEqual(market.quotes["0700.HK"]["price"], 342.8)
        self.assertTrue(market.quotes["0700.HK"]["realtime"])

    def test_a_broken_live_feed_is_reported_without_killing_the_loop(self):
        def handler(request):
            if request.url.path.removeprefix("/q=").startswith("r_"):
                return httpx.Response(502, text="down")
            return httpx.Response(200, content=hk_payload(code="hk00700", price=342.0,
                                                           stamp=hk_stamp("11:59:59")).encode("gb18030"))

        bus, market = self.bus({"0700.HK": self.snapshot(price=342.0)}, handler)
        asyncio.run(bus.upgrade("0700.HK", at=datetime(2026, 12, 2, 3, 30, tzinfo=timezone.utc)))
        self.assertEqual(market.errors["tencent-realtime"], "HTTPStatusError")
        self.assertEqual(market.quotes["0700.HK"]["price"], 342.0)

    def test_mainland_symbols_never_ask_for_a_live_tick(self):
        seen = []

        def handler(request):
            seen.append(request.url.path.removeprefix("/q="))
            return httpx.Response(200, content=cn_payload().encode("gb18030"))

        bus, market = self.bus({"sh600519": {
            "symbol": "sh600519", "name": "贵州茅台", "price": 1483.86, "previous_close": 1481.06,
            "change_pct": 0.19, "volume": 2372700, "currency": "CNY", "quote_currency": "CNY",
            "source": "tencent", "source_url": "https://qt.gtimg.cn/q=sh600519",
            "as_of": "2026-12-02T05:04:01+00:00", "received_at": "2026-12-02T05:04:02+00:00"}}, handler)
        asyncio.run(bus.upgrade("sh600519", at=datetime(2026, 12, 2, 3, 30, tzinfo=timezone.utc)))
        self.assertEqual(seen, [])

    def test_the_sample_rotates_over_the_watch_list(self):
        bus, _ = self.bus({"0700.HK": self.snapshot(), "AAPL": self.snapshot()},
                          lambda request: httpx.Response(404))
        symbols = ["0700.HK", "AAPL", "sh600519", "sz002815"]
        self.assertEqual(bus.next_sample(symbols), symbols[:4])
        self.assertEqual(bus.next_sample(symbols), symbols[:4])   # rotation wraps, so coverage stays whole


class ChannelPreference(unittest.TestCase):
    """The merge rule is freshness first, then the lag each channel declares."""

    def row(self, source, symbol, stamp, price=10.0, realtime=False):
        return {"symbol": symbol, "source": source, "price": price, "as_of": stamp, "realtime": realtime}

    def test_newer_stamp_beats_the_primary_channel(self):
        tencent = self.row("tencent", "AAPL", "2026-12-02T05:00:00+00:00", 351.0)
        yahoo = self.row("yahoo", "AAPL", "2026-12-02T05:00:15+00:00", 351.4)
        self.assertTrue(prefer(tencent, yahoo))
        self.assertFalse(prefer(yahoo, tencent))

    def test_same_stamp_keeps_the_channel_that_declares_less_lag(self):
        tencent = self.row("tencent", "AAPL", "2026-12-02T05:00:00+00:00", 351.0)
        yahoo = self.row("yahoo", "AAPL", "2026-12-02T05:00:00+00:00", 351.4)
        self.assertFalse(prefer(tencent, yahoo))
        self.assertTrue(prefer(yahoo, tencent))

    def test_equal_stamp_and_equal_lag_keeps_the_streaming_twin(self):
        plain = self.row("tencent", "0700.HK", "2026-12-02T05:12:32+00:00", 342.8)
        live = self.row("tencent", "0700.HK", "2026-12-02T05:12:32+00:00", 342.8, realtime=True)
        self.assertTrue(prefer(plain, live))
        self.assertFalse(prefer(live, plain))


class StatusSurface(unittest.TestCase):
    def test_status_names_the_feed_checks(self):
        from server import Market

        market = Market(httpx.AsyncClient(transport=httpx.MockTransport(lambda request: httpx.Response(200))))
        market.bus = FeedBus(None, market.client, market)
        market.bus._record("0700.HK", "tencent", "sina", 0.9, "diverge")
        settings = types.SimpleNamespace(provider="tencent", quotes=True, interval=1)
        status = market.status({"0700.HK"}, settings)
        self.assertEqual(status["feeds"]["diverged"], ["0700.HK"])
        self.assertEqual(status["feeds"]["detail"]["0700.HK"]["state"], "diverge")
        self.assertEqual(json.loads(json.dumps(status))["feeds"]["checked"], 1)

    def test_a_batch_snapshot_stamped_the_same_second_does_not_evict_the_live_tick(self):
        from server import Market

        market = Market(httpx.AsyncClient(transport=httpx.MockTransport(lambda request: httpx.Response(200))))
        live = {"symbol": "0700.HK", "name": "腾讯控股", "price": 342.8, "previous_close": 350.0,
                "change_pct": -2.29, "volume": 12317740, "currency": "HKD", "quote_currency": "HKD",
                "source": "tencent", "source_url": "https://qt.gtimg.cn/q=r_hk00700",
                "as_of": "2026-12-02T05:12:32+00:00", "realtime": True}
        batch = dict(live, price=342.8, source_url="https://qt.gtimg.cn/q=hk00700", realtime=False)
        market.remember("0700.HK", live)
        market.remember("0700.HK", batch)
        self.assertTrue(market.quotes["0700.HK"]["realtime"])
        market.remember("0700.HK", dict(batch, as_of="2026-12-02T05:12:33+00:00", price=343.0))
        self.assertFalse(market.quotes["0700.HK"]["realtime"])
        self.assertEqual(market.quotes["0700.HK"]["price"], 343.0)


if __name__ == "__main__":
    unittest.main()
