import importlib.util
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from fastapi.testclient import TestClient
from firewatch_research_index import ReportIndex, decode
from server import app

spec = importlib.util.spec_from_file_location("collector", Path(__file__).resolve().parents[1] / "scripts/sync_research_index.py")
collector = importlib.util.module_from_spec(spec)
spec.loader.exec_module(collector)


class IndexTests(unittest.TestCase):
    def test_harvest_keeps_old_references_when_a_source_disappears(self):
        source = collector.SOURCES[0]
        data = b'<a href="/Insights/Research/Paper/Alpha">Alpha report</a><a href="https://example.com/product">Other</a>'
        rows = collector.parse(source, data)
        self.assertEqual(len(rows), 1)
        with TemporaryDirectory() as folder:
            index = Path(folder) / "reports.json"
            result = (source[0], rows, None)
            with patch.object(collector, "INDEX", index), patch.object(collector, "collect", return_value=result):
                self.assertEqual(collector.main(), 0)
            old = index.read_bytes()
            with patch.object(collector, "INDEX", index), patch.object(collector, "collect", return_value=(source[0], {}, "offline")):
                self.assertEqual(collector.main(), 1)
            self.assertEqual(index.read_bytes(), old)
            record = json.loads(old)["items"][0]
            self.assertIn(record["id"], decode(old))
            record["url"] = "https://example.com/unrelated"
            with self.assertRaises(ValueError):
                decode(json.dumps({"version": 1, "items": [record]}))

    def test_library_and_chat_use_the_same_offline_reference(self):
        with TestClient(app) as client:
            index = ReportIndex()
            index.next_check = float("inf")
            with patch.object(app.state, "report_index", index):
                page = client.get("/api/research-index", params={"q": "AQR", "limit": 1}).json()
                self.assertEqual(page["source"], "bundled")
                first = page["items"][0]
                self.assertNotEqual(first["id"], client.get("/api/research-index?q=AQR&offset=1").json()["items"][0]["id"])
                resolved = client.post("/api/research-index/resolve", json=[first["id"], first["url"], "unknown"]).json()
                citation = {key: first[key] for key in ("id", "url", "title", "institution")}
                self.assertEqual(resolved, [citation])
                with client.websocket_connect("/ws/chat") as ws:
                    for message in ("/reports AQR", f"《{first['title']}》[[report:{first['id']}]]"):
                        ws.send_json({"id": "ref", "type": "ask", "message": message, "symbols": [], "events": True,
                                      "sources": {"quotes": False, "daily": False, "intraday": False}})
                        text = ""
                        citations = []
                        while True:
                            frame = ws.receive_json()
                            self.assertNotEqual(frame["type"], "error", frame)
                            citations.extend(frame.get("report_citations", []))
                            text += frame.get("text", "")
                            if frame["type"] == "done":
                                break
                        self.assertIn(first["url"], text)
                        self.assertIn(citation, citations)
                    ws.send_json({"type": "ask", "message": "[[report:000000000000000000000000]]", "symbols": []})
                    self.assertEqual(ws.receive_json()["type"], "error")
