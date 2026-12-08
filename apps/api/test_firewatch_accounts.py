import json
import os
import unittest
from unittest.mock import patch
from uuid import uuid4

from fastapi.testclient import TestClient
from server import app


class BrokerageTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}))
        self.client = self.enterContext(TestClient(app, base_url="http://localhost"))
        self.url = "/api/identity"
        self.credentials = {"username": "研究员", "password": "test-password", "broker": "第一证券"}
        self.assertEqual(self.client.post(self.url + "/register", json=self.credentials).status_code, 201)
        session = self.client.get(self.url + "/session").json()
        self.account = session["accounts"][0]["id"]
        self.user = session["user"]["id"]

    def call(self, path, data, status=200, method="post", account=None):
        response = self.client.request(method, path, params={"account": account or self.account}, json=data)
        self.assertEqual(response.status_code, status, response.text)
        return response.json()

    def test_identity_boundaries_and_lifecycle(self):
        first = self.account
        second = self.call(self.url + "/accounts", {"name": "美股", "broker": "第二证券"}, 201)["id"]
        self.call(self.url + "/accounts/" + second, {"name": "海外", "broker": "第二证券"}, method="put")
        stock = {"name": "苹果", "sector": "科技"}
        url = self.url + "/accounts/" + second + "/watch/AAPL"
        self.call(url, stock, method="put")
        stock["sector"] = "消费"
        self.call(url, stock, method="put")
        accounts = self.client.get(self.url + "/session").json()["accounts"]
        self.assertEqual(accounts[0]["stocks"], [])
        self.assertEqual(accounts[1]["stocks"], [{"symbol": "AAPL", **stock}])
        token = self.client.cookies.get("firewatch_session")
        self.call(self.url + "/logout", {})
        self.assertIsNone(self.client.get(self.url + "/session").json()["user"])
        self.client.cookies.set("firewatch_session", token)
        self.assertIsNone(self.client.get(self.url + "/session").json()["user"])
        self.client.cookies.clear()
        self.call(self.url + "/login", {**self.credentials, "password": "wrong-password"}, 401)
        self.call(self.url + "/register", self.credentials, 409)
        self.call(self.url + "/register", {**self.credentials, "username": "另一用户"}, 201)
        self.call(url, stock, 404, method="put")
        for path in ("/api/paper", "/api/tracking/tasks", "/api/station/briefs"):
            self.assertEqual(self.client.get(path, params={"account": first}).status_code, 404)
        self.call(self.url + "/logout", {})
        for header in [self.user, "user:" + self.user]:
            response = self.client.get(
                "/api/paper", params={"account": first}, headers={"X-FireWatch-Client": header}
            )
            self.assertEqual(response.status_code, 401)
        self.call(self.url + "/login", self.credentials)
        self.assertEqual(self.client.get(self.url + "/session").json()["accounts"], accounts)
        self.call(url, {}, method="delete")
        self.call("/api/paper/account", {}, method="delete", account=second)
        self.call("/api/paper/account", {}, 409, method="delete", account=first)
        self.assertEqual(len(self.client.get(self.url + "/session").json()["accounts"]), 1)

    def test_research_preferences_are_isolated_in_settings_catalog_and_chat(self):
        model = "/api/model-settings"
        prompt = "/api/agent/prompt"
        skill = "/api/agent/skills"
        session = self.client.cookies.get("firewatch_session")
        self.call(model, {"provider": "ollama", "base_url": "http://localhost:11434", "model": "owner-one"}, method="put")
        current = self.client.get(prompt).json()
        self.call(prompt, {"revision": current["revision"], "name": "用户一 Agent", "prompt": current["prompt"]}, method="put")
        self.call(skill, {"text": "---\nname: user-method\ndescription: User method\n---\nPrivate instructions."}, 201)
        self.call(skill + "/community-user-method", {"enabled": True}, method="put")
        self.assertTrue(any(item["id"] == "community-user-method" for item in self.client.get("/api/research-catalog").json()["skills"]))

        self.client.cookies.clear()
        self.call(self.url + "/register", {**self.credentials, "username": "研究员二"}, 201)
        runtime = self.client.get("/api/agent/runtime").json()
        self.assertEqual(runtime["route"]["provider"], "openai")
        self.assertEqual(runtime["route"]["model"], "")
        self.assertEqual(runtime["agent"]["revision"], 0)
        self.assertFalse(any(item["id"] == "community-user-method" for item in self.client.get("/api/research-catalog").json()["skills"]))
        self.assertEqual(self.client.get(skill + "/community-user-method").status_code, 404)
        with self.client.websocket_connect("/ws/chat") as ws:
            ws.send_json({"type": "ask", "message": "复核", "skill": "community-user-method", "locale": "zh"})
            self.assertIn("此开源技能", ws.receive_json()["error"])
            ws.send_json({"type": "ask", "message": "复核", "viewer": "user:" + self.user})
            self.assertEqual(ws.receive_json()["code"], "session_changed")
        self.client.cookies.clear()
        self.client.cookies.set("firewatch_session", session)
        self.assertEqual(self.client.get("/api/agent/runtime").json()["route"]["model"], "owner-one")
        self.assertEqual(self.client.get(prompt).json()["name"], "用户一 Agent")

    def test_reference_snapshot_is_private_and_not_paper_money(self):
        path = self.url + "/accounts/" + self.account + "/reference"
        data = {"accounts": [{"cash_cents": 871}], "strategy": {"stop_pct": -15}}
        db = app.state.identity.db
        def seed():
            with db:
                db.execute("INSERT INTO brokerage_reference VALUES(?,?)", (self.account, json.dumps(data)))

        self.client.portal.call(seed)
        self.assertTrue(self.client.get(self.url + "/session").json()["accounts"][0]["has_reference"])
        paper = self.client.get("/api/paper", params={"account": self.account}).json()
        self.assertEqual(paper["positions"], [])
        response = self.client.get(path)
        self.assertEqual(response.json(), data)
        self.assertEqual(response.headers["cache-control"], "no-store")
        self.call(self.url + "/logout", {})
        self.assertEqual(self.client.get(path).status_code, 401)
        self.call(self.url + "/register", {**self.credentials, "username": "另一账户"}, 201)
        self.assertEqual(self.client.get(path).status_code, 404)

    def test_password_rotation_revokes_previous_sessions(self):
        url = self.url + "/password"
        first_cookie = self.client.cookies.get("firewatch_session")
        self.call(url, {"previous": "invalid-password", "password": "changed-password"}, 403, method="put")
        rotated = self.call(url, {"previous": self.credentials["password"], "password": "changed-password"}, method="put")
        self.assertTrue(rotated["session"])
        self.assertEqual(
            self.client.get(
                self.url + "/session", headers={"x-firewatch-session": rotated["session"]}
            ).json()["user"]["id"],
            self.user,
        )
        self.assertEqual(self.client.get(self.url + "/session").json()["user"]["id"], self.user)
        self.client.cookies.clear()
        self.client.cookies.set("firewatch_session", first_cookie)
        self.assertIsNone(self.client.get(self.url + "/session").json()["user"])
        self.client.cookies.clear()
        self.call(self.url + "/login", self.credentials, 401)
        self.call(self.url + "/login", {**self.credentials, "password": "changed-password"})

    def test_transfers_fees_and_cost_basis(self):
        path = "/api/paper/transfers"
        deposit = {"currency": "CNY", "direction": "deposit", "amount": "10000", "request_id": str(uuid4())}
        self.call(path, deposit)
        self.assertEqual(self.call(path, deposit)["wallets"][0]["cash"], 1000000)
        self.call(path, {**deposit, "amount": "1"}, 409)
        self.call(path, {**deposit, "direction": "withdraw", "amount": "11000", "request_id": str(uuid4())}, 409)
        self.call(path, {**deposit, "direction": "withdraw", "amount": "30", "request_id": str(uuid4())})
        usd = {**deposit, "amount": "35.12", "currency": "USD", "request_id": str(uuid4())}
        self.call(path, usd)
        account_url = self.url + "/accounts/" + self.account
        self.call(account_url + "/fees", {"buy_bps": 2.5, "sell_bps": 8, "minimum": 100}, method="put")
        fill = {
            "symbol": "sh600018",
            "price": "10",
            "quantity": 500,
            "side": "buy",
            "request_id": str(uuid4()),
            "fee": "0",
        }
        result = self.call("/api/paper/fills", fill)
        self.assertEqual(result["fills"][0]["fee"], 125)
        self.assertEqual(result["positions"][0]["basis"], 500125)
        self.assertEqual(self.call("/api/paper/fills", fill), result)
        result = self.call("/api/paper/fills", {**fill, "price": "12", "side": "sell", "request_id": str(uuid4())})
        self.assertEqual(result["fills"][0]["fee"], 480)
        wallets = {w["currency"]: w for w in result["wallets"]}
        self.assertEqual(wallets["CNY"]["cash"] - wallets["CNY"]["net_contributions"], 99395)
        self.assertEqual(wallets["USD"]["cash"], 3512)
        history = self.client.get(path, params={"account": self.account, "currency": "CNY"}).json()["items"]
        self.assertEqual(
            [(row["delta"], row["balance"]) for row in history], [(-3000, 997000), (1000000, 1000000)]
        )
        self.call("/api/paper/fills", {**fill, "quantity": 1, "request_id": str(uuid4())})
        result = self.client.get("/api/paper", params={"account": self.account}).json()
        self.assertEqual(result["fills"][0]["fee"], 100)
        other = self.call(self.url + "/accounts", {"name": "短线", "broker": "乙"}, 201)["id"]
        self.assertEqual(self.client.get("/api/paper", params={"account": other}).json()["wallets"], [])
