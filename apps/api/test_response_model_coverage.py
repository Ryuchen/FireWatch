"""Response model coverage tests: OpenAPI schema shape, baseline growth, whitelist completeness and live JSON round trips."""

import os

os.environ.setdefault("FIREWATCH_TRACKING_DB", ":memory:")

import unittest
from uuid import uuid4

from fastapi.testclient import TestClient
from firewatch_skills import BY_ID, SCREENING_ID
from server import app

SKILL_VERSION = BY_ID[SCREENING_ID].version
BASELINE_ANNOTATED = 49
MIN_ANNOTATED = BASELINE_ANNOTATED + 83

WHITELIST = {
    "/",
    "/docs",
    "/docs/oauth2-redirect",
    "/openapi.json",
    "/redoc",
    "/favicon.ico",
    "/assets",
    "/ws/ticks",
    "/ws/chat",
    "/health",
    "/classic",
    "/api/agent/Agent.md",
    "/api/agent/Agent.json",
    "/api/agent/skills/{skill_id}",
}

LOCAL_HEADERS = {"Host": "127.0.0.1"}


def schema_shape_ok(schema):
    if not isinstance(schema, dict):
        return False
    schema = schema.get("schema", schema)
    if "$ref" in schema:
        return True
    if schema.get("type") in ("object", "array"):
        return True
    for key in ("anyOf", "oneOf", "allOf"):
        if key in schema and any(schema_shape_ok(branch) for branch in schema[key]):
            return True
    return False


class ResponseModelCoverageTests(unittest.TestCase):
    def test_annotated_routes_expose_structured_openapi_schemas(self):
        spec = app.openapi()
        annotated = 0
        for route in app.routes:
            if getattr(route, "response_model", None) is None:
                continue
            annotated += 1
            operation = spec["paths"].get(route.path, {}).get(next(iter(route.methods)).lower(), {})
            status = str(getattr(route, "status_code", 200) or 200)
            schema = operation.get("responses", {}).get(status, {}).get("content", {}).get("application/json", {})
            self.assertTrue(schema_shape_ok(schema), f"{route.path} lacks a structured {status} schema")
        self.assertGreaterEqual(annotated, MIN_ANNOTATED, f"only {annotated} routes carry a response_model")

    def test_unannotated_routes_match_whitelist_exactly(self):
        unannotated = {route.path for route in app.routes if getattr(route, "response_model", None) is None}
        self.assertTrue(unannotated <= WHITELIST, f"unexpected unannotated routes: {sorted(unannotated - WHITELIST)}")
        # /classic static mount only exists when Flutter web build artifacts are present.
        self.assertTrue(WHITELIST - unannotated <= {"/classic"},
                        f"expected routes missing from app: {sorted(WHITELIST - unannotated)}")


class WorkspaceDocsSmokeTests(unittest.TestCase):
    def test_workspace_docs_round_trip_types_and_extra_fields(self):
        header = {"x-firewatch-client": str(uuid4())}
        with TestClient(app) as client:
            listed = client.get("/api/workspace-docs", headers=header)
            self.assertEqual(listed.status_code, 200)
            self.assertIsInstance(listed.json()["documents"], list)

            probe = {"probe": {"nested": [1, "two", None], "flag": True}}
            saved = client.put("/api/workspace-docs/probe", headers=header, json={"value": probe["probe"]})
            self.assertEqual(saved.status_code, 200)
            body = saved.json()
            self.assertEqual(body["key"], "probe")
            self.assertEqual(body["value"], probe["probe"])
            self.assertIs(type(body["revision"]), int)
            self.assertIs(type(body["updated_at"]), str)

            fetched = client.get("/api/workspace-docs/probe", headers=header)
            self.assertEqual(fetched.status_code, 200)
            self.assertEqual(fetched.json()["value"], probe["probe"])

            removed = client.delete("/api/workspace-docs/probe", headers=header)
            self.assertEqual(removed.status_code, 200)
            self.assertIs(removed.json()["ok"], True)


class LocalJsonSmokeTests(unittest.TestCase):
    def test_model_settings_and_research_index_and_agent_local_routes(self):
        with TestClient(app) as client:
            settings = client.get("/api/model-settings", headers=LOCAL_HEADERS)
            self.assertEqual(settings.status_code, 200)
            self.assertIsInstance(settings.json(), dict)

            index = client.get("/api/research-index")
            self.assertEqual(index.status_code, 200)
            self.assertIsInstance(index.json(), dict)

            prompt = client.get("/api/agent/prompt", headers=LOCAL_HEADERS)
            self.assertEqual(prompt.status_code, 200)
            self.assertIsInstance(prompt.json(), dict)

            runtime = client.get("/api/agent/runtime", headers=LOCAL_HEADERS)
            self.assertEqual(runtime.status_code, 200)
            self.assertIsInstance(runtime.json()["route"], dict)

    def test_catalog_status_and_tracking_and_paper_local_routes(self):
        guest = {"x-firewatch-client": str(uuid4())}
        params = {"account": "smoke"}
        with TestClient(app) as client:
            status = client.get("/api/catalog/status")
            self.assertEqual(status.status_code, 200)
            self.assertIsInstance(status.json(), dict)

            created = client.post("/api/tracking/tasks", headers=guest, params=params, json={
                "question": "覆盖测试任务", "symbols": ["600519"], "skill_version": SKILL_VERSION,
                "frequency": "weekdays", "time": "09:30", "trading_date": "2026-12-24", "sources": {"daily": True},
            })
            self.assertEqual(created.status_code, 201)
            task = created.json()
            self.assertIs(type(task["enabled"]), bool)
            self.assertIs(type(task["next_at"]), str)

            listed = client.get("/api/tracking/tasks", headers=guest, params=params)
            self.assertEqual(listed.status_code, 200)
            self.assertEqual(len(listed.json()), 1)

            funded = client.post("/api/paper/fund", headers=guest, params=params,
                                 json={"currency": "CNY", "initial": "50000.00"})
            self.assertEqual(funded.status_code, 200)
            wallet = funded.json()["wallets"][0]
            self.assertIs(type(wallet["cash"]), int)

            filled = client.post("/api/paper/fills", headers=guest, params=params, json={
                "request_id": str(uuid4()), "symbol": "600519", "side": "buy",
                "quantity": 100, "price": "12.30", "fee": "0.00",
            })
            self.assertEqual(filled.status_code, 200)
            record = filled.json()["fills"][0]
            self.assertIs(type(record["price"]), str)
            self.assertIs(type(record["quantity"]), int)


if __name__ == "__main__":
    unittest.main()
