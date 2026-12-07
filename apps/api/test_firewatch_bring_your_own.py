import json
import os
import unittest
from unittest.mock import patch

import httpx
from fastapi.testclient import TestClient

from server import app


class BringYourOwnTests(unittest.TestCase):
    def test_broke_export_and_import_roundtrip_without_saving_or_exporting_keys(self):
        secret = "test-destination-only-key"
        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}), TestClient(app, base_url="http://localhost") as client:
            initial = client.get("/api/agent/prompt").json()
            prompt = initial["prompt"]
            prompt["role"]["identity"] = "用用户的研究方法核查证据。"
            self.assertEqual(client.put("/api/model-settings", json={"provider": "custom", "base_url": "https://example.invalid/v1",
                                                                   "model": "fixture", "api_key": secret}).status_code, 200)
            resp = client.put("/api/agent/prompt",
                              json={"revision": initial["revision"], "name": "我的研究 Agent", "prompt": prompt})
            saved = resp.json()
            self.assertEqual(saved["name"], "我的研究 Agent")
            for path in ("/api/agent/Agent.json", "/api/agent/Agent.md"):
                artifact = client.get(path)
                self.assertEqual(artifact.status_code, 200)
                self.assertNotIn(secret, artifact.text)
                preview = client.post("/api/agent/prompt/import", json={"document": artifact.text})
                self.assertEqual(preview.json(), {"name": saved["name"], "prompt": prompt})
                self.assertEqual(client.get("/api/agent/prompt").json()["revision"], saved["revision"])
            imported = client.get("/api/agent/Agent.json").json()
            imported["api_key"] = secret
            self.assertEqual(client.post("/api/agent/prompt/import", json={"document": json.dumps(imported)}).status_code, 422)

    def test_selected_report_reaches_only_configured_endpoint_and_records_agent(self):
        delivered = []

        def inbound(request):
            payload = json.loads(request.content)
            delivered.append((request.url.host, request.headers["Authorization"], payload))
            return httpx.Response(200, text='data: {"choices":[{"delta":{"content":"报告复核"}}]}\n\ndata: [DONE]\n')

        def provider():
            return httpx.AsyncClient(transport=httpx.MockTransport(inbound))

        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}), patch("firewatch_chat.model_client", provider), \
                TestClient(app, base_url="http://localhost") as client:
            self.assertEqual(client.put("/api/model-settings", json={"provider": "custom", "base_url": "https://example.invalid/v1",
                                                                   "model": "fixture", "api_key": "fixture-key"}).status_code, 200)
            agent = client.get("/api/agent/prompt").json()
            saved = client.put("/api/agent/prompt", json={"revision": agent["revision"], "name": "证据审阅",
                                                         "prompt": agent["prompt"]}).json()
            runtime = client.get("/api/agent/runtime")
            self.assertEqual(runtime.status_code, 200)
            self.assertNotIn("fixture-key", runtime.text)
            route = runtime.json()["route"]
            self.assertEqual(route, {"provider": "custom", "model": "fixture", "base_url": "https://example.invalid/v1",
                                     "agent_revision": saved["revision"]})
            context = {"kind": "report", "title": "试验报告", "text": "待核验两个已公开市场观察。", "symbols": []}
            request = {"type": "ask", "message": "复核报告", "symbols": [], "events": True, "page_context": context,
                       "expected_runtime": route}
            with client.websocket_connect("/ws/chat") as socket:
                socket.send_json({**request, "symbols": ["AAPL"]})
                self.assertEqual(socket.receive_json()["type"], "error")
                socket.send_json({**request, "expected_runtime": {**route, "agent_revision": agent["revision"]}})
                self.assertEqual(socket.receive_json()["code"], "runtime_changed")
                socket.send_json(request)
                frames = []
                while (item := socket.receive_json())["type"] not in {"done", "error"}:
                    frames.append(item)
                self.assertEqual(item["type"], "done", item)
                self.assertIn({"name": "证据审阅", "revision": saved["revision"]}, [frame.get("agent") for frame in frames])
        self.assertEqual(len(delivered), 1)
        host, auth, payload = delivered[0]
        self.assertEqual((host, auth), ("example.invalid", "Bearer fixture-key"))
        self.assertNotIn("fixture-key", json.dumps(payload))
        self.assertEqual(json.loads(payload["messages"][-1]["content"])["page_context"], context)

    def test_ranked_review_delivers_all_ten_pairs_in_order_with_point_in_time_financials(self):
        symbols = [f"sh60000{i}" for i in reversed(range(10))]
        rows = [{"symbol": symbol, "date": "2026-11-27", "summary": f"收盘 {i + 10}"}
                for i, symbol in enumerate(symbols)]
        context = {"kind": "ranked", "title": "筛选结果", "text": "按量比排序", "symbols": symbols, "rows": rows}
        received = []

        def inbound(request):
            received.append(json.loads(json.loads(request.content)["messages"][-1]["content"]))
            return httpx.Response(200, text='data: {"choices":[{"delta":{"content":"复核完成"}}]}\n\ndata: [DONE]\n')

        async def filings(symbol, cutoff):
            self.assertEqual(cutoff.isoformat(), "2026-11-27")
            if symbol == symbols[2]:
                raise ValueError("missing provider response")
            return [{"date": "2026-09-30", "published": day, "profit_yoy": pct, "kind": "三季报"}
                    for day, pct in [("2026-11-28", 99), ("2026-10-30", int(symbol[-1]))]]

        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}), TestClient(app, base_url="http://localhost") as client, \
                patch.object(app.state.market_research.company, "financials", filings), \
                patch("firewatch_chat.model_client", lambda: httpx.AsyncClient(transport=httpx.MockTransport(inbound))):
            client.put("/api/model-settings", json={"provider": "custom", "base_url": "https://example.invalid/v1",
                                                    "model": "fixture", "api_key": "fixture"})
            with client.websocket_connect("/ws/chat") as socket:
                request = {"type": "ask", "message": "复核", "symbols": symbols, "events": True, "page_context": context}
                socket.send_json({**request, "page_context": {**context, "rows": rows[::-1]}})
                self.assertEqual(socket.receive_json()["type"], "error")
                socket.send_json(request)
                while (frame := socket.receive_json())["type"] not in {"error", "done"}:
                    pass
                self.assertEqual(frame["type"], "done", frame)
        self.assertEqual(len(received), 1)
        evidence = received[0]["evidence"]
        items = [dict(zip(evidence["columns"], row, strict=True)) for row in evidence["rows"]]
        self.assertEqual([(r["顺序"], r["代码"], r["行情摘要"]) for r in items],
                         [(i, r["symbol"], r["summary"]) for i, r in enumerate(rows, 1)])
        self.assertIsNone(items[2]["报告期"])
        self.assertEqual([r["净利润同比(%)"] for r in items if r["报告期"]],
                         [int(symbol[-1]) for symbol in symbols if symbol != symbols[2]])

    def test_station_rejects_changed_endpoint_before_building_report(self):
        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}), patch("firewatch_station.build_brief") as build, \
                TestClient(app, base_url="http://localhost") as client:
            initial = {"provider": "custom", "base_url": "https://first.example.invalid/v1", "model": "fixture"}
            self.assertEqual(client.put("/api/model-settings", json=initial).status_code, 200)
            route = client.get("/api/agent/runtime").json()["route"]
            replacement = {**initial, "base_url": "https://second.example.invalid/v1"}
            self.assertEqual(client.put("/api/model-settings", json=replacement).status_code, 200)
            response = client.post("/api/station/briefs?account=default",
                                   headers={"X-FireWatch-Client": "8cb3cba4-da8f-43e9-88c2-32e965bf604e"},
                                   json={"kind": "pre", "model": True, "daily": False, "expected_runtime": route})
            self.assertEqual(response.status_code, 409)
            build.assert_not_called()

    def test_page_context_requires_a_configured_model(self):
        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:", "OPENAI_API_KEY": "", "OPENAI_MODEL": ""}), \
                TestClient(app, base_url="http://localhost") as client:
            with client.websocket_connect("/ws/chat") as socket:
                socket.send_json({"type": "ask", "locale": "zh", "message": "复核选中的报告", "symbols": [],
                                  "page_context": {"kind": "report", "title": "账户报告", "text": "复核来源", "symbols": []}})
                frame = socket.receive_json()
                self.assertEqual(frame["type"], "error")
                self.assertEqual(frame["code"], "model_unavailable")
                self.assertIn("请在设置中配置大模型 API", frame["error"])
