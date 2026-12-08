"""HTTP factory contract: canonical defaults, keyword overrides, research_client wiring."""

import os
import unittest
from unittest.mock import patch

import firewatch_http as http_factory


class HttpClientDefaultsTest(unittest.TestCase):
    def test_default_kwargs(self):
        with patch.object(http_factory.httpx, "AsyncClient") as mock:
            http_factory.http_client()
        kwargs = mock.call_args.kwargs
        self.assertEqual(kwargs["timeout"], 5.0)
        self.assertFalse(kwargs["follow_redirects"])
        self.assertFalse(kwargs["trust_env"])
        self.assertNotIn("proxy", kwargs)
        self.assertNotIn("headers", kwargs)

    def test_timeout_and_policy_override(self):
        with patch.object(http_factory.httpx, "AsyncClient") as mock:
            http_factory.http_client(timeout=6, trust_env=True)
        kwargs = mock.call_args.kwargs
        self.assertEqual(kwargs["timeout"], 6)
        self.assertTrue(kwargs["trust_env"])

    def test_proxy_passed_only_when_truthy(self):
        with patch.object(http_factory.httpx, "AsyncClient") as mock:
            http_factory.http_client(proxy="http://p:3128")
        self.assertEqual(mock.call_args.kwargs["proxy"], "http://p:3128")
        with patch.object(http_factory.httpx, "AsyncClient") as mock:
            http_factory.http_client(proxy=None)
        self.assertNotIn("proxy", mock.call_args.kwargs)

    def test_user_agent_and_headers_merge(self):
        with patch.object(http_factory.httpx, "AsyncClient") as mock:
            http_factory.http_client(user_agent=http_factory.FIREWATCH_USER_AGENT, headers={"X-Test": "1"})
        self.assertEqual(mock.call_args.kwargs["headers"], {"X-Test": "1", "User-Agent": http_factory.FIREWATCH_USER_AGENT})

class ResearchClientTest(unittest.TestCase):
    def test_uses_env_proxy_when_set(self):
        env = {"FIREWATCH_RESEARCH_PROXY": "http://p:3128"}
        with patch.dict(os.environ, env), patch.object(http_factory.httpx, "AsyncClient") as mock:
            http_factory.research_client()
        kwargs = mock.call_args.kwargs
        self.assertEqual(kwargs["timeout"], 5)
        self.assertEqual(kwargs["proxy"], "http://p:3128")
        self.assertFalse(kwargs["trust_env"])

    def test_no_proxy_by_default(self):
        with patch.dict(os.environ, {}, clear=True), patch.object(http_factory.httpx, "AsyncClient") as mock:
            http_factory.research_client()
        self.assertNotIn("proxy", mock.call_args.kwargs)


class RealClientSmokeTest(unittest.IsolatedAsyncioTestCase):
    async def test_construction_and_close(self):
        async with http_factory.http_client(timeout=2) as client:
            self.assertEqual(client.timeout.connect, 2.0)
            self.assertFalse(client.follow_redirects)


if __name__ == "__main__":
    unittest.main()
