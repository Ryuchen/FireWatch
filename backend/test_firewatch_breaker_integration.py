"""Integration tests: the breaker hook inside firewatch_data.call() and fetch_quotes_chain.

firewatch_data.py is an untracked in-flight module, so these tests ride along with its
commit (same pattern as the deferred table-sort properties from round 2).
"""

import asyncio
import unittest
from unittest.mock import patch

import httpx

import firewatch_data
from firewatch_breaker import CircuitOpenError, breaker_for, reset_breakers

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


if __name__ == "__main__":
    unittest.main()