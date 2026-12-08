"""Integration tests: the breaker hooks inside firewatch_data.call(), fetch_quotes_chain
and Research._get (firewatch_chat, host-keyed via breaker_key_for_url)."""

import asyncio
import unittest
from unittest.mock import patch

import httpx

import firewatch_data
from firewatch_breaker import CircuitOpenError, breaker_for, reset_breakers
from firewatch_chat import Research

URL = "https://push2.eastmoney.com/api/qt/ulist.np/get"


class FailingClient:
    """Counts requests and always fails like a dropped connection."""

    def __init__(self):
        self.calls = 0

    async def request(self, method, url, params=None, data=None, headers=None, timeout=None):
        self.calls += 1
        raise httpx.ConnectError("connection dropped")


class OkClient:
    def __init__(self):
        self.calls = 0

    async def request(self, method, url, params=None, data=None, headers=None, timeout=None):
        self.calls += 1
        return httpx.Response(200, request=httpx.Request(method, url))


class CallHookTests(unittest.TestCase):
    def setUp(self):
        reset_breakers()
        self.breaker = breaker_for("eastmoney")
        # the rate gate would sleep between calls; these tests own the timing
        patcher = patch.object(firewatch_data, "GATES", {})
        patcher.start()
        self.addCleanup(patcher.stop)

    def tearDown(self):
        reset_breakers()

    def test_call_opens_circuit_after_threshold_and_stops_hammering(self):
        client = FailingClient()
        for _ in range(3):
            with self.assertRaises(httpx.ConnectError):
                asyncio.run(firewatch_data.call(client, "eastmoney", URL))
        self.assertTrue(self.breaker.is_open())
        self.assertEqual(client.calls, 3)
        with self.assertRaises(CircuitOpenError):
            asyncio.run(firewatch_data.call(client, "eastmoney", URL))
        self.assertEqual(client.calls, 3)  # circuit open: zero extra network calls

    def test_probe_success_closes_circuit(self):
        self.breaker.cooldown_seconds = 0.0  # immediately probe-able again
        client = FailingClient()
        for _ in range(3):
            with self.assertRaises(httpx.ConnectError):
                asyncio.run(firewatch_data.call(client, "eastmoney", URL))
        self.assertTrue(self.breaker.opened)
        asyncio.run(firewatch_data.call(OkClient(), "eastmoney", URL))  # the probe succeeds
        self.assertFalse(self.breaker.opened)
        self.assertEqual(self.breaker.failures, 0)

    def test_streak_reset_via_call(self):
        client = FailingClient()
        ok = OkClient()
        for _ in range(2):
            with self.assertRaises(httpx.ConnectError):
                asyncio.run(firewatch_data.call(client, "eastmoney", URL))
        asyncio.run(firewatch_data.call(ok, "eastmoney", URL))
        for _ in range(2):
            with self.assertRaises(httpx.ConnectError):
                asyncio.run(firewatch_data.call(client, "eastmoney", URL))
        self.assertFalse(self.breaker.opened)  # 2+2 never reaches the threshold of 3
        self.assertEqual(client.calls, 4)


class ChainHookTests(unittest.TestCase):
    def setUp(self):
        reset_breakers()
        patcher = patch.object(firewatch_data, "GATES", {})
        patcher.start()
        self.addCleanup(patcher.stop)

    def tearDown(self):
        reset_breakers()

    def test_chain_report_shows_circuit_open_and_skips_network(self):
        client = FailingClient()

        async def failing(client_, symbols):
            # a channel fetcher routed through the shared HTTP entry, like eastmoney_quotes is
            return await firewatch_data.call(client_, "eastmoney", URL)

        report = {}
        with patch.object(firewatch_data, "QUOTE_CHANNELS", {"eastmoney": failing}):
            for _ in range(3):
                out = asyncio.run(firewatch_data.fetch_quotes_chain(client, ["sh600519"], report))
                self.assertEqual(out, {})
            self.assertEqual(report["eastmoney"], "ConnectError")
            self.assertEqual(client.calls, 3)
            out = asyncio.run(firewatch_data.fetch_quotes_chain(client, ["sh600519"], report))
            self.assertEqual(out, {})
            self.assertEqual(client.calls, 3)  # round 4: circuit open, no network call
            self.assertEqual(report["eastmoney"], "CircuitOpenError")


