import asyncio
import contextlib
import importlib.util
import io
import json
import os
import time
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import httpx
from fastapi.testclient import TestClient
from firewatch_research_index import BUNDLE, ReportIndex, decode
from server import app

spec = importlib.util.spec_from_file_location("collector", Path(__file__).resolve().parents[2] / "scripts/sync_research_index.py")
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
            # main() logs one line per source (scripts/sync_research_index.py:103,107); the mocked
            # collect returns the same name for all 6 SOURCES, so ~12 stray lines would otherwise
            # leak into the suite output and confuse whoever reads the baseline. The test owns it.
            quiet = io.StringIO()
            with patch.object(collector, "INDEX", index), patch.object(collector, "collect", return_value=result), \
                    contextlib.redirect_stdout(quiet), contextlib.redirect_stderr(quiet):
                self.assertEqual(collector.main(), 0)
            old = index.read_bytes()
            with patch.object(collector, "INDEX", index), patch.object(collector, "collect", return_value=(source[0], {}, "offline")), \
                    contextlib.redirect_stdout(quiet), contextlib.redirect_stderr(quiet):
                self.assertEqual(collector.main(), 1)
            self.assertEqual(index.read_bytes(), old)
            record = json.loads(old)["items"][0]
            self.assertIn(record["id"], decode(old))
            record["url"] = "https://example.com/unrelated"
            with self.assertRaises(ValueError):
                decode(json.dumps({"version": 1, "items": [record]}))

    def test_library_and_chat_use_the_same_offline_reference(self):
        def wire(request):
            return httpx.Response(200, text='data: {"type":"response.output_text.delta","delta":"模型复核"}\n\n'
                                             'data: {"type":"response.completed"}\n\n')

        with patch.dict(os.environ, {"OPENAI_API_KEY": "test-key", "OPENAI_MODEL": "fixture"}), \
                patch("firewatch_chat.model_client", lambda: httpx.AsyncClient(transport=httpx.MockTransport(wire))), \
                TestClient(app) as client:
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

    def test_search_endpoint_bounds_pagination(self):
        with TestClient(app) as client:
            index = ReportIndex()
            index.next_check = float("inf")
            with patch.object(app.state, "report_index", index):
                self.assertEqual(client.get("/api/research-index", params={"limit": 51}).status_code, 422)
                self.assertEqual(client.get("/api/research-index", params={"limit": 0}).status_code, 422)
                self.assertEqual(client.get("/api/research-index", params={"offset": -1}).status_code, 422)
                self.assertEqual(client.get("/api/research-index", params={"limit": 50, "offset": 90}).status_code, 200)

    def test_references_cap_at_eight_and_reject_unknown_ids(self):
        index = ReportIndex()
        index.next_check = float("inf")
        ids = [row["id"] for row in list(index.items.values())[:9]]
        self.assertEqual(len(ids), 9)
        nine = " ".join(f"[[report:{key}]]" for key in ids)
        with self.assertRaises(ValueError):
            asyncio.run(index.references(nine))
        eight = " ".join(f"[[report:{key}]]" for key in ids[:8])
        self.assertEqual(len(asyncio.run(index.references(eight))), 8)
        with self.assertRaises(ValueError):
            asyncio.run(index.references("[[report:000000000000000000000000]]"))


class _FakeStream:
    def __init__(self, data):
        self._data = data

    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc):
        return False

    def raise_for_status(self):
        pass

    async def aiter_bytes(self):
        for start in range(0, len(self._data), 8192):
            yield self._data[start:start + 8192]


def fake_httpx_module(counter):
    """Stand-in for firewatch_research_index.httpx serving the real bundle over a counted stream."""
    class _Client:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *exc):
            return False

        def stream(self, method, url):
            counter.append(url)
            return _FakeStream(BUNDLE.read_bytes())

    return SimpleNamespace(AsyncClient=_Client, HTTPError=httpx.HTTPError)


class PrewarmTests(unittest.TestCase):
    def test_memory_mode_skips_index_prewarm(self):
        counter = []
        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}), \
                patch("firewatch_research_index.httpx", fake_httpx_module(counter)), TestClient(app) as client:
            time.sleep(0.2)  # an erroneously spawned prewarm task would flip the source within ms
            index = client.app.state.report_index
            self.assertEqual(index.source, "bundled")
            self.assertEqual(index.next_check, 0)
            self.assertEqual(counter, [])

    def test_refresh_populates_source_cache_and_guard(self):
        counter = []
        expected = len(ReportIndex().items)
        with TemporaryDirectory() as folder:
            cache = Path(folder) / "research-index-cache.json"
            index = ReportIndex(cache)
            with patch("firewatch_research_index.httpx", fake_httpx_module(counter)):
                asyncio.run(index.refresh())
                asyncio.run(index.refresh())  # guard: inside next_check → no second fetch
            self.assertEqual(index.source, "github")
            self.assertEqual(len(counter), 1)
            self.assertEqual(len(index.items), expected)
            self.assertEqual(len(decode(cache.read_bytes())), expected)

    def test_real_path_prewarms_index_and_first_search_is_fast(self):
        counter = []
        expected = len(ReportIndex().items)
        with TemporaryDirectory() as folder:
            env = {"FIREWATCH_TRACKING_DB": str(Path(folder) / "tracking.sqlite3"),
                   "FIREWATCH_CATALOG_AUTO": "0",
                   "FIREWATCH_MARKET_DB": ":memory:"}
            with patch.dict(os.environ, env), patch("firewatch_research_index.httpx", fake_httpx_module(counter)), \
                    TestClient(app) as client:
                index = client.app.state.report_index
                deadline = time.monotonic() + 3.0
                while index.source != "github" and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertEqual(index.source, "github")
                self.assertEqual(len(counter), 1)
                self.assertTrue((Path(folder) / "research-index-cache.json").exists())
                started = time.monotonic()
                page = client.get("/api/research-index", params={"limit": 15}).json()
                elapsed_ms = (time.monotonic() - started) * 1000
                self.assertEqual(page["source"], "github")
                self.assertEqual(page["total"], expected)
                self.assertLess(elapsed_ms, 200, "first search after prewarm must not pay the remote fetch")
