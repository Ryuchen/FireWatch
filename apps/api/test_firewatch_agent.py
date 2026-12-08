import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from fastapi.testclient import TestClient
import httpx

from firewatch_agent import TEMPLATE, format_prompt, read_template
from firewatch_skill_library import github_source
from server import app

SKILL = """---
name: evidence-review
description: Review prices and evidence by trading day.
license: MIT
---
Compare supplied evidence at the same cut-off.
"""


class AgentTests(unittest.TestCase):
    def test_default_round_trips_and_structured_edits_persist(self):
        self.assertEqual(format_prompt(read_template()), TEMPLATE.read_text(encoding="utf-8"))
        with TemporaryDirectory() as directory, patch.dict(os.environ, {
            "FIREWATCH_TRACKING_DB": str(Path(directory) / "agent.sqlite3"),
            "FIREWATCH_CATALOG_AUTO": "0",
            "FIREWATCH_MODEL_CONFIG": str(Path(directory) / "model.json"),
        }):
            with TestClient(app, base_url="http://localhost") as client:
                config = client.get("/api/agent/prompt").json()
                self.assertEqual([block["letter"] for block in config["blocks"]], list("BROKE"))
                self.assertEqual(config["revision"], 0)
                self.assertEqual(client.get("/api/agent/prompt", headers={"Origin": "https://example.com"}).status_code, 403)
                edit = {"revision": 0, "prompt": config["prompt"]}
                edit["prompt"]["role"]["identity"] = "# 原始 Markdown 内容"
                rejected = client.put("/api/agent/prompt", json=edit)
                self.assertEqual(rejected.status_code, 422)
                self.assertEqual(rejected.json()["detail"]["field"], "role.identity")
                edit["prompt"]["role"]["identity"] = "按交易日对齐校验案例。"
                saved = client.put("/api/agent/prompt", json=edit)
                self.assertEqual(saved.json()["revision"], 1)
                self.assertEqual(client.put("/api/agent/prompt", json=edit).status_code, 409)
                self.assertEqual(client.post("/api/agent/skills", json={"text": SKILL}).status_code, 201)
            with TestClient(app, base_url="http://localhost") as client:
                response = client.get("/api/agent/Agent.md")
                self.assertIn('filename="Agent.md"', response.headers["content-disposition"])
                self.assertIn("按交易日对齐校验案例。", response.text)
                saved = client.get("/api/agent/prompt").json()
                self.assertEqual(saved["revision"], 1)
                self.assertNotIn("按交易日对齐校验案例。", format_prompt(saved["default"]))
                item = client.get("/api/agent/skills/community-evidence-review").json()
                self.assertFalse(item["enabled"])

    def test_open_source_skill_changes_only_a_selected_model_request(self):
        inputs = []

        def wire(request):
            payload = json.loads(request.content)
            instructions, content = (message["content"] for message in payload["messages"])
            inputs.append((instructions, json.loads(content)))
            return httpx.Response(200, text='{"message":{"content":"研究回执"},"done":false}\n{"done":true}\n')

        def provider():
            return httpx.AsyncClient(transport=httpx.MockTransport(wire))

        async def evidence(*_):
            return []

        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:", "OPENAI_API_KEY": "", "OPENAI_MODEL": ""}), \
                patch("firewatch_chat.model_client", provider), patch("firewatch_chat.Research.evidence", evidence), \
                TestClient(app, base_url="http://localhost") as client:
            result = client.post("/api/agent/skills", json={"text": SKILL})
            self.assertEqual(result.status_code, 201)
            skill = result.json()
            item_url = "/api/agent/skills/" + skill["id"]
            self.assertFalse(skill["enabled"])
            self.assertEqual(client.post("/api/agent/skills", json={"text": SKILL}).status_code, 409)
            self.assertNotIn(skill["id"], [item["id"] for item in client.get("/api/research-catalog").json()["skills"]])
            self.assertEqual(client.get(item_url).json()["instructions"], "Compare supplied evidence at the same cut-off.")
            client.put(item_url, json={"enabled": True})
            self.assertIn(skill["id"], [item["id"] for item in client.get("/api/research-catalog").json()["skills"]])
            config = client.get("/api/agent/prompt").json()
            config["prompt"]["evolve"]["follow_up"] = "保存后使用的验证标准。"
            resp = client.put("/api/agent/prompt", json={"revision": config["revision"], "prompt": config["prompt"]})
            self.assertEqual(resp.status_code, 200)
            ask = {"type": "ask", "locale": "zh", "message": "比较 002815"}
            with client.websocket_connect("/ws/chat") as socket:
                socket.send_json({**ask, "skill": skill["id"]})
                self.assertEqual(socket.receive_json()["code"], "model_unavailable")
                client.put("/api/model-settings", json={"provider": "ollama", "base_url": "http://127.0.0.1:11434",
                                                        "model": "example"})
                for message in (ask["message"], f"/{skill['id']} {ask['message']}"):
                    socket.send_json({**ask, "message": message})
                    self.assertEqual(socket.receive_json()["text"], "研究回执")
                    self.assertEqual(socket.receive_json()["type"], "done")
                client.put(item_url, json={"enabled": False})
                socket.send_json({**ask, "skill": skill["id"]})
                self.assertIn("未启用", socket.receive_json()["error"])
            self.assertEqual(client.delete(item_url).status_code, 204)
            self.assertEqual(client.get(item_url).status_code, 404)
        self.assertEqual(len(inputs), 2)
        self.assertTrue(all("保存后使用的验证标准。" in instructions for instructions, _ in inputs))
        self.assertNotIn("community_method", inputs[0][1])
        self.assertEqual(inputs[1][1]["community_method"]["instructions"], "Compare supplied evidence at the same cut-off.")

    def test_github_and_raw_skill_urls_import_the_same_document(self):
        github = "https://github.com/example/skills/blob/main/review/SKILL.md"
        raw = "https://raw.githubusercontent.com/example/skills/main/review/SKILL.md"
        self.assertEqual(github_source(github), raw)
        self.assertEqual(github_source(raw), raw)
        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}), \
                patch("firewatch_skill_library.fetch_skill", return_value=SKILL) as fetch, \
                TestClient(app, base_url="http://localhost") as client:
            self.assertEqual(client.post("/api/agent/skills", json={"url": "https://example.com/SKILL.md"}).status_code, 422)
            imported = client.post("/api/agent/skills", json={"url": github})
            self.assertEqual(imported.status_code, 201)
            self.assertEqual(imported.json()["source"], raw)
            fetch.assert_awaited_once_with(raw)