class GetHookTests(unittest.TestCase):
    """Research._get keys circuits per host: WAF blocks and resets land per host,
    and a fresh cache must keep serving while a circuit is open."""

    def setUp(self):
        reset_breakers()

    def tearDown(self):
        reset_breakers()

    def test_open_breaker_skips_the_network_and_raises_a_value_error(self):
        research = Research()
        calls = []

        def handler(request):
            calls.append(request.url.host)
            raise httpx.ConnectError("connection dropped")

        async def run():
            outcomes = []
            async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
                for _ in range(4):
                    try:
                        await research._get(client, ("daily", "sh600519"),
                                            "https://web.ifzq.gtimg.cn/appstock/app/fqkline/get", {})
                    except Exception as exc:
                        outcomes.append(type(exc).__name__)
            return outcomes

        outcomes = asyncio.run(run())
        self.assertEqual(outcomes, ["ConnectError", "ConnectError", "ConnectError", "CircuitOpenError"])
        self.assertEqual(calls, ["web.ifzq.gtimg.cn"] * 3)

    def test_hosts_get_independent_breakers(self):
        research = Research()

        def handler(request):
            if request.url.host == "push2his.eastmoney.com":
                raise httpx.ConnectError("connection reset")
            return httpx.Response(200, json={"ok": request.url.host})

        async def run():
            outcomes = {}
            async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
                for _ in range(3):
                    try:
                        await research._get(client, ("flow", "sh600519"),
                                            "https://push2his.eastmoney.com/fflow/daykline/get", {})
                    except httpx.ConnectError:
                        outcomes["flow"] = "ConnectError"
                outcomes["profile"] = await research._get(
                    client, ("profile", "600519.SH"),
                    "https://emweb.securities.eastmoney.com/PageAjax", {})
                try:
                    await research._get(client, ("flow2", "sh600519"),
                                        "https://push2his.eastmoney.com/fflow/daykline/get", {})
                except CircuitOpenError:
                    outcomes["flow_again"] = "CircuitOpenError"
            return outcomes

        out = asyncio.run(run())
        self.assertEqual(out["flow"], "ConnectError")
        self.assertEqual(out["profile"], {"ok": "emweb.securities.eastmoney.com"})
        self.assertEqual(out["flow_again"], "CircuitOpenError")

    def test_two_failures_then_success_leave_the_circuit_closed(self):
        research = Research()
        state = {"n": 0}

        def handler(request):
            state["n"] += 1
            if state["n"] <= 2:
                raise httpx.ConnectError("connection reset")
            return httpx.Response(200, json={"ok": True})

        async def run():
            outcomes = []
            async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
                for _ in range(3):
                    try:
                        await research._get(client, ("suggest", "600519"),
                                            "https://searchapi.eastmoney.com/suggest/get", {})
                        outcomes.append("ok")
                    except httpx.ConnectError:
                        outcomes.append("ConnectError")
            return outcomes

        self.assertEqual(asyncio.run(run()), ["ConnectError", "ConnectError", "ok"])
        self.assertEqual(breaker_for("searchapi.eastmoney.com").failures, 0)

    def test_fresh_cache_serves_while_the_breaker_is_open(self):
        research = Research()

        def handler(request):
            return httpx.Response(200, json={"ok": True})

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
                url = "https://datacenter.eastmoney.com/securities/api/data/v1/get"
                first = await research._get(client, ("series", "600519"), url, {}, ttl=60)
                breaker = breaker_for("datacenter.eastmoney.com")
                for _ in range(3):
                    breaker.record_failure()
                self.assertTrue(breaker.is_open())
                second = await research._get(client, ("series", "600519"), url, {}, ttl=60)
                return first, second

        first, second = asyncio.run(run())
        self.assertEqual(first, {"ok": True})
        self.assertEqual(second, first)  # cache hit serves without touching the network


if __name__ == "__main__":
    unittest.main()
