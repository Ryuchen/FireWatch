import json
import unittest
from uuid import uuid4

import httpx
from fastapi.testclient import TestClient

from firewatch_models import ModelConfig, apply_reasoning_effort, stream_model
from server import app


class ReasoningEffortTests(unittest.TestCase):
    def test_payload_mapping_per_provider(self):
        base = {"model": "test", "stream": True}
        openai = apply_reasoning_effort(dict(base), ModelConfig("openai", "https://api.openai.com/v1", "gpt-x"), "high")
        self.assertEqual(openai["reasoning"], {"effort": "high"})
        ollama = apply_reasoning_effort(dict(base), ModelConfig("ollama", "http://127.0.0.1:11434", "qwen"), "low")
        self.assertEqual(ollama["think"], "low")
        custom = apply_reasoning_effort(dict(base), ModelConfig("deepseek", "https://api.deepseek.com", "ds"), "medium")
        self.assertEqual(custom["reasoning_effort"], "medium")
        untouched = apply_reasoning_effort(dict(base), ModelConfig("ollama", "http://x", "qwen"), None)
        self.assertNotIn("think", untouched)
        with self.assertRaises(ValueError):
            apply_reasoning_effort(dict(base), ModelConfig("ollama", "http://x", "qwen"), "ultra")

    async def _collect(self, config, effort):
        seen = {}

        def handler(request):
            seen.update(json.loads(request.content.decode()))
            line = 'data: {"choices":[{"delta":{"content":"好"}}]}\n\ndata: [DONE]\n\n'
            return httpx.Response(200, content=line.encode(), headers={"content-type": "text/event-stream"})

        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            chunks = [chunk async for chunk in stream_model(client, config, "sys", "hi", reasoning_effort=effort)]
        return chunks, seen

    def test_stream_model_sends_reasoning_effort(self):
        import asyncio
        config = ModelConfig("custom", "https://example.invalid/v1", "model-a")
        chunks, seen = asyncio.run(self._collect(config, "high"))
        self.assertEqual(chunks, ["好"])
        self.assertEqual(seen.get("reasoning_effort"), "high")


class ResearchPortfolioStoreTests(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(app, base_url="http://localhost")
        self.client.__enter__()
        self.addCleanup(self.client.__exit__, None, None, None)

    def test_guest_and_user_owner_isolation_and_validation(self):
        account_id = "acct-" + uuid4().hex[:10]
        groups = [{"id": "g-1", "name": "核心自选", "stocks": [{"symbol": "600519", "name": "贵州茅台"}]}]
        put = self.client.put("/api/identity/portfolios", json={"account": account_id, "portfolios": groups})
        self.assertEqual(put.status_code, 200, put.text)
        saved = put.json()["portfolios"]
        self.assertEqual(saved[0]["name"], "核心自选")
        self.assertTrue(saved[0]["stocks"][0]["sector"] == "")

        fetched = self.client.get("/api/identity/portfolios", params={"account": account_id})
        self.assertEqual(fetched.json()["portfolios"], saved)

        user_client = TestClient(app, base_url="http://localhost")
        user_client.__enter__()
        self.addCleanup(user_client.__exit__, None, None, None)
        creds = {"username": "组合隔离" + uuid4().hex[:6], "password": "test-password-1", "broker": "隔离证券"}
        self.assertEqual(user_client.post("/api/identity/register", json=creds).status_code, 201)
        own_accounts = user_client.get("/api/identity/session").json()["accounts"]
        own_acct = own_accounts[0]["id"]
        other = user_client.get("/api/identity/portfolios", params={"account": account_id})
        self.assertEqual(other.json()["portfolios"], [])
        self.assertEqual(user_client.put("/api/identity/portfolios", json={"account": own_acct, "portfolios": groups}).status_code, 200)

        invalid = self.client.put("/api/identity/portfolios", json={"account": account_id, "portfolios": [
            {"id": "g-2", "name": "坏代码", "stocks": [{"symbol": "invalid!!"}]},
        ]})
        self.assertEqual(invalid.status_code, 422)
