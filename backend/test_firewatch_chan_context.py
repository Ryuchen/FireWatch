import json
import os
import unittest
from unittest.mock import patch

import httpx
from fastapi.testclient import TestClient

from firewatch_chan_context import chart_context
from server import app


CONTEXT = {
    "symbol": "AAPL", "period": "day", "adjustment": "raw", "start": "2026-11-04", "end": "2026-11-12",
    "candle_count": 7, "last_close": 22,
    "layers": {
        "fractals": {"count": 1, "items": [{"time": "2026-11-05", "price": 19, "kind": "bottom"}]},
        "zones": {"count": 1, "items": [{"start": "2026-11-01", "end": "2026-11-10", "low": 20, "high": 21}]},
    },
}
ASK = {
    "type": "ask", "locale": "zh", "message": "复核当前缠论结构", "symbols": ["AAPL"], "chart_context": CONTEXT,
    "sources": {"quotes": False, "daily": False, "intraday": False},
}


class ChanContextTests(unittest.TestCase):
    def test_validates_scope_and_rejects_outside_or_malformed_records(self):
        self.assertEqual(chart_context(CONTEXT), CONTEXT)
        malformed = {"fractals": {"count": 1, "items": [{"time": "2026-11-03", "price": 20, "kind": "top"}]}}
        with self.assertRaises(ValueError):
            chart_context({**CONTEXT, "layers": malformed})
        with self.assertRaises(ValueError):
            chart_context({**CONTEXT, "last_close": float("nan")})
        with self.assertRaises(ValueError):
            chart_context({**CONTEXT, "layers": {"fractals": {"count": 2, "items": []}}})

    def test_research_runs_chart_only_snapshot_and_rejects_another_symbol(self):
        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}), \
                TestClient(app, base_url="http://localhost") as client:
            self.assertEqual(client.put("/api/model-settings", json={"provider": "rules"}).status_code, 200)
            with client.websocket_connect("/ws/chat") as socket:
                socket.send_json({**ASK, "symbols": ["MSFT"]})
                self.assertIn("与研究标的不一致", socket.receive_json()["error"])
                socket.send_json(ASK)
                parts = []
                while (frame := socket.receive_json())["type"] == "delta":
                    parts.append(frame["text"])
                self.assertEqual(frame["type"], "done", frame)
                report = "".join(parts)
                self.assertIn("AAPL · 日 K · 不复权", report)
                self.assertIn("窗口末根收盘 22 · 区间上方", report)
                self.assertNotIn("线段候选", report)

    def test_configured_model_gets_exact_checked_snapshot(self):
        inputs = []

        def wire(request):
            system, user = json.loads(request.content)["messages"]
            inputs.append((system["content"], json.loads(user["content"])))
            return httpx.Response(200, text='{"message":{"content":"结构复核"},"done":false}\n{"done":true}\n')

        def provider():
            return httpx.AsyncClient(transport=httpx.MockTransport(wire))

        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}), patch("firewatch_chat.model_client", provider), \
                TestClient(app, base_url="http://localhost") as client:
            self.assertEqual(client.put("/api/model-settings", json={"provider": "ollama", "base_url": "http://127.0.0.1:11434",
                                                                    "model": "fixture"}).status_code, 200)
            with client.websocket_connect("/ws/chat") as socket:
                socket.send_json(ASK)
                self.assertEqual(socket.receive_json()["text"], "结构复核")
                self.assertEqual(socket.receive_json()["type"], "done")
        self.assertEqual(len(inputs), 1)
        self.assertEqual(inputs[0][1]["chart_context"], CONTEXT)
        self.assertIn("keep any later market evidence separate", inputs[0][0])
