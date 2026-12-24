"""Contract tests for response_model coverage, zero-coercion JSON round trips and failure shapes."""

import os

os.environ.setdefault("FIREWATCH_TRACKING_DB", ":memory:")

import unittest
from unittest.mock import patch
from uuid import uuid4

from fastapi.testclient import TestClient
from firewatch_screening import SCREENING_ID
from firewatch_skills import BY_ID
from server import app

SKILL_VERSION = BY_ID[SCREENING_ID].version
ACCOUNT = str(uuid4())
TRACKING_BODY = {
    "question": "筛选 PCB 板块强势股",
    "symbols": ["600519"],
    "skill_version": SKILL_VERSION,
    "frequency": "weekdays",
    "time": "09:30",
    "trading_date": "2026-12-23",
    "sources": {"daily": True},
}


def contains_ref(node):
    if isinstance(node, dict):
        return "$ref" in node or any(contains_ref(value) for value in node.values())
    if isinstance(node, list):
        return any(contains_ref(item) for item in node)
    return False


class ApiContractTests(unittest.TestCase):
    def test_openapi_exposes_response_schemas_for_annotated_routes(self):
        with TestClient(app) as client:
            spec = client.get("/openapi.json").json()
        annotated = sum(
            1
            for operations in spec["paths"].values()
            for operation in operations.values()
            if contains_ref(operation.get("responses", {}).get("200", {}).get("content", {}).get("application/json", {}))
        )
        self.assertGreaterEqual(annotated, 35, f"only {annotated} routes expose a response schema")

    def test_json_round_trip_preserves_types_and_extra_fields(self):
        headers = {"x-firewatch-client": str(uuid4())}
        params = {"account": ACCOUNT}
        with TestClient(app) as client:
            created = client.post("/api/tracking/tasks", headers=headers, params=params, json=TRACKING_BODY)
            self.assertEqual(created.status_code, 201)
            task = created.json()
            self.assertIs(type(task["enabled"]), bool)
            self.assertIs(type(task["next_at"]), str)
            self.assertIs(type(task["symbols"][0]), str)
            self.assertIs(type(task["last_run"]), type(None))

            listed = client.get("/api/tracking/tasks", headers=headers, params=params).json()
            self.assertEqual(len(listed), 1)
            self.assertEqual(listed[0]["id"], task["id"])

            fund = client.post("/api/paper/fund", headers=headers, params=params,
                               json={"currency": "CNY", "initial": "100000.00"})
            self.assertEqual(fund.status_code, 200)
            wallet = fund.json()["wallets"][0]
            self.assertIs(type(wallet["cash"]), int)
            self.assertIs(type(wallet["initial"]), int)
            self.assertIs(type(wallet["net_contributions"]), int)

            fill = client.post("/api/paper/fills", headers=headers, params=params, json={
                "request_id": str(uuid4()), "symbol": "600519", "side": "buy",
                "quantity": 100, "price": "10.50", "fee": "0.00",
            })
            self.assertEqual(fill.status_code, 200)
            snapshot = fill.json()
            record = snapshot["fills"][0]
            self.assertIs(type(record["price"]), str)
            self.assertEqual(record["price"], "10.5")
            self.assertIs(type(record["quantity"]), int)
            self.assertIs(type(record["amount"]), int)
            self.assertIs(type(record["realized"]), type(None))
            self.assertIs(type(snapshot["next"]), type(None))

            detail = client.get(f"/api/paper/fills/{record['id']}", headers=headers, params=params).json()
            self.assertEqual(detail["price"], "10.5")
            self.assertIs(type(detail["id"]), int)

            definition = client.post("/api/research/portfolio-backtests/definitions", headers=headers, params=params, json={
                "id": str(uuid4()), "name": "契约测试策略", "base_revision": 0, "spec": {},
            })
            self.assertEqual(definition.status_code, 200)
            self.assertIs(type(definition.json()["revision"]), int)
            catalog = client.get("/api/research/portfolio-backtests/definitions", headers=headers, params=params).json()
            self.assertEqual(len(catalog["versions"]), 1)
            self.assertIs(type(catalog["versions"][0]["revision"]), int)

            workspace = client.get("/api/identity/session", headers=headers).json()
            self.assertIs(type(workspace["user"]), type(None))
            self.assertEqual(workspace["accounts"], [])

    def test_extra_fields_pass_through_unchanged(self):
        headers = {"x-firewatch-client": str(uuid4())}
        params = {"account": ACCOUNT}
        with TestClient(app) as client:
            created = client.post("/api/tracking/tasks", headers=headers, params=params, json=TRACKING_BODY)
            self.assertEqual(created.status_code, 201)
            store = client.app.state.tracking.store
            original = store._public

            def injected(row):
                data = original(row)
                data["_probe_int"] = 42
                data["_probe_str"] = "keep-me"
                return data

            with patch.object(store, "_public", injected):
                listed = client.get("/api/tracking/tasks", headers=headers, params=params).json()
            self.assertEqual(listed[0]["_probe_int"], 42)
            self.assertIs(type(listed[0]["_probe_int"]), int)
            self.assertEqual(listed[0]["_probe_str"], "keep-me")

    def test_not_found_detail_and_empty_payloads_validate(self):
        headers = {"x-firewatch-client": str(uuid4())}
        params = {"account": ACCOUNT}
        with TestClient(app) as client:
            missing = client.get("/api/tracking/tasks/does-not-exist/runs", headers=headers, params=params)
            self.assertEqual(missing.status_code, 404)
            self.assertEqual(set(missing.json()), {"detail"})

            empty_tasks = client.get("/api/tracking/tasks", headers=headers, params=params)
            self.assertEqual(empty_tasks.status_code, 200)
            self.assertEqual(empty_tasks.json(), [])

            empty_snapshot = client.get("/api/paper", headers=headers, params=params)
            self.assertEqual(empty_snapshot.status_code, 200)
            snapshot = empty_snapshot.json()
            self.assertEqual(snapshot["wallets"], [])
            self.assertEqual(snapshot["positions"], [])
            self.assertEqual(snapshot["fills"], [])
            self.assertIs(type(snapshot["next"]), type(None))

            missing_run = client.get("/api/paper/fills/999", headers=headers, params=params)
            self.assertEqual(missing_run.status_code, 404)
            self.assertEqual(set(missing_run.json()), {"detail"})


if __name__ == "__main__":
    unittest.main()
