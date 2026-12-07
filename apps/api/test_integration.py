import os
import asyncio
import httpx
from threading import Event
import unittest
from unittest.mock import patch
from fastapi.testclient import TestClient
from server import app
from firewatch_chat import symbol_cn
from firewatch_universe import scope, sector_catalog

class IntegrationTests(unittest.TestCase):
    def test_health_and_reject_foreign_origin(self):
        with TestClient(app) as c:
            self.assertTrue(c.get("/health").json()["ok"])
            self.assertEqual(c.get("/health").json()["interval_seconds"], 1)
            from starlette.websockets import WebSocketDisconnect
            with self.assertRaises(WebSocketDisconnect):
                with c.websocket_connect("/ws/ticks",headers={"Origin":"https://example.invalid"}):
                    pass

    def test_chat_requires_a_configured_model(self):
        async def fake(self, client, symbols, sources):
            return [{"symbol": s, "quote": {"name": "崇达技术", "price":16.79, "as_of":"2026-11-27", "source":"tencent",
                                            "stale":True}} for s in symbols]
        with patch.dict(os.environ,{"OPENAI_API_KEY":""}), patch("firewatch_chat.Research.evidence",fake):
            with TestClient(app) as c, c.websocket_connect("/ws/chat") as ws:
                ws.send_json({"type":"ask","id":"x","message":"分析崇达 002815","symbols":["sz002815"],"locale":"zh"})
                frame = ws.receive_json()
                self.assertEqual(frame["type"], "error")
                self.assertEqual(frame["code"], "model_unavailable")
                self.assertIn("当前模型不可用", frame["error"])
                self.assertIn("设置", frame["error"])
                ws.send_json({"type":"x","id":"bad"})
                self.assertEqual(ws.receive_json()["type"],"error")

    def test_real_analytics_shape_and_named_scope(self):
        s, label = scope("分析一下崇达技术 002815", ["sh603228"], symbol_cn,"zh")
        self.assertEqual(s, ["sz002815"])
        self.assertEqual(label, "指定标的")
        self.assertIn("非全市场",scope("筛选 PCB 板块", [], symbol_cn,"zh")[1])

    def test_english_is_default(self):
        self.assertEqual(scope("Analyze Suntak", ["sh600839"], symbol_cn)[0], ["sz002815"])
        self.assertEqual(scope("Analyze WUS Printed Circuit", [], symbol_cn)[0], ["sz002463"])
        self.assertEqual(scope("比较 AAPL 和 700.HK", [], symbol_cn, "zh")[0], ["AAPL", "0700.HK"])
        self.assertEqual(scope("Screen the PCB sector", [], symbol_cn)[1], "PCB sample (not market-wide)")
        with TestClient(app) as c, c.websocket_connect("/ws/chat") as ws:
            ws.send_json({"type":"wrong","id":"en"})
            self.assertIn("Invalid request", ws.receive_json()["error"])

    def test_sector_catalog_and_aligned_screen(self):
        async def fake(self, client, symbols, sources):
            # The older entry would lead on volume if dates were mixed.
            return [
                {"symbol": symbol, "daily_date": "2026-11-26" if i == 0 else "2026-11-27",
                 "breakout": {"latest": {"relative_volume": 10 - i,
                                         "volume_confirmed": i == 1}}}
                for i, symbol in enumerate(symbols)
            ]

        with TestClient(app) as client, patch("firewatch_chat.Research.evidence", fake):
            pcb = [row["symbol"] for row in sector_catalog()["PCB"]]
            with client.websocket_connect("/ws/chat") as ws:
                ws.send_json({"type": "screen", "id": "sector", "sector": "PCB",
                              "symbols": ["AAPL"]})
                result = ws.receive_json()
                self.assertEqual(result["type"], "screen")
                self.assertEqual(result["date"], "2026-11-27")
                self.assertEqual([row["symbol"] for row in result["rows"]], pcb[1:])
                self.assertTrue(result["rows"][0]["volume_confirmed"])
                ws.send_json({"type": "screen", "id": "bad", "sector": "UNKNOWN"})
                self.assertEqual(ws.receive_json()["type"], "error")

    def test_research_events_describe_selected_channels_and_scope(self):
        async def fake(self, client, symbols, sources):
            self_test.assertEqual(symbols, ["0700.HK"])
            self_test.assertFalse(sources.daily)
            self_test.assertFalse(sources.intraday)
            return [{"symbol": "0700.HK", "quote": {
                "name": "腾讯控股", "price": 352, "currency": "HKD",
                "as_of": "2026-11-27T08:09:04+00:00", "source": "tencent",
                "source_url": "https://qt.gtimg.cn/q=hk00700",
            }}]

        def wire(request):
            self_test.assertEqual(request.url.path, "/v1/responses")
            return httpx.Response(200, text='data: {"type":"response.output_text.delta","delta":"研究正文"}\n\n'
                                             'data: {"type":"response.completed"}\n\n')

        self_test = self
        with patch.dict(os.environ, {"OPENAI_API_KEY": "test-key", "OPENAI_MODEL": "fixture"}), \
                patch("firewatch_chat.model_client", lambda: httpx.AsyncClient(
                    transport=httpx.MockTransport(wire))), \
                patch("firewatch_chat.Research.evidence", fake):
            with TestClient(app) as client, client.websocket_connect("/ws/chat") as ws:
                ws.send_json({"type": "ask", "id": "research", "message": "分析 0700.HK",
                              "locale": "zh", "events": True, "symbols": ["AAPL"],
                              "sources": {"daily": False, "intraday": False}})
                first = ws.receive_json()
                self.assertEqual(first["stage"], "observing")
                self.assertEqual(first["channels"], ["quotes"])
                evidence = ws.receive_json()
                self.assertEqual(evidence["records"][0]["provider"], "tencent")
                self.assertEqual(len(evidence["records"]), 1)
                stage = ws.receive_json()
                self.assertEqual(stage["mode"], "model")
                self.assertEqual(stage["model"], {"provider": "openai", "id": "fixture"})
                text = []
                while (frame := ws.receive_json())["type"] == "delta":
                    text.append(frame["text"])
                self.assertEqual(frame["type"], "done")
                self.assertEqual("".join(text), "研究正文")

    def test_disconnect_cancels_inflight_evidence(self):
        started, cancelled = Event(), Event()

        async def blocked(self, client, symbols, sources):
            started.set()
            try:
                await asyncio.sleep(60)
            finally:
                cancelled.set()

        with patch.dict(os.environ, {"OPENAI_API_KEY": "test-key", "OPENAI_MODEL": "fixture"}), \
                patch("firewatch_chat.Research.evidence", blocked), TestClient(app) as client:
            with client.websocket_connect("/ws/chat") as ws:
                ws.send_json({"type": "ask", "id": "cancel", "message": "分析崇达", "events": True})
                self.assertEqual(ws.receive_json()["stage"], "observing")
                self.assertTrue(started.wait(2))
                ws.close()
                self.assertTrue(cancelled.wait(2))
