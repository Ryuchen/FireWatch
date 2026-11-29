import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from fastapi.testclient import TestClient
import httpx

from firewatch_models import ModelConfig, ModelSettings, list_models, stream_model
from server import app


class ModelSettingsTests(unittest.TestCase):
    def test_named_custom_models_survive_restart_and_isolate_keys(self):
        with tempfile.TemporaryDirectory() as directory:
            settings = ModelSettings(Path(directory) / "settings.json")
            original = {"provider": "custom", "base_url": "http://192.0.2.1:8080/v1",
                        "model": "Qwen3.8-Flash-Next", "label": "Basalt", "api_key": "test-only"}
            settings.save(settings.draft(original, require_model=True))
            other = {**original, "provider": "custom-" + "a" * 32, "label": "测试实例", "api_key": ""}
            settings.save(settings.draft(other, require_model=True))
            restored = ModelSettings(settings.path)
            self.assertEqual(restored.current().display_name, "测试实例")
            self.assertFalse(restored.current().key)
            self.assertEqual(restored.profile("custom").display_name, "Basalt")
            self.assertTrue(restored.profile("custom").key)
            self.assertNotIn("test-only", json.dumps(restored.public()))
            self.assertIn(other["provider"], {p["id"] for p in restored.public()["providers"]})

    def test_saved_profiles_are_isolated_and_credentials_are_not_returned(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "preferences.json"
            settings = ModelSettings(path)
            secret = "test-secret-only"
            settings.save(settings.draft({"provider": "openai", "base_url": "https://api.openai.com/v1",
                                          "model": "model-1", "api_key": secret}, require_model=True))
            settings.save(ModelConfig("custom", "https://example.com/v1", "model-custom"))
            restored = ModelSettings(path)
            self.assertEqual((restored.current().provider, restored.profile("openai").model), ("custom", "model-1"))
            self.assertTrue(restored.profile("openai").headers)
            self.assertNotIn(secret, json.dumps(restored.public()))
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            with self.assertRaisesRegex(ValueError, "API 密钥"):
                restored.draft({"provider": "openai", "base_url": "https://other.example/v1"})

    def test_model_settings_connections_require_local_origin(self):
        with TestClient(app, base_url="http://localhost") as client:
            response = client.get("/api/model-settings", headers={"Origin": "http://localhost:9999"})
            self.assertEqual(response.status_code, 403)
            response = client.get("/api/model-settings", headers={"Origin": "http://localhost"})
            self.assertEqual(response.status_code, 200)
            self.assertEqual({item["id"] for item in response.json()["providers"]}, {"openai", "deepseek", "ollama", "custom", "rules"})

    def test_configured_ollama_is_used_for_real_research_entry_point(self):
        def wire(request):
            if request.url.path == "/api/tags":
                return httpx.Response(200, json={"models": [{"name": "fixture:latest"}]})
            self.assertEqual(request.url.path, "/api/chat")
            body = json.loads(request.content)
            self.assertEqual(body["model"], "fixture:latest")
            self.assertIn("002815", body["messages"][-1]["content"])
            return httpx.Response(200, text='{"message":{"content":"## 研究结论"},"done":false}\n{"done":true}\n')

        def provider():
            return httpx.AsyncClient(transport=httpx.MockTransport(wire))

        async def evidence(*args):
            return []

        payload = {"provider": "ollama", "base_url": "http://127.0.0.1:11434", "model": "fixture:latest"}
        with patch.dict(os.environ, {"FIREWATCH_MODEL_CONFIG": ""}), patch("firewatch_models.model_client", provider), \
                patch("firewatch_chat.model_client", provider), patch("firewatch_chat.Research.evidence", evidence), \
                TestClient(app, base_url="http://localhost") as client:
            self.assertEqual(client.post("/api/model-settings/models", json=payload).json(), {"models": ["fixture:latest"]})
            self.assertEqual(client.put("/api/model-settings", json=payload).json()["active"], "ollama")
            with client.websocket_connect("/ws/chat") as websocket:
                websocket.send_json({"type": "ask", "message": "分析 002815", "locale": "zh", "events": True})
                frames = []
                while (frame := websocket.receive_json())["type"] not in ("done", "error"):
                    frames.append(frame)
                self.assertEqual(frame["type"], "done", frame)
                self.assertIn({"provider": "ollama", "id": "fixture:latest"}, [frame.get("model") for frame in frames])
                self.assertIn("## 研究结论", [frame.get("text") for frame in frames])


class ModelAdaptersTests(unittest.IsolatedAsyncioTestCase):
    async def test_openai_and_deepseek_use_respective_stream_protocols(self):
        for provider, stream_path, response in [
            ("openai", "/v1/responses", 'data: {"type":"response.output_text.delta","delta":"answer"}\n'
             'data: {"type":"response.completed"}\n'),
            ("deepseek", "/chat/completions", 'data: {"choices":[{"delta":{"content":"answer"}}]}\n'
             'data: [DONE]\n'),
        ]:
            base = "https://example.com" + ("/v1" if provider == "openai" else "")
            config = ModelConfig(provider, base, "model-1", "test-key")

            def wire(request):
                self.assertEqual(request.headers["Authorization"], "Bearer test-key")
                if request.method == "GET":
                    self.assertTrue(request.url.path.endswith("/models"))
                    return httpx.Response(200, json={"data": [{"id": "model-1"}]})
                self.assertEqual(request.url.path, stream_path)
                self.assertEqual(json.loads(request.content)["model"], "model-1")
                return httpx.Response(200, text=response)

            async with httpx.AsyncClient(transport=httpx.MockTransport(wire)) as client:
                self.assertEqual(await list_models(client, config), ["model-1"])
                self.assertEqual([part async for part in stream_model(client, config, "rules", "question")], ["answer"])
