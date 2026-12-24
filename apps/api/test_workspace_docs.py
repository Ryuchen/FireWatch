"""Contract tests for the workspace documents sync API."""

import os

os.environ.setdefault("FIREWATCH_TRACKING_DB", ":memory:")

import hashlib
import secrets
import time
import unittest
from unittest.mock import patch
from uuid import uuid4

from fastapi.testclient import TestClient

from server import app

GUEST = {"x-firewatch-client": str(uuid4())}


def make_user(db):
    user_id = str(uuid4())
    account = str(uuid4())
    db.execute("INSERT INTO users VALUES(?,?,?,?,?)", (user_id, "u", "u", b"\x00" * 16, b"\x00" * 32))
    db.execute("INSERT INTO brokerage_accounts(id,user,name,broker) VALUES(?,?,?,?)",
               (account, user_id, "n", "b"))
    return user_id, account


def make_session(db, user_id):
    token = secrets.token_urlsafe(32)
    db.execute("INSERT INTO sessions VALUES(?,?,?)",
               (hashlib.sha256(token.encode()).digest(), user_id, int(time.time()) + 86400))
    return token


class WorkspaceDocsTests(unittest.TestCase):
    def test_guest_uuid_crud_and_json_type_round_trip(self):
        with TestClient(app) as client:
            base = "/api/workspace-docs"
            params = {"account": "guest-a"}
            first = client.put(f"{base}/notes", headers=GUEST, params=params,
                               json={"value": {"nested": [1, 2, {"flag": True}]}})
            self.assertEqual(first.status_code, 200)
            self.assertEqual(first.json()["revision"], 1)
            second = client.put(f"{base}/notes", headers=GUEST, params=params, json={"value": "plain"})
            self.assertEqual(second.json()["revision"], 2)
            third = client.put(f"{base}/notes", headers=GUEST, params=params, json={"value": None})
            self.assertEqual(third.json()["revision"], 3)
            fetched = client.get(f"{base}/notes", headers=GUEST, params=params)
            self.assertEqual(fetched.status_code, 200)
            self.assertIsNone(fetched.json()["value"])
            self.assertEqual(fetched.json()["revision"], 3)
            listed = client.get(base, headers=GUEST, params=params)
            self.assertEqual(listed.status_code, 200)
            self.assertEqual(len(listed.json()["documents"]), 1)
            self.assertEqual(listed.json()["documents"][0]["value"], None)
            deleted = client.delete(f"{base}/notes", headers=GUEST, params=params)
            self.assertEqual(deleted.status_code, 200)
            self.assertEqual(deleted.json(), {"ok": True})
            again = client.delete(f"{base}/notes", headers=GUEST, params=params)
            self.assertEqual(again.status_code, 200)

    def test_local_workspace_header_and_key_validation(self):
        headers = {"x-firewatch-client": "local-workspace"}
        with TestClient(app) as client:
            base = "/api/workspace-docs"
            params = {"account": "ws-local"}
            ok = client.put(f"{base}/a:b.c-d_1", headers=headers, params=params, json={"value": 42})
            self.assertEqual(ok.status_code, 200)
            bad = client.put(f"{base}/bad key!", headers=headers, params=params, json={"value": 1})
            self.assertEqual(bad.status_code, 422)
            long_key = client.put(f"{base}/{'x' * 161}", headers=headers, params=params, json={"value": 1})
            self.assertEqual(long_key.status_code, 422)
            missing = client.put(f"{base}/a:b.c-d_1", headers=headers, params=params, json={"nope": 1})
            self.assertEqual(missing.status_code, 422)
            self.assertIn("value", missing.json()["detail"])

    def test_oversized_value_rejected(self):
        async def huge_body(request, feature, **kwargs):
            return {"value": "x" * 1_600_000}

        with TestClient(app) as client:
            with patch("firewatch_workspace_docs.body_for", huge_body):
                response = client.put("/api/workspace-docs/big", headers=GUEST,
                                      params={"account": "big"}, json={})
        self.assertEqual(response.status_code, 413)
        self.assertEqual(response.json()["detail"], "工作区数据过大")

    def test_account_and_guest_isolation(self):
        other_guest = {"x-firewatch-client": str(uuid4())}
        with TestClient(app) as client:
            base = "/api/workspace-docs"
            client.put(f"{base}/secret", headers=GUEST, params={"account": "iso-a"}, json={"value": "a"})
            client.put(f"{base}/secret", headers=other_guest, params={"account": "iso-a"}, json={"value": "b"})
            client.put(f"{base}/secret", headers=GUEST, params={"account": "iso-b"}, json={"value": "c"})
            listed_a = client.get(base, headers=GUEST, params={"account": "iso-a"}).json()["documents"]
            self.assertEqual([doc["value"] for doc in listed_a], ["a"])
            listed_b = client.get(base, headers=GUEST, params={"account": "iso-b"}).json()["documents"]
            self.assertEqual(listed_b[0]["value"], "c")
            listed_other = client.get(base, headers=other_guest, params={"account": "iso-a"}).json()["documents"]
            self.assertEqual(listed_other[0]["value"], "b")

    def test_registered_account_requires_login(self):
        with TestClient(app) as client:
            db = client.app.state.identity.db
            _, account = make_user(db)
            response = client.put("/api/workspace-docs/doc", headers=GUEST, params={"account": account},
                                  json={"value": 1})
            self.assertEqual(response.status_code, 401)
            self.assertEqual(response.json()["detail"], "请重新登录")

    def test_logged_in_session_client_mismatch_and_match(self):
        with TestClient(app) as client:
            db = client.app.state.identity.db
            user_id, account = make_user(db)
            token = make_session(db, user_id)
            base = "/api/workspace-docs"
            mismatch = client.put(f"{base}/doc", headers={"x-firewatch-session": token,
                                                          "x-firewatch-client": "guest:wrong"},
                                  params={"account": account}, json={"value": 1})
            self.assertEqual(mismatch.status_code, 409)
            matched = client.put(f"{base}/doc", headers={"x-firewatch-session": token,
                                                         "x-firewatch-client": f"user:{user_id}"},
                                 params={"account": account}, json={"value": 2})
            self.assertEqual(matched.status_code, 200)
            fetched = client.get(f"{base}/doc", headers={"x-firewatch-session": token}, params={"account": account})
            self.assertEqual(fetched.json()["value"], 2)

    def test_uppercase_uuid_client_header_normalized(self):
        lower = str(uuid4())
        headers = {"x-firewatch-client": lower.upper()}
        with TestClient(app) as client:
            put = client.put("/api/workspace-docs/ucase", headers=headers, json={"value": [1, 2]})
            self.assertEqual(put.status_code, 200)
            fetched = client.get("/api/workspace-docs/ucase", headers={"x-firewatch-client": lower})
            self.assertEqual(fetched.json()["value"], [1, 2])

    def test_missing_document_returns_zero_revision(self):
        with TestClient(app) as client:
            response = client.get("/api/workspace-docs/never-written", headers=GUEST, params={"account": "empty"})
            self.assertEqual(response.status_code, 200)
            body = response.json()
            self.assertIsNone(body["value"])
            self.assertEqual(body["revision"], 0)
            self.assertIsNone(body["updated_at"])


if __name__ == "__main__":
    unittest.main()
