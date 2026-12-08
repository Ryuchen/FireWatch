"""Transport resilience pins for the Eastmoney push2his RST pattern.

push2his answers roughly half of fresh connections with a bare RST (httpx.RemoteProtocolError
"Server disconnected without sending a response"); a warehouse refill burst turned that into 8474
recorded feed_health failures and a 502 on the company flow section. These tests pin the retry,
the header parity, and the breaker interaction so the behaviour survives future edits.
"""

import unittest
from datetime import date, datetime
from unittest.mock import patch
from zoneinfo import ZoneInfo

import httpx

import firewatch_chat
import firewatch_company
import firewatch_data
from firewatch_breaker import breaker_for, reset_breakers
from firewatch_company import CompanyResearch
from firewatch_data import call, eastmoney_bars, eastmoney_intraday

EM_ORIGIN = "https://push2his.eastmoney.com/api/qt/stock/fflow/daykline/get"
CUTOFF_DT = datetime(2026, 12, 4, 16, 0, tzinfo=ZoneInfo("Asia/Shanghai"))


class RSTClient:
    """Raises RemoteProtocolError for the first `rst` requests, then answers 200 with empty klines."""

    def __init__(self, rst=1):
        self.rst = rst
        self.calls = 0

    async def request(self, method, url, *, params=None, data=None, headers=None, timeout=None):
        self.calls += 1
        if self.calls <= self.rst:
            raise httpx.RemoteProtocolError("Server disconnected without sending a response.",
                                            request=httpx.Request(method, url))
        return httpx.Response(200, json={"data": {"klines": []}}, request=httpx.Request(method, url))

    async def get(self, url, *, params=None, headers=None):
        return await self.request("GET", url, params=params, headers=headers)


class CallRetryTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()
        gates = patch.object(firewatch_data, "GATES", {})
        gates.start()
        self.addCleanup(gates.stop)

    async def test_call_retries_protocol_error_once_and_keeps_the_breaker_closed(self):
        client = RSTClient(rst=1)
        response = await call(client, "eastmoney", EM_ORIGIN)
        self.assertEqual(client.calls, 2)
        self.assertEqual(response.status_code, 200)
        self.assertEqual(breaker_for("eastmoney").failures, 0)

    async def test_call_records_one_failure_when_the_retry_also_rsts(self):
        client = RSTClient(rst=2)
        with self.assertRaises(httpx.RemoteProtocolError):
            await call(client, "eastmoney", EM_ORIGIN)
        self.assertEqual(client.calls, 2)
        self.assertEqual(breaker_for("eastmoney").failures, 1)

    async def test_retry_delay_stays_short(self):
        self.assertLessEqual(firewatch_data.PROTOCOL_RETRY_DELAY, 1.0)


class ResearchGetRetryTests(unittest.IsolatedAsyncioTestCase):
    async def test_research_get_retries_protocol_error_once(self):
        research = firewatch_chat.Research()
        client = RSTClient(rst=1)
        value = await research._get(client, ("t",), EM_ORIGIN, {})
        self.assertEqual(client.calls, 2)
        self.assertEqual(value, {"data": {"klines": []}})


class FlowHeaderTests(unittest.IsolatedAsyncioTestCase):
    async def test_flow_sends_browser_referer_and_user_agent(self):
        captured = {}

        class FakeMarket:
            client = object()

            async def _get(self, client, tag, url, params, *, decoder=None, ttl=60, headers=None):
                captured.update(url=url, headers=headers)
                return {"data": {"code": "600519", "market": 1, "klines": []}}

        rows, currency = await CompanyResearch(FakeMarket()).flow("sh600519", date(2026, 12, 4))
        self.assertEqual(rows, [])
        self.assertEqual(currency, "CNY")
        self.assertEqual(captured["url"], firewatch_company.FLOW)
        headers = captured["headers"] or {}
        self.assertEqual(headers.get("Referer"), firewatch_data.EM_REFERER)
        self.assertEqual(headers.get("User-Agent"), firewatch_data.EM_UA)


class TencentHostTests(unittest.TestCase):
    def test_daily_url_uses_the_waf_surviving_web_host(self):
        """2026-12-07: bare ifzq.gtimg.cn fqkline/get answered with a Tencent WAF 501 block page
        (waf.tencent.com/501page.html) after a warehouse-refill burst; the web host serves the same
        qfqday/day payloads. mkline stays on the bare host — web.ifzq 301-redirects it."""
        from firewatch_sources import DAILY_URL, MINUTE_URL
        self.assertTrue(DAILY_URL.startswith("https://web.ifzq.gtimg.cn/"), DAILY_URL)
        self.assertTrue(MINUTE_URL.startswith("https://ifzq.gtimg.cn/"), MINUTE_URL)


class EastmoneyHeaderTests(unittest.IsolatedAsyncioTestCase):
    class _Captured(Exception):
        pass

    async def test_bars_and_intraday_send_the_browser_user_agent(self):
        captured = []

        async def fake_call(client, provider, url, params=None, **kwargs):
            captured.append(kwargs.get("headers"))
            raise self._Captured()

        with patch.object(firewatch_data, "call", fake_call):
            with self.assertRaises(self._Captured):
                await eastmoney_bars(None, "sh600519", "day", "raw", CUTOFF_DT, 30)
            with self.assertRaises(self._Captured):
                await eastmoney_intraday(None, "sh600519", CUTOFF_DT)
        self.assertEqual(len(captured), 2)
        for headers in captured:
            self.assertEqual(headers.get("User-Agent"), firewatch_data.EM_UA)
            self.assertEqual(headers.get("Referer"), firewatch_data.EM_REFERER)


if __name__ == "__main__":
    unittest.main()
