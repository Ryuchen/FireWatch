import asyncio
import json
import sqlite3
from datetime import datetime, timedelta
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, patch
from uuid import uuid4

from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

from firewatch_accounts import Identity, router as identity_router
from firewatch_paper import PaperStore, router as paper_router, trade_fields
from firewatch_paper_strategy import PaperStrategies, confirm_open, next_plan_days, router, run_due_plan
from firewatch_portfolio import PortfolioRuns, backtest_input, compare, freeze_history, router as portfolio_router
from firewatch_sources import CN
from firewatch_station_history import TradingCalendar
from firewatch_warehouse import WarehouseStore
from test_firewatch_portfolio import CALENDAR, NOW, PORT, SYMBOLS, THIRD, archived_port, bar, grouped_sample, sample


class PaperStrategyTests(unittest.TestCase):
    def setUp(self):
        db = sqlite3.connect(":memory:", check_same_thread=False)
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA foreign_keys=ON")
        self.addCleanup(db.close)
        self.warehouse = WarehouseStore(":memory:", calendar=CALENDAR)
        self.addCleanup(self.warehouse.close)
        self.paper = PaperStore(db)
        self.strategies = PaperStrategies(self.paper)
        self.run_store = PortfolioRuns(db)
        self.owner = str(uuid4())
        self.account = "portfolio-paper"
        self.headers = {"X-FireWatch-Client": self.owner}
        self.params = {"account": self.account}
        self.paper.fund(self.owner, self.account, "CNY", 20_000_000)
        fixture = sample()
        self.benchmark = [{**row, "time": row["date"] + "T00:00:00+08:00"} for row in fixture["dataset"]["data"]["sz399107"]["raw"]]
        for symbol, record in fixture["dataset"]["data"].items():
            for basis, rows in record.items():
                self.warehouse.upsert(symbol, basis, [{**row, "time": row["date"]} for row in rows], "tencent")
        history = freeze_history(*backtest_input(fixture, CALENDAR, NOW))
        self.run = self.run_store.save(self.owner, self.account, history, compare(history))
        app = FastAPI()
        app.include_router(router)
        app.include_router(paper_router)
        app.state.paper = self.paper
        app.state.paper_strategies = self.strategies
        app.state.portfolio_runs = self.run_store
        app.state.warehouse = self.warehouse
        app.state.identity = Identity(db)
        app.state.station_history = SimpleNamespace(calendar=CALENDAR)
        app.state.market = SimpleNamespace(client=None)
        self.research = SimpleNamespace(warehouse_page=AsyncMock(return_value=([], None)),
                                        warehouse_alt=AsyncMock(return_value=([], None, None)),
                                        series=AsyncMock(return_value=([], "raw", None, None)))
        app.state.market_research = self.research
        self.app = app
        self.client = TestClient(app)
        self.addCleanup(self.client.close)
        self.clock = patch("firewatch_paper_strategy.now_cn")
        self.now = self.clock.start()
        self.addCleanup(self.clock.stop)
        self.at(9, 16)

    def at(self, day, hour, minute=0):
        self.now.return_value = datetime(2026, 11, day, hour, minute, tzinfo=CN)
        return self.now.return_value

    def post(self, url, body=None, *, account=None):
        return self.client.post("/api/paper/strategies" + url, json=body or {}, headers=self.headers,
                                params=self.params if account is None else {"account": account})

    def ok(self, response):
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def deploy(self, variant="top"):
        return self.ok(self.post("", {"run": self.run["id"], "variant": variant}))["id"]

    def quote(self, symbol, *, previous=10.8, price=10.3, volume=100, at=None):
        return {"symbol": symbol, "source": "tencent", "as_of": (at or self.now.return_value).isoformat(),
                "open": price, "price": price + .1, "previous_close": previous, "volume": volume, "currency": "CNY"}

    def report(self, strategy):
        return self.ok(self.client.get(f"/api/paper/strategies/{strategy}/performance", params=self.params, headers=self.headers))

    def orders(self, strategy, **query):
        return self.ok(self.client.get(f"/api/paper/strategies/{strategy}/orders",
                                       params={**self.params, **query}, headers=self.headers))

    def trail(self, strategy, plan, order):
        return self.ok(self.client.get(f"/api/paper/strategies/{strategy}/plans/{plan}/orders/{order}/events",
                                       params=self.params, headers=self.headers))["events"]

    def control_state(self, **query):
        return self.ok(self.client.get("/api/paper/strategies/controls", params={**self.params, **query}, headers=self.headers))

    def control_body(self, action, state=None, reason=""):
        state = self.control_state() if state is None else state
        return {"action": action, "reason": reason, "request_id": str(uuid4()), "revision": state["revision"],
                "pending_key": state["pending_key"]}

    def execute_plan(self, strategy, plan, quotes):
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value=quotes)):
            body = {"revision": plan["revision"]} if "revision" in plan else {}
            return self.ok(self.post(f"/{strategy}/plans/{plan['id']}/execute", body))["outcome"]

    def enter_strategy(self):
        strategy = self.deploy()
        plan = self.ok(self.post(f"/{strategy}/plans"))
        self.at(10, 9, 31)
        fill = self.execute_plan(strategy, plan, {SYMBOLS[0]: self.quote(SYMBOLS[0])})[0]
        self.assertEqual(fill["state"], "filled")
        return strategy, plan, fill

    def exposure_strategy(self, rules, body=None):
        self.app.include_router(portfolio_router)
        path = "/api/research/portfolio-backtests"
        def post(url, data):
            return self.client.post(path + url, json=data, params=self.params, headers=self.headers)
        family = str(uuid4())
        self.ok(post("/definitions", {"id": family, "base_revision": 0, "name": "开仓敞口",
                                      "spec": {"rules": rules}}))
        reference = {"id": family, "revision": 1}
        body = body or sample()
        if "group_exposure_pct" in rules:
            self.assertEqual(post("", {**body, "definition": reference}).status_code, 422)
            self.assertEqual(post("/" + self.run["id"] + "/compare-version", {"definition": reference,
                                                                                 "baseline_variant": "top"}).status_code, 422)
            body["groups"] = [{"name": "港口", "symbols": list(SYMBOLS)}]
        run = self.ok(post("", {**body, "definition": reference}))
        strategy = self.ok(self.post("", {"run": run["id"], "variant": "top"}))
        return strategy, run["variants"][1]

    def manual_buy(self, stock, quantity=100, account=None):
        self.paper.fill(self.owner, account or self.account, {"request_id": str(uuid4()), "symbol": stock,
                        "side": "buy", "quantity": quantity, "price": "10", "fee": "0"}, None)

    def book_match(self, strategy, plan, quote, action="execute"):
        body = {"matching": "book_ioc"}
        if "revision" in plan:
            body["revision"] = plan["revision"]
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value={quote["symbol"]: quote})):
            return self.ok(self.post(f"/{strategy}/plans/{plan['id']}/{action}", body))

    def partial_buy(self):
        symbol = SYMBOLS[0]
        strategy = self.deploy()
        plan = self.ok(self.post(f"/{strategy}/plans"))
        self.at(10, 9, 31)
        quote = {**self.quote(symbol), "ask": [{"price": 10.25, "size": 350}]}
        preview = self.book_match(strategy, plan, quote, "preview")
        forecast = preview["orders"][0]
        self.assertEqual((forecast["state"], forecast["requested_quantity"], forecast["quantity"],
                          forecast["remaining_quantity"]), ("partial_ready", 1900, 300, 1600))
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["fills"])
        done = self.book_match(strategy, plan, quote)
        filled = done["outcome"][0]
        self.assertEqual((done["matching"], filled["state"], filled["price"], filled["fee"]),
                         ("book_ioc", "partial", "10.25", forecast["fee"]))
        self.assertEqual(preview["cash_after"], self.paper.snapshot(self.owner, self.account)["wallets"][0]["cash"])
        self.assertEqual(self.book_match(strategy, plan, quote), done)
        return strategy, plan, filled

    def test_partial_buy_sale_residual_and_next_full_exit_reconcile_at_each_close(self):
        strategy, plan, buy = self.partial_buy()
        symbol = buy["symbol"]
        self.assertEqual(self.report(strategy)["counts"]["awaiting_close"], 1)
        event = self.trail(strategy, plan["id"], buy["id"])[-1]
        self.assertEqual((event["state"], event["order"]["book"]["shares"], event["order"]["remaining_quantity"]),
                         ("partial", 350, 1600))
        self.assertEqual(self.orders(strategy, state="partial")["items"][0]["fill_id"], buy["fill_id"])
        self.at(12, 16)
        initial = self.report(strategy)
        initial_cost = buy["amount"] + buy["fee"]
        self.assertEqual(initial["rounds"][0]["remaining_cost"], initial_cost)
        plan = self.ok(self.post(f"/{strategy}/plans"))
        self.at(13, 9, 31)
        quote = {**self.quote(symbol, previous=10.05, price=10.05), "bid": [{"price": 10.1, "size": 100}]}
        forecast = self.book_match(strategy, plan, quote, "preview")
        first = self.book_match(strategy, plan, quote)["outcome"][0]
        self.assertEqual((first["state"], first["requested_quantity"], first["quantity"], first["remaining_quantity"]),
                         ("partial", 300, 100, 200))
        wallet = self.paper.snapshot(self.owner, self.account)
        self.assertEqual(forecast["cash_after"], wallet["wallets"][0]["cash"])
        self.assertEqual(wallet["positions"][0]["quantity"], 200)
        lot = self.strategies.managed_lots(strategy)[0]
        self.assertEqual((lot["buy_id"], lot["last_fill_id"]), (buy["fill_id"], first["fill_id"]))
        previous_close = self.report(strategy)
        self.assertEqual(previous_close["daily"], initial["daily"])
        self.assertEqual(previous_close["counts"]["awaiting_close"], 1)
        self.at(13, 16)
        partial = self.report(strategy)
        basis = (2 * initial_cost * 100 + 300) // 600
        realized = first["amount"] - first["fee"] - basis
        self.assertEqual((partial["rounds"][0]["remaining_cost"], partial["summary"]["realized"],
                          partial["summary"]["unrealized"]), (initial_cost - basis, realized, 200 * 1010 - initial_cost + basis))
        self.assertEqual(partial["daily"][:-1], initial["daily"])
        next_plan = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual(next_plan["orders"][0]["last_fill_id"], first["fill_id"])
        self.at(16, 9, 31)
        quote = {**self.quote(symbol, previous=10.1, price=10.1), "bid": [{"price": 10.15, "size": 900}]}
        last = self.book_match(strategy, next_plan, quote)["outcome"][0]
        self.assertEqual((last["state"], last["quantity"], last["remaining_quantity"]), ("filled", 200, 0))
        self.assertFalse(self.strategies.managed_lots(strategy))
        self.at(16, 16)
        final = self.report(strategy)
        net = first["amount"] + last["amount"] - first["fee"] - last["fee"] - initial_cost
        self.assertEqual(final["summary"]["pnl"], net)
        self.assertEqual((final["counts"]["filled"], final["counts"]["partial"], final["issues"]), (3, 2, []))
        self.assertEqual(final["counts"]["fees"], buy["fee"] + first["fee"] + last["fee"])
        self.assertEqual([r["fill_id"] for r in final["rounds"][0]["sales"]], [first["fill_id"], last["fill_id"]])
        self.assertEqual(final["daily"][:-1], partial["daily"])
        self.assertEqual(self.paper.snapshot(self.owner, self.account)["wallets"][0]["cash"], 20_000_000 + net)

    def test_book_fills_require_timestamped_quote_and_reconciled_remainder(self):
        body = {"symbol": SYMBOLS[0], "side": "buy", "quantity": 100, "price": "10", "request_id": str(uuid4())}
        with self.assertRaisesRegex(ValueError, "开盘快照"):
            trade_fields(body, None, book_ioc=True)
        strategy, plan, _ = self.partial_buy()
        stored = self.strategies.plan(strategy, plan["id"])
        outcome = json.loads(stored["outcome"])
        outcome[0]["remaining_quantity"] += 1
        with self.paper.db:
            self.paper.db.execute("UPDATE paper_strategy_plans SET outcome=? WHERE id=?", (json.dumps(outcome), plan["id"]))
        self.at(10, 16)
        report = self.report(strategy)
        self.assertIn("成交回执与账户台账不符", [entry["reason"] for entry in report["issues"]])
        self.assertIsNone(report["summary"]["pnl"])

    def test_control_change_during_quote_fetch_invalidates_review_and_resume_rechecks_current_plan(self):
        strategy = self.deploy()
        plan = self.ok(self.post(f"/{strategy}/plans"))
        path = f"/{strategy}/plans/{plan['id']}"
        initial = self.control_state()
        self.assertEqual((initial["orders"], initial["paused_by"], initial["events"]), (1, None, []))
        pause = self.control_body("pause", initial, "盘前复核")
        self.at(10, 9, 31)

        async def pause_during_fetch(client, symbols):
            self.ok(self.post("/controls", pause))
            return {SYMBOLS[0]: self.quote(SYMBOLS[0])}

        with patch("firewatch_paper_strategy.fetch_quotes", new=pause_during_fetch):
            self.assertEqual(self.post(path + "/execute").status_code, 409)
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["fills"])
        state = self.control_state()
        self.assertEqual([row["reason"] for row in state["events"]], ["盘前复核"])
        paused = self.ok(self.client.get("/api/paper/strategies" + path, params=self.params, headers=self.headers))
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock()) as fetch:
            preview = self.ok(self.post(path + "/preview", {"revision": paused["revision"]}))["orders"][0]
            self.assertEqual((preview["state"], preview["control_id"]), ("blocked", state["paused_by"]))
            fetch.assert_not_awaited()
        self.assertEqual(self.ok(self.post("/controls", pause)), state["events"][0])
        self.assertEqual(self.post("/controls", self.control_body("resume", initial)).status_code, 409)
        self.ok(self.post("/controls", self.control_body("resume", state)))
        self.assertIsNone(self.control_state()["paused_by"])
        self.assertEqual(self.post(path + "/execute", {"revision": paused["revision"]}).status_code, 409)
        current = self.ok(self.client.get("/api/paper/strategies" + path, params=self.params, headers=self.headers))
        self.assertEqual(self.execute_plan(strategy, current, {SYMBOLS[0]: self.quote(SYMBOLS[0])})[0]["state"], "filled")

    def test_paused_account_allows_partial_exit_and_records_blocked_buy(self):
        strategy, _, buy = self.partial_buy()
        self.at(12, 16)
        order = {"reference": 10.05, "level": 9.8, "reason": "持仓期限"}
        orders = [{**order, "id": str(uuid4()), "symbol": buy["symbol"], "side": "sell", "buy_id": buy["fill_id"]},
                  {**order, "id": str(uuid4()), "symbol": SYMBOLS[1], "side": "buy", "rank": 1}]
        event = self.ok(self.post("/controls", self.control_body("pause")))
        plan = self.strategies.save_plan(strategy, "2026-11-12", "2026-11-13", {"orders": orders, "capital": 20_000_000})
        self.at(13, 9, 31)
        quote = {**self.quote(buy["symbol"], previous=10.05, price=10.05), "bid": [{"price": 10.1, "size": 100}]}
        result = self.book_match(strategy, plan, quote)["outcome"]
        self.assertEqual([(result[0]["state"], result[0]["quantity"]), (result[1]["state"], result[1]["control_id"])],
                         [("partial", 100), ("blocked", event["seq"])])
        self.assertEqual(self.trail(strategy, plan["id"], orders[1]["id"])[-1]["order"]["control_id"], event["seq"])
        self.assertEqual(self.paper.snapshot(self.owner, self.account)["positions"][0]["quantity"], 200)

    def test_bulk_cancel_is_account_scoped_atomic_and_retry_cannot_cancel_later_plans(self):
        ids = [self.deploy("all"), self.deploy()]
        plans = [self.ok(self.post(f"/{sid}/plans")) for sid in ids]
        initial = self.control_state()
        self.assertEqual((initial["plans"], initial["orders"]), (2, 3))
        body = self.control_body("cancel_pending", initial, "统一重审")
        self.assertEqual(self.post("/controls", body, account="other").status_code, 409)
        other = self.ok(self.client.get("/api/paper/strategies/controls", params=self.params,
                                        headers={"X-FireWatch-Client": str(uuid4())}))
        self.assertEqual((other["orders"], other["events"]), (0, []))
        with patch("firewatch_paper_orders.revise_plan", side_effect=RuntimeError("index interrupted")):
            with self.assertRaisesRegex(RuntimeError, "index interrupted"):
                self.post("/controls", body)
        self.assertEqual(self.control_state(), initial)
        order = plans[0]["orders"][0]["id"]
        self.ok(self.post(f"/{ids[0]}/plans/{plans[0]['id']}/orders/{order}/cancel"))
        self.assertEqual(self.post("/controls", body).status_code, 409)
        body = self.control_body("cancel_pending", reason="统一重审")
        event = self.ok(self.post("/controls", body))
        self.assertEqual((event["orders"], event["plans"], self.control_state()["orders"]), (2, 2, 0))
        for sid, plan in zip(ids, plans):
            for row in plan["orders"]:
                cancelled = self.trail(sid, plan["id"], row["id"])[-1]["order"]
                self.assertEqual(cancelled["state"], "cancelled")
                if row["id"] != order:
                    self.assertEqual((cancelled["control_id"], cancelled["cancel_reason"]), (event["seq"], "统一重审"))
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["fills"])
        self.at(10, 16)
        self.strategies.save_plan(ids[0], "2026-11-10", "2026-11-11", {"orders": [{**plans[0]["orders"][0],
                                  "id": str(uuid4())}], "capital": 20_000_000})
        self.app.state.paper_strategies = PaperStrategies(self.paper)
        self.assertEqual(self.ok(self.post("/controls", body)), event)
        self.assertEqual((self.control_state()["orders"], self.control_state()["events"]), (1, [event]))
        self.assertEqual(self.post("/controls", {**body, "reason": "其他操作"}).status_code, 409)
        self.at(11, 9, 45)
        self.assertEqual(self.control_state()["orders"], 0)

    def test_control_audit_pages_and_account_deletion(self):
        for n in range(22):
            self.ok(self.post("/controls", self.control_body("pause" if n % 2 == 0 else "resume")))
        first = self.control_state()
        second = self.control_state(before=first["next_before"])
        events = first["events"] + second["events"]
        self.assertEqual([row["seq"] for row in events], list(range(22, 0, -1)))
        self.assertIsNone(second["next_before"])
        self.assertEqual(self.client.get("/api/paper/strategies/controls", params={**self.params, "before": -1},
                                         headers=self.headers).status_code, 422)
        with self.paper.db:
            self.strategies.delete_account(self.owner, self.account)
        self.assertEqual((self.control_state()["events"], self.control_state()["revision"]), ([], 0))

    def test_registered_control_audit_and_commands_require_the_account_owners_session(self):
        self.app.include_router(identity_router)
        path = "/api/paper/strategies/controls"
        with TestClient(self.app) as first, TestClient(self.app) as second:
            accounts = []
            for client, name in [(first, "风控甲"), (second, "风控乙")]:
                created = client.post("/api/identity/register", json={"username": name, "password": "test-password", "broker": "测试证券"})
                self.assertEqual(created.status_code, 201, created.text)
                session = self.ok(client.get("/api/identity/session"))
                accounts.append({"account": session["accounts"][0]["id"]})
            state = self.ok(first.get(path, params=accounts[0]))
            body = self.control_body("pause", state, "甲账户备注")
            self.ok(first.post(path, params=accounts[0], json=body))
            self.assertEqual(second.get(path, params=accounts[0]).status_code, 404)
            self.assertEqual(second.post(path, params=accounts[0], json=body).status_code, 404)
            self.assertEqual(self.client.get(path, params=accounts[0], headers=self.headers).status_code, 401)
            own = self.ok(second.get(path, params=accounts[1]))
            self.assertEqual((own["paused_by"], own["events"]), (None, []))

    def test_book_unfilled_outside_limit_invalid_and_no_future_depth(self):
        strategy = self.deploy()
        plan = self.ok(self.post(f"/{strategy}/plans"))
        symbol = SYMBOLS[0]
        self.at(10, 9, 31)
        quote = self.quote(symbol, volume=10**9)
        options = [({}, "blocked"), ({"ask": [None]}, "blocked"), ({"ask": [{"price": 10.2, "size": .5}]}, "blocked"),
                   ({"ask": [{"price": 10.2, "size": 99}]}, "unfilled"),
                   ({"ask": [{"price": 10.31, "size": 10000}, {"price": 10.20, "size": 9000}]}, "unfilled")]
        for book, expected in options:
            with self.subTest(book=book):
                row = self.book_match(strategy, plan, {**quote, **book}, "preview")["orders"][0]
                self.assertEqual(row["state"], expected)
        path = f"/{strategy}/plans/{plan['id']}"
        self.assertEqual(self.post(path + "/execute", {"matching": {}}).status_code, 422)
        snapshot = self.paper.snapshot(self.owner, self.account)
        row = self.book_match(strategy, plan, {**quote, **options[-1][0]})["outcome"][0]
        self.assertEqual((row["state"], row["quantity"], row["remaining_quantity"], row["fee"]), ("unfilled", 0, 1900, 0))
        self.assertEqual(snapshot, self.paper.snapshot(self.owner, self.account))
        self.at(10, 16)
        self.assertEqual(self.trail(strategy, plan["id"], row["id"])[-1]["state"], "unfilled")
        self.assertEqual(self.orders(strategy, state="expired")["items"], [])
        self.assertEqual(self.report(strategy)["counts"]["unfilled"], 1)

    def test_book_cannot_consume_a_quote_later_than_confirmation_or_at_the_deadline(self):
        strategy = self.deploy()
        plan = self.ok(self.post(f"/{strategy}/plans"))
        symbol = SYMBOLS[0]
        level = {"ask": [{"price": 10.25, "size": 100}]}
        before_close = self.at(10, 9, 44).replace(second=59)
        for at in (self.at(10, 9, 31), before_close):
            self.now.return_value = at
            current = {**self.quote(symbol), **level}
            valid = self.book_match(strategy, plan, current, "preview")["orders"][0]
            self.assertEqual(valid["state"], "partial_ready")
            future = {**current, "as_of": (at + timedelta(seconds=2)).isoformat()}
            blocked = self.book_match(strategy, plan, future, "preview")["orders"][0]
            self.assertIn("晚于确认时点", blocked["blocked_reason"])
        receipt = self.book_match(strategy, plan, future)["outcome"][0]
        self.assertEqual(receipt["state"], "blocked")
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["fills"])

    def test_same_account_cannot_reuse_depth_with_equivalent_timestamp_or_after_retry(self):
        second = self.deploy("all")
        second_plan = self.ok(self.post(f"/{second}/plans"))
        strategy, plan, buy = self.partial_buy()
        symbol = buy["symbol"]
        self.paper.fill(self.owner, self.account, {"request_id": str(uuid4()), "symbol": symbol, "side": "sell",
                       "quantity": buy["quantity"], "price": "10.25"}, None)
        quote = {**self.quote(symbol), "as_of": "2026-11-10T01:31:00+00:00", "ask": [{"price": 10.25, "size": 350}]}
        preview = self.book_match(second, second_plan, quote, "preview")["orders"][0]
        self.assertEqual((preview["state"], preview["book"]["used_shares"], preview["book"]["available_shares"]),
                         ("unfilled", 300, 50))
        earlier = self.book_match(second, second_plan, {**quote, "as_of": "2026-11-10T01:30:59+00:00"}, "preview")["orders"][0]
        self.assertIn("早于", earlier["blocked_reason"])
        self.at(10, 9, 32)
        filled = self.book_match(second, second_plan, {**quote, "as_of": "2026-11-10T01:32:00+00:00"}, "preview")["orders"][0]
        self.assertEqual((filled["state"], filled["book"]["used_shares"]), ("partial_ready", 0))
        self.assertEqual(len(self.trail(strategy, plan["id"], buy["id"])), 2)

    def test_manual_intervention_after_partial_sale_preserves_realized_and_releases_strategy_control(self):
        strategy, _, buy = self.partial_buy()
        symbol = buy["symbol"]
        self.at(12, 16)
        plan = self.ok(self.post(f"/{strategy}/plans"))
        self.at(13, 9, 31)
        quote = {**self.quote(symbol, previous=10.05, price=10.05), "bid": [{"price": 10.1, "size": 100}]}
        sale = self.book_match(strategy, plan, quote)["outcome"][0]
        manual_id = self.paper.record_fill(self.owner, self.account, {"request_id": str(uuid4()), "symbol": symbol,
                                         "side": "sell", "quantity": 100, "price": "10.10"})
        with self.paper.db:
            self.paper.db.execute("UPDATE paper_fills SET filled_at='2026-11-13T10:00:00+08:00' WHERE id=?", (manual_id,))
        self.at(13, 16)
        report = self.report(strategy)
        realized = self.paper.fill_record(self.owner, self.account, sale["fill_id"])["realized"]
        self.assertEqual((report["summary"]["realized"], report["summary"]["pnl"], report["rounds"][0]["state"]),
                         (realized, None, "intervened"))
        plan = self.ok(self.post(f"/{strategy}/plans"))
        self.assertFalse(any(row["side"] == "sell" for row in plan["orders"]))
        self.assertTrue(any("其他成交" in row["reason"] for row in plan["skipped"]))

    def test_book_risk_caps_at_limit_and_marks_actual_quantity_and_cash(self):
        strategy, _ = self.exposure_strategy({"stock_exposure_pct": 5})
        plan = self.ok(self.post(f"/{strategy['id']}/plans"))
        self.at(10, 9, 31)
        quote = {**self.quote(SYMBOLS[0]), "ask": [{"price": 9.5, "size": 300}]}
        forecast = self.book_match(strategy["id"], plan, quote, "preview")["orders"][0]
        self.assertEqual((forecast["requested_quantity"], forecast["risk"]["approved_quantity"]), (900, 900))
        fill = self.book_match(strategy["id"], plan, quote)["outcome"][0]
        risk = fill["risk"]
        self.assertEqual(risk, forecast["risk"])
        self.assertEqual((risk["matched_amount"], risk["matched_open_value"]), (285000, 309000))
        self.assertEqual(risk["nav_after"], 20_000_000 + 24000 - fill["fee"])
        self.assertEqual(risk["limits"][0]["after"], 309000)
        self.assertLessEqual(risk["limits"][0]["after"], risk["limits"][0]["ceiling"])

    def test_partially_exited_symbol_still_blocks_reentry_in_same_batch(self):
        strategy, _, buy = self.partial_buy()
        self.at(12, 16)
        order = {"symbol": buy["symbol"], "reference": 10.05, "level": 9.8, "reason": "持仓期限"}
        orders = [{**order, "id": str(uuid4()), "side": "sell", "buy_id": buy["fill_id"]},
                  {**order, "id": str(uuid4()), "side": "buy", "rank": 1}]
        plan = self.strategies.save_plan(strategy, "2026-11-12", "2026-11-13", {"orders": orders, "capital": 20_000_000})
        self.at(13, 9, 31)
        quote = {**self.quote(buy["symbol"], previous=10.05, price=10.05),
                 "bid": [{"price": 10.1, "size": 100}], "ask": [{"price": 10.05, "size": 300}]}
        rows = self.book_match(strategy, plan, quote)["outcome"]
        self.assertEqual([row["state"] for row in rows], ["partial", "blocked"])
        self.assertIn("已有同股持仓", rows[1]["blocked_reason"])
        self.assertEqual(self.paper.snapshot(self.owner, self.account)["positions"][0]["quantity"], 200)

    def test_preview_reads_only_and_matches_real_and_replay_at_the_same_open(self):
        strategy, replay = self.exposure_strategy({"group_exposure_pct": 5, "position_pct": 15})
        self.assertEqual(strategy["sizing_rules"]["position_pct"], 15)
        base = "/" + strategy["id"] + "/plans"
        plan = self.ok(self.post(base))
        path = base + "/" + plan["id"]
        self.assertEqual(self.post(path + "/preview").status_code, 409)
        self.at(10, 9, 31)
        self.assertEqual(self.post(path + "/preview", account="stranger").status_code, 404)
        before = self.paper.db.total_changes
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value={SYMBOLS[0]: self.quote(SYMBOLS[0])})):
            preview = self.ok(self.post(path + "/preview"))
            self.assertEqual(self.ok(self.post(path + "/preview")), preview)
            self.assertEqual(self.paper.db.total_changes, before)
            actual = self.ok(self.post(path + "/execute"))["outcome"][0]
            self.assertEqual(self.post(path + "/preview").status_code, 409)
            self.assertEqual(self.ok(self.post(path + "/execute"))["outcome"][0], actual)
        forecast = preview["orders"][0]
        self.assertEqual((forecast["state"], actual["state"], actual["quantity"]), ("ready", "filled", 900))
        for field in ("quantity", "fee", "price", "risk", "quote_as_of"):
            self.assertEqual(forecast[field], actual[field])
        self.assertEqual(actual["risk"], replay["fills"][0]["risk"])
        self.assertEqual(actual["fee"], replay["fills"][0]["fees"])
        self.assertEqual(preview["cash_after"], self.paper.snapshot(self.owner, self.account)["wallets"][0]["cash"])

    def test_execution_rechecks_new_holdings_and_missing_marks_stay_retryable_in_preview(self):
        strategy, _ = self.exposure_strategy({"gross_exposure_pct": 5})
        base = "/" + strategy["id"] + "/plans"
        plan = self.ok(self.post(base))
        path = base + "/" + plan["id"]
        self.at(10, 9, 31)
        quotes = {SYMBOLS[0]: self.quote(SYMBOLS[0])}
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value=quotes)):
            self.assertEqual(self.ok(self.post(path + "/preview"))["orders"][0]["quantity"], 900)
        self.manual_buy(SYMBOLS[1], 500)
        self.paper.fund(self.owner, "second", "CNY", 1_000_000)
        self.manual_buy(THIRD, account="second")
        fetch = AsyncMock(return_value=quotes)
        with patch("firewatch_paper_strategy.fetch_quotes", new=fetch):
            before = self.paper.db.total_changes
            blocked = self.ok(self.post(path + "/preview"))["orders"][0]
            self.assertEqual(blocked["risk"]["missing_marks"], [{"symbol": SYMBOLS[1], "reason": "未收到腾讯财经开盘行情"}])
            self.assertEqual(fetch.await_args.args[1], set(SYMBOLS))
            quotes[SYMBOLS[1]] = self.quote(SYMBOLS[1], previous=10.4, price=10)
            clear = self.ok(self.post(path + "/preview"))["orders"][0]
            self.assertEqual((clear["quantity"], clear["risk"]["market_before"]), (400, 500_000))
            self.assertEqual(self.paper.db.total_changes, before)
        # A manual buy committed while the quote request was in flight must enter the final transaction's wallet.
        async def change_wallet(client, symbols):
            self.manual_buy(THIRD)
            return quotes
        with patch("firewatch_paper_strategy.fetch_quotes", new=change_wallet):
            actual = self.ok(self.post(path + "/execute"))["outcome"][0]
        self.assertEqual((actual["state"], actual["risk"]["missing_marks"][0]["symbol"]), ("blocked", THIRD))
        self.assertTrue(all(fill["symbol"] != SYMBOLS[0] for fill in self.paper.snapshot(self.owner, self.account)["fills"]))

    def test_sell_releases_exposure_and_can_proceed_independently_of_an_unpriced_manual_lot(self):
        body = sample()
        for basis, rows in body["dataset"]["data"][SYMBOLS[1]].items():
            idx = next(i for i, row in enumerate(rows) if row["date"] == "2026-11-10")
            rows[idx] = bar("2026-11-10", 10.3, 11.2, 400)
            self.warehouse.upsert(SYMBOLS[1], basis, [{**rows[idx], "time": rows[idx]["date"]}], "tencent")
        strategy, replay = self.exposure_strategy({"gross_exposure_pct": 5, "hold_sessions": 1}, body)
        sid = strategy["id"]
        first = self.ok(self.post(f"/{sid}/plans"))
        self.at(10, 9, 31)
        self.execute_plan(sid, first, {SYMBOLS[0]: self.quote(SYMBOLS[0])})
        self.at(10, 16)
        second = self.ok(self.post(f"/{sid}/plans"))
        path = f"/{sid}/plans/{second['id']}"
        self.assertEqual([(o["symbol"], o["side"]) for o in second["orders"]], list(zip(SYMBOLS, ("sell", "buy"))))
        self.at(11, 9, 31)
        quotes = {SYMBOLS[0]: self.quote(SYMBOLS[0], price=10.2, previous=10.2),
                  SYMBOLS[1]: self.quote(SYMBOLS[1], price=10.2, previous=11.2), THIRD: self.quote(THIRD, price=10, previous=10)}
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value=quotes)):
            sell, buy = self.ok(self.post(path + "/preview"))["orders"]
            self.assertEqual((sell["state"], buy["state"], buy["risk"]["holdings"]), ("ready", "ready", []))
            self.assertEqual(buy["risk"], replay["fills"][2]["risk"])
            self.manual_buy(THIRD)
            prior_bar = {**bar("2026-11-10"), "time": "2026-11-10"}
            self.research.warehouse_page.return_value = ([prior_bar], "qfq")
            before = self.paper.db.total_changes
            sell, buy = self.ok(self.post(path + "/preview"))["orders"]
            self.assertEqual((sell["state"], buy["state"]), ("ready", "blocked"))
            self.assertEqual(buy["risk"]["missing_marks"], [{"symbol": THIRD, "reason": "缺少信号日不复权收盘价"}])
            self.assertEqual(self.paper.db.total_changes, before)
            self.research.warehouse_page.return_value = ([prior_bar], "raw")
            sell, buy = self.ok(self.post(path + "/execute"))["outcome"]
            self.assertEqual((sell["state"], buy["state"]), ("filled", "filled"))
            self.assertEqual([(h["symbol"], h["value"]) for h in buy["risk"]["holdings"]], [(THIRD, 100000)])
            self.assertEqual(buy["risk"]["limits"][0]["before"], 100000)

    def test_registered_accounts_use_their_own_current_fee_when_confirming_exposure(self):
        self.app.include_router(identity_router)
        auth = "/api/identity"
        registration = self.client.post(auth + "/register", json={"username": "开仓预检", "password": "test-password",
                                                                   "broker": "测试证券"})
        self.assertEqual(registration.status_code, 201, registration.text)
        session = self.ok(self.client.get(auth + "/session"))
        self.owner, self.account = "user:" + session["user"]["id"], session["accounts"][0]["id"]
        self.params = {"account": self.account}
        self.headers = {"X-FireWatch-Client": self.owner}
        self.paper.fund(self.owner, self.account, "CNY", 20_000_000)
        strategy, _ = self.exposure_strategy({"stock_exposure_pct": 10})
        base = "/" + strategy["id"] + "/plans"
        plan = self.ok(self.post(base))
        path = base + "/" + plan["id"]
        self.at(10, 9, 31)
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value={SYMBOLS[0]: self.quote(SYMBOLS[0], price=10)})):
            reviewed = self.ok(self.post(path + "/preview"))["orders"][0]
            self.assertEqual((reviewed["quantity"], reviewed["fee"]), (2000, 0))
            self.ok(self.client.put(auth + "/accounts/" + self.account + "/fees", json={"minimum": 500, "buy_bps": 0, "sell_bps": 0}))
            actual = self.ok(self.post(path + "/execute"))["outcome"][0]
        self.assertEqual((actual["quantity"], actual["fee"], actual["risk"]["nav_after"]), (1900, 500, 19_999_500))

    def test_compare_on_same_snapshot_and_keep_deployed_rules_when_new_version_is_published(self):
        self.app.include_router(portfolio_router)
        client = self.client
        path = "/api/research/portfolio-backtests"
        def post(url, body):
            return self.ok(client.post(path + url, json=body, params=self.params, headers=self.headers))
        family = str(uuid4())
        first = post("/definitions", {"id": family, "base_revision": 0, "name": "港口", "spec": {
            "entry_day": "mon", "rules": {"position_pct": 5, "hold_sessions": 1, "minimum_commission": 1200, "slippage_bps": 8}}})
        ref = {"id": family, "revision": first["revision"]}
        base = self.run
        compared = post("/" + base["id"] + "/compare-version", {"definition": ref, "baseline_variant": "top"})
        self.assertEqual(compared["comparison_base"]["stats"], base["variants"][1]["stats"])
        self.assertEqual(compared["comparison_base"]["run"], base["id"])
        self.assertEqual(compared["coverage"], base["coverage"])
        self.assertEqual(compared["variants"][1]["fills"][0]["quantity"], 900)
        plan = self.ok(self.post("", {"run": compared["id"], "variant": "top"}))
        self.assertEqual(plan["definition"], {**ref, "name": "港口"})
        self.assertEqual(self.post("", {"run": compared["id"], "variant": "all"}).status_code, 422)
        # Superseding a version does not mutate the frozen backtest, its deployment or its account scope.
        post("/definitions", {"id": family, "base_revision": 1, "name": "港口",
                              "spec": {"plan": {"criteria": {"min_rvol": 20}}}})
        strategy = plan["id"]
        entry = self.ok(self.post(f"/{strategy}/plans"))
        self.at(10, 9, 31)
        buy = self.execute_plan(strategy, entry, {SYMBOLS[0]: self.quote(SYMBOLS[0])})[0]
        self.at(10, 16)
        exit_plan = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual(exit_plan["orders"][0]["reason"], "持满 1 个交易日")
        self.at(11, 9, 31)
        sell = self.execute_plan(strategy, exit_plan, {SYMBOLS[0]: self.quote(SYMBOLS[0], price=10.2, previous=10.2)})[0]
        for received, expected in zip((buy, sell), compared["variants"][1]["fills"], strict=True):
            self.assertEqual((received["quantity"], received["fee"]), (expected["quantity"], expected["fees"]))
        self.assertTrue(post("/" + compared["id"] + "/verify", {})["verified"])
        with TestClient(self.app) as stranger:
            denied = stranger.post(path + "/" + base["id"] + "/compare-version", params=self.params,
                                   headers={"X-FireWatch-Client": str(uuid4())}, json={"definition": ref, "baseline_variant": "top"})
            self.assertEqual(denied.status_code, 404)

    def test_blocked_sell_is_still_planned_after_the_price_recovers(self):
        self.app.include_router(portfolio_router)
        path = "/api/research/portfolio-backtests"
        def post(url, body):
            return self.ok(self.client.post(path + url, json=body, params=self.params, headers=self.headers))
        family = str(uuid4())
        post("/definitions", {"id": family, "base_revision": 0, "name": "延续风险退出",
                              "spec": {"rules": {"hold_sessions": 60}}})
        body = sample()
        for basis in ("raw", "qfq"):
            bars = body["dataset"]["data"][SYMBOLS[0]][basis]
            for row in bars:
                if row["date"] == "2026-11-10":
                    row.update(close=10.05, low=10)
                elif row["date"] == "2026-11-11":
                    row.update(open=9, low=9, close=10.5, high=10.6)
            self.warehouse.upsert(SYMBOLS[0], basis, [{**r, "time": r["date"]} for r in bars], "tencent")
        run = post("", {**body, "definition": {"id": family, "revision": 1}})
        strategy = self.ok(self.post("", {"run": run["id"], "variant": "top"}))["id"]
        entry = self.ok(self.post(f"/{strategy}/plans"))
        self.at(10, 9, 31)
        self.execute_plan(strategy, entry, {SYMBOLS[0]: self.quote(SYMBOLS[0])})
        self.at(10, 16)
        stop = self.ok(self.post(f"/{strategy}/plans"))
        self.at(11, 9, 31)
        blocked = self.execute_plan(strategy, stop, {SYMBOLS[0]: self.quote(SYMBOLS[0], price=9, previous=10.05)})[0]
        self.assertEqual(blocked["blocked_reason"], "触及模拟开盘保护")
        self.at(11, 16)
        retry = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual((retry["orders"][0]["reference"], retry["orders"][0]["exit_signal_day"]), (10.5, "2026-11-10"))
        self.at(12, 9, 31)
        sold = self.execute_plan(strategy, retry, {SYMBOLS[0]: self.quote(SYMBOLS[0], price=10.2, previous=10.5)})[0]
        self.assertEqual((sold["state"], sold["side"], sold["reason"]), ("filled", "sell", "收盘跌回突破位"))
        self.assertEqual(run["variants"][1]["fills"][-1]["date"], "2026-11-12")

    def test_performance_reconciles_paid_fees_realized_profit_and_close_drawdown(self):
        strategy, entry, buy = self.enter_strategy()
        before_close = self.report(strategy)
        self.assertEqual((before_close["as_of"], before_close["counts"]["awaiting_close"], before_close["rounds"]),
                         ("2026-11-09", 1, []))
        self.at(10, 16)
        opened = self.report(strategy)
        position = opened["rounds"][0]
        cost = buy["quantity"] * 1030 + buy["fee"]
        self.assertEqual((position["buy_plan"], position["buy_id"], position["cost"]), (entry["id"], buy["fill_id"], cost))
        self.assertEqual(position["market_value"], buy["quantity"] * 1020)
        self.assertEqual(opened["summary"]["pnl"], position["market_value"] - cost)
        self.at(12, 16)
        exit_plan = self.ok(self.post(f"/{strategy}/plans"))
        self.at(13, 9, 31)
        sell = self.execute_plan(strategy, exit_plan, {SYMBOLS[0]: self.quote(SYMBOLS[0], price=10.05, previous=10.05)})[0]
        still_open = self.report(strategy)
        self.assertEqual((still_open["counts"]["awaiting_close"], still_open["summary"]["open"]), (1, 1))
        self.at(13, 16)
        report = self.report(strategy)
        position = report["rounds"][0]
        actual = self.paper.fill_record(self.owner, self.account, sell["fill_id"])
        self.assertEqual((position["sell_plan"], position["sell_id"], position["state"]), (exit_plan["id"], actual["id"], "closed"))
        self.assertEqual(report["counts"]["fees"], buy["fee"] + sell["fee"])
        self.assertEqual(actual["realized"], actual["amount"] - actual["fee"] - cost)
        summary = report["summary"]
        self.assertEqual((summary["pnl"], summary["realized"], summary["unrealized"]), (actual["realized"], actual["realized"], 0))
        self.assertEqual((summary["open"], summary["closed"], summary["complete_days"]), (0, 1, 4))
        self.assertEqual((summary["drawdown"], summary["trough_day"]), (-actual["realized"], "2026-11-13"))

    def test_missing_valuation_and_corporate_action_never_flatten_the_drawdown(self):
        strategy, _, _ = self.enter_strategy()
        original = self.warehouse.rows(SYMBOLS[0], "raw", "2026-11-11", "2026-11-11")
        self.warehouse.prune(SYMBOLS[0], "raw", "2026-11-11")
        self.at(11, 16)
        gap = self.report(strategy)
        self.assertEqual((gap["summary"]["marked"], gap["summary"]["unrealized"], gap["summary"]["drawdown"]), (0, None, None))
        self.assertEqual(gap["rounds"][0]["mark_reason"], "缺当日收盘价")
        self.at(12, 16)
        recovered = self.report(strategy)
        self.assertIsNotNone(recovered["summary"]["pnl"])
        self.assertIsNone(recovered["summary"]["drawdown"])
        self.assertEqual(recovered["summary"]["complete_days"], 2)
        self.assertIsNone(recovered["daily"][1]["pnl"])
        adjusted = self.warehouse.rows(SYMBOLS[0], "qfq", "2026-11-12", "2026-11-12")[0]
        for field in ("open", "high", "low", "close"):
            adjusted[field] -= 0.2
        self.warehouse.upsert(SYMBOLS[0], "qfq", [adjusted], "tencent")
        self.warehouse.upsert(SYMBOLS[0], "raw", original, "tencent")
        action = self.report(strategy)
        self.assertIsNone(action["rounds"][0]["market_value"])
        self.assertEqual(action["rounds"][0]["mark_reason"], "公司行动待核对")
        self.at(13, 16)
        following = self.report(strategy)
        self.assertEqual(following["rounds"][0]["adjustment_change_day"], "2026-11-12")
        self.assertIsNone(following["summary"]["unrealized"])
        later_plan = self.ok(self.post(f"/{strategy}/plans"))
        self.assertFalse(any(order["side"] == "sell" for order in later_plan["orders"]))
        self.assertTrue(any("复权变化" in row["reason"] for row in later_plan["skipped"]))

    def test_missing_historical_calendar_does_not_remove_an_open_position(self):
        strategy, _, _ = self.enter_strategy()
        calendar = TradingCalendar(None)
        calendar.years = {2027: set()}
        self.app.state.station_history.calendar = calendar
        self.now.return_value = datetime(2027, 1, 4, 16, tzinfo=CN)
        report = self.report(strategy)
        self.assertEqual(report["missing_calendar_years"], [2026])
        self.assertEqual((report["summary"]["open"], report["summary"]["marked"], report["summary"]["pnl"]), (1, 0, None))
        self.assertIsNone(report["summary"]["drawdown"])

    def test_manual_handoff_is_dated_and_excluded_from_strategy_pnl(self):
        strategy, entry, buy = self.enter_strategy()
        day = self.at(11, 16, 30)
        with patch("firewatch_paper.datetime", wraps=datetime) as clock:
            clock.now.return_value = day
            account = self.paper.fill(self.owner, self.account, {"request_id": str(uuid4()), "symbol": SYMBOLS[0],
                "side": "sell", "quantity": 100, "price": "12", "fee": "5", "anchor": f"strategy:{strategy}:{entry['id']}"}, None)
        manual_id = account["fills"][0]["id"]
        self.assertEqual(self.report(strategy)["rounds"][0]["state"], "open")
        self.at(12, 16)
        report = self.report(strategy)
        self.assertEqual(report["counts"]["filled"], 1)
        self.assertEqual(report["counts"]["fees"], buy["fee"])
        self.assertEqual((report["summary"]["realized"], report["summary"]["pnl"], report["summary"]["drawdown"]), (0, None, None))
        self.assertEqual((report["rounds"][0]["other_fill"], report["rounds"][0]["ended"]), (manual_id, "2026-11-12"))
        for owner, account_id in [(str(uuid4()), self.account), (self.owner, "another-account")]:
            response = self.client.get(f"/api/paper/strategies/{strategy}/performance", params={"account": account_id},
                                       headers={"X-FireWatch-Client": owner})
            self.assertEqual(response.status_code, 404)

    def test_two_strategies_in_a_shared_wallet_attribute_only_their_own_fills(self):
        first, second = self.deploy(), self.deploy("all")
        plans = [self.ok(self.post(f"/{strategy}/plans")) for strategy in (first, second)]
        self.at(10, 9, 31)
        quotes = {SYMBOLS[0]: self.quote(SYMBOLS[0]), SYMBOLS[1]: self.quote(SYMBOLS[1], previous=10.4)}
        self.execute_plan(first, plans[0], quotes)
        self.execute_plan(second, plans[1], quotes)
        self.at(10, 16)
        for index, strategy in enumerate((first, second)):
            report = self.report(strategy)
            self.assertEqual((report["counts"]["filled"], report["counts"]["blocked"]), (1, index))
            self.assertEqual([row["symbol"] for row in report["rounds"]], [SYMBOLS[index]])
            self.assertEqual(report["summary"]["pnl"], report["rounds"][0]["unrealized"])

    def test_expired_orders_and_reused_requests_do_not_become_strategy_fills(self):
        strategy, alternative = self.deploy(), self.deploy("all")
        plan = self.ok(self.post(f"/{strategy}/plans"))
        self.ok(self.post(f"/{alternative}/plans"))
        self.paper.fill(self.owner, self.account, {"request_id": plan["orders"][0]["id"], "symbol": SYMBOLS[1],
            "side": "buy", "quantity": 100, "price": "10", "fee": "5"}, None)
        self.at(10, 9, 31)
        outcome = self.execute_plan(strategy, plan, {SYMBOLS[0]: self.quote(SYMBOLS[0])})
        self.assertEqual(outcome[0]["state"], "blocked")
        self.assertIn("委托标识", outcome[0]["blocked_reason"])
        self.at(10, 16)
        self.assertEqual(self.report(strategy)["counts"], {"filled": 0, "blocked": 1, "cancelled": 0, "unconfirmed": 0,
                                                            "awaiting_close": 0, "fees": 0})
        self.assertEqual(self.report(alternative)["counts"]["unconfirmed"], 2)

    def test_cancel_one_before_open_and_match_only_the_remainder(self):
        sid = self.deploy("all")
        base = f"/{sid}/plans"
        plan = self.ok(self.post(base))
        path = base + "/" + plan["id"]
        first, second = plan["orders"]
        cancel = path + "/orders/" + first["id"] + "/cancel"
        self.assertEqual(self.post(cancel, {"reason": "x"*161}).status_code, 422)
        self.assertEqual(self.post(cancel, {"revision": 99}).status_code, 409)
        self.assertEqual(self.post(cancel, account="elsewhere").status_code, 404)
        old = self.orders(sid)
        self.assertEqual(len(old["items"]), 2)
        wallet = self.paper.snapshot(self.owner, self.account)
        updated = self.ok(self.post(cancel, {"reason": "人工复核"}))
        self.assertEqual(next(row for row in updated["orders"] if row["id"] == first["id"])["cancel_reason"], "人工复核")
        self.assertTrue(updated["can_cancel"])
        self.assertEqual(self.ok(self.post(cancel, {"reason": "重复操作"})), updated)
        self.assertEqual(self.paper.snapshot(self.owner, self.account), wallet)
        self.assertEqual(self.orders(sid, state="pending", through=old["through"], as_of=old["as_of"])["items"], old["items"])
        self.at(10, 9, 31)
        revision = {"revision": updated["revision"]}
        fetch = AsyncMock(return_value={SYMBOLS[1]: self.quote(SYMBOLS[1], previous=10.4)})
        with patch("firewatch_paper_strategy.fetch_quotes", new=fetch):
            self.assertEqual(self.post(path + "/execute").status_code, 409)
            preview = self.ok(self.post(path + "/preview", revision))
            self.assertEqual([o["id"] for o in preview["orders"]], [second["id"]])
            actual = self.ok(self.post(path + "/execute", revision))
            self.assertEqual(fetch.await_args.args[1], {SYMBOLS[1]})
        filled, pulled = actual["outcome"]
        self.assertEqual((filled["id"], filled["state"], pulled["state"]), (second["id"], "filled", "cancelled"))
        self.assertEqual(self.post(path + "/orders/" + second["id"] + "/cancel", revision).status_code, 409)
        self.assertEqual(self.ok(self.post(cancel))["outcome"], actual["outcome"])
        self.assertEqual([e["state"] for e in self.trail(sid, plan["id"], first["id"])], ["pending", "cancelled"])
        fill_event = self.trail(sid, plan["id"], second["id"])[-1]
        self.assertEqual((fill_event["state"], fill_event["order"]["fill_id"]), ("filled", filled["fill_id"]))
        self.at(10, 16)
        counts = self.report(sid)["counts"]
        self.assertEqual((counts["cancelled"], counts["filled"], counts["unconfirmed"], counts["fees"]), (1, 1, 0, filled["fee"]))

    def test_cancellation_racing_quote_fetch_cannot_fill_or_expire_a_revoked_order(self):
        sid, alternative = self.deploy(), self.deploy("all")
        plan = self.ok(self.post(f"/{sid}/plans"))
        path = f"/{sid}/plans/{plan['id']}"
        order = plan["orders"][0]["id"]
        self.at(10, 9, 31)
        async def cancel_while_fetching(client, symbols):
            self.strategies.cancel_order(sid, plan["id"], order, None, "复核消息")
            return {SYMBOLS[0]: self.quote(SYMBOLS[0])}
        with patch("firewatch_paper_strategy.fetch_quotes", new=cancel_while_fetching):
            self.assertEqual(self.post(path + "/execute").status_code, 409)
        cancelled = self.ok(self.client.get("/api/paper/strategies" + path, params=self.params, headers=self.headers))
        self.assertTrue(cancelled["all_cancelled"])
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock()) as fetch:
            for operation in ("/preview", "/execute"):
                self.assertEqual(self.post(path + operation, {"revision": cancelled["revision"]}).status_code, 409)
            fetch.assert_not_awaited()
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["fills"])
        self.assertEqual(self.post(f"/{alternative}/plans/{plan['id']}/orders/{order}/cancel").status_code, 404)
        self.at(10, 16)
        row = self.orders(sid, state="cancelled", symbol="600017.SH")["items"][0]
        self.assertEqual((row["id"], row["reason"], row["fill_id"]), (order, "复核消息", None))
        self.assertFalse(self.orders(sid, state="expired")["items"])
        counts = self.report(sid)["counts"]
        self.assertEqual((counts["filled"], counts["blocked"], counts["cancelled"], counts["unconfirmed"]), (0, 0, 1, 0))

    def test_expiry_keeps_its_deadline_and_does_not_change_an_earlier_page_snapshot(self):
        sid = self.deploy()
        plan = self.ok(self.post(f"/{sid}/plans"))
        order = plan["orders"][0]["id"]
        self.at(10, 9, 44)
        page = self.orders(sid, state="pending")
        self.at(10, 9, 45)
        self.assertEqual(self.post(f"/{sid}/plans/{plan['id']}/orders/{order}/cancel").status_code, 409)
        self.assertFalse(self.orders(sid, state="pending")["items"])
        expired = self.orders(sid, state="expired")["items"]
        self.assertEqual([r["id"] for r in expired], [order])
        self.assertEqual(self.orders(sid, state="pending", through=page["through"], as_of=page["as_of"])["items"], page["items"])
        trace = self.trail(sid, plan["id"], order)
        self.assertEqual((trace[-1]["state"], trace[-1]["at"]), ("expired", "2026-11-10T09:45:00+08:00"))
        self.at(10, 16)
        self.assertEqual(self.report(sid)["counts"]["unconfirmed"], 1)

    def test_partial_plan_reranking_remembers_a_cancelled_candidate_across_removal_and_return(self):
        history = freeze_history(*backtest_input(grouped_sample(), CALENDAR, NOW))
        self.run = self.run_store.save(self.owner, self.account, history, compare(history))
        sid = self.deploy()
        day = "2026-11-09"
        row = self.warehouse.rows(SYMBOLS[0], "qfq", day, day)
        self.warehouse.prune(SYMBOLS[0], "qfq", day)
        first = self.ok(self.post(f"/{sid}/plans"))
        cancelled = first["orders"][0]["id"]
        path = f"/{sid}/plans/{first['id']}"
        self.assertEqual(first["orders"][0]["symbol"], SYMBOLS[1])
        self.ok(self.post(path + "/orders/" + cancelled + "/cancel", {"revision": first["revision"]}))
        self.warehouse.upsert(SYMBOLS[0], "qfq", row, "tencent")
        self.at(9, 16, 5)
        self.assertTrue(asyncio.run(run_due_plan(self.app.state, self.now.return_value)))
        second = self.ok(self.post(f"/{sid}/plans"))
        active = second["orders"][0]["id"]
        self.assertEqual([(o["symbol"], o.get("state")) for o in second["orders"]], [(SYMBOLS[0], None), (SYMBOLS[1], "cancelled")])
        self.warehouse.prune(SYMBOLS[0], "qfq", day)
        self.at(9, 16, 10)
        self.assertTrue(asyncio.run(run_due_plan(self.app.state, self.now.return_value)))
        third = self.ok(self.post(f"/{sid}/plans"))
        self.assertTrue(third["all_cancelled"])
        self.assertEqual([o["id"] for o in third["orders"]], [cancelled])
        self.assertEqual([e["state"] for e in self.trail(sid, first["id"], active)], ["pending", "withdrawn"])
        self.assertEqual([e["state"] for e in self.trail(sid, first["id"], cancelled)], ["pending", "cancelled"])
        self.warehouse.upsert(SYMBOLS[0], "qfq", row, "tencent")
        self.at(9, 16, 15)
        self.assertTrue(asyncio.run(run_due_plan(self.app.state, self.now.return_value)))
        last = self.ok(self.post(f"/{sid}/plans"))
        self.assertEqual([o["id"] for o in last["orders"]], [active, cancelled])
        self.assertEqual([e["state"] for e in self.trail(sid, first["id"], active)], ["pending", "withdrawn", "pending"])

    def test_backfill_and_global_history_paging_are_stable_across_cancellation_and_expiry(self):
        sid = self.deploy()
        old_id = str(uuid4())
        batch = [{"id": str(uuid4()), "side": "buy", "symbol": f"sh{600100+i}", "reference": 10, "reason": "旧版计划"}
                 for i in range(35)]
        db = self.paper.db
        with db:
            db.execute("INSERT INTO paper_strategy_plans VALUES (?,?,?,?,?,NULL,NULL)",
                       (old_id, sid, "2026-11-09", "2026-11-10", json.dumps({"orders": batch})))
        PaperStrategies(self.paper)
        writes = db.total_changes
        PaperStrategies(self.paper)
        self.assertEqual(db.total_changes, writes)
        self.assertIsNone(self.trail(sid, old_id, batch[0]["id"])[0]["at"])
        first = self.orders(sid, state="pending", sort="symbol", direction="asc")
        self.assertTrue(first["more"])
        self.assertEqual(len(first["items"]), 30)
        last = batch[-1]["id"]
        self.ok(self.post(f"/{sid}/plans/{old_id}/orders/{last}/cancel"))
        self.at(10, 9, 46)
        other = self.orders(sid, state="pending", sort="symbol", direction="asc", offset=30,
                            through=first["through"], as_of=first["as_of"])
        self.assertFalse(other["more"])
        self.assertEqual([r["id"] for r in first["items"] + other["items"]], [o["id"] for o in batch])
        self.assertEqual(len(self.orders(sid, state="expired", offset=30)["items"]), 4)
        self.assertEqual([o["id"] for o in self.orders(sid, state="cancelled")["items"]], [last])
        with TestClient(self.app) as stranger:
            for url in (f"/{sid}/orders", f"/{sid}/plans/{old_id}/orders/{last}/events"):
                self.assertEqual(stranger.get("/api/paper/strategies" + url, params=self.params,
                                              headers={"X-FireWatch-Client": str(uuid4())}).status_code, 404)

    def test_upgrading_an_executed_plan_reuses_the_original_fill_and_time(self):
        sid, plan, fill = self.enter_strategy()
        db = self.paper.db
        # A pre-journal database has the frozen instruction, actual receipt and wallet ledger.
        with db:
            db.execute("DELETE FROM paper_strategy_order_events WHERE plan=?", (plan["id"],))
        ledger = self.paper.snapshot(self.owner, self.account)
        PaperStrategies(self.paper)
        trace = self.trail(sid, plan["id"], fill["id"])
        self.assertEqual([(e["state"], e["at"]) for e in trace], [("pending", None), ("filled", self.now.return_value.isoformat())])
        self.assertEqual(trace[-1]["order"]["fill_id"], fill["fill_id"])
        self.assertEqual(self.paper.snapshot(self.owner, self.account), ledger)
        self.assertEqual(self.post(f"/{sid}/plans/{plan['id']}/orders/{fill['id']}/cancel").status_code, 409)

    def test_lock_acquired_after_open_cannot_publish_new_instructions(self):
        sid = self.deploy()
        day = "2026-11-09"
        early = datetime(2026, 11, 10, 9, 29, 59, tzinfo=CN)
        self.now.return_value = early
        self.strategies.enqueue(sid, day, "2026-11-10", early)
        job = self.strategies.claim(sid, day, early)
        db = self.paper.db
        def lock_clock(sql):
            if sql == "BEGIN IMMEDIATE":
                self.now.return_value = early + timedelta(seconds=2)
        db.set_trace_callback(lock_clock)
        try:
            pending = {"orders": [{"id": str(uuid4()), "side": "buy", "symbol": SYMBOLS[0]}]}
            self.assertIsNone(self.strategies.save_plan(sid, day, "2026-11-10", pending, job=job))
        finally:
            db.set_trace_callback(None)
        self.assertIsNone(self.strategies.existing(sid, day))
        self.assertFalse(self.orders(sid)["items"])

    def test_dynamic_plan_reloads_as_of_signal_close_and_manages_exits_after_board_retires(self):
        catalog = archived_port(self.paper.db)
        self.app.state.catalog_sync = SimpleNamespace(store=catalog)
        body = {**sample(), "groups": [{"catalog_board": PORT}]}
        history = freeze_history(*backtest_input(body, CALENDAR, NOW, catalog))
        self.run = self.run_store.save(self.owner, self.account, history, compare(history))
        strategy = self.deploy()
        plan = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual((plan["sample"], plan["catalog_membership"][0]["symbols"]), (1, [SYMBOLS[1]]))
        self.assertEqual([row["symbol"] for row in plan["orders"]], [SYMBOLS[1]])
        self.at(10, 9, 31)
        quote = self.quote(SYMBOLS[1], previous=10.4)
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value={SYMBOLS[1]: quote})):
            self.assertEqual(self.ok(self.post(f"/{strategy}/plans/{plan['id']}/execute"))["outcome"][0]["state"], "filled")
        self.at(10, 16)
        next_plan = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual(next_plan["catalog_membership"][0]["symbols"], [SYMBOLS[0]])
        self.assertEqual(next_plan["sample"], 1)
        with patch("firewatch_catalog.timestamp", return_value="2026-11-12T03:00:00+00:00"):
            catalog.replace_directory("gn", [{"code": "pt02000002", "name": "其他"}])
        self.at(12, 16)
        exit_plan = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual((exit_plan["sample"], exit_plan["eligible"], exit_plan["catalog_membership"][0]["listed"]), (0, 0, False))
        self.assertEqual([(row["symbol"], row["side"]) for row in exit_plan["orders"]], [(SYMBOLS[1], "sell")])
        self.at(13, 9, 31)
        sell_quote = self.quote(SYMBOLS[1], previous=10.05, price=10.05)
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value={SYMBOLS[1]: sell_quote})):
            self.assertEqual(self.ok(self.post(f"/{strategy}/plans/{exit_plan['id']}/execute"))["outcome"][0]["state"], "filled")
        self.at(13, 16)
        empty = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual((empty["sample"], empty["orders"], empty["benchmark_source"]), (0, [], None))

    def test_strategy_plan_is_account_scoped_and_executes_only_at_the_next_open_once(self):
        self.assertEqual(self.post("", {"run": self.run["id"], "variant": "top"}, account="wrong").status_code, 404)
        strategy = self.deploy()
        self.assertEqual(self.deploy(), strategy)
        plan = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual(self.ok(self.post(f"/{strategy}/plans"))["id"], plan["id"])
        link = f"/api/paper/strategies/{strategy}/plans/{plan['id']}"
        self.assertEqual(self.ok(self.client.get(link, params=self.params, headers=self.headers))["id"], plan["id"])
        self.assertEqual(self.client.get(link, params={"account": "wrong"}, headers=self.headers).status_code, 404)
        self.assertEqual((plan["signal_day"], plan["execution_day"]), ("2026-11-09", "2026-11-10"))
        self.assertEqual([row["symbol"] for row in plan["orders"]], [SYMBOLS[0]])
        self.assertEqual([row["symbol"] for row in plan["skipped"]], [SYMBOLS[1]])
        endpoint = f"/{strategy}/plans/{plan['id']}/execute"
        self.assertEqual(self.post(endpoint).status_code, 409)
        self.assertEqual(self.post(endpoint, account="wrong").status_code, 404)
        self.at(10, 9, 31)
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value={})):
            self.assertEqual(self.post(endpoint).status_code, 502)
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["fills"])
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value={SYMBOLS[0]: self.quote(SYMBOLS[0])})) as quotes:
            completed = self.ok(self.post(endpoint))
            self.assertEqual(self.ok(self.post(endpoint)), completed)
            quotes.assert_awaited_once()
        recorded = self.paper.snapshot(self.owner, self.account)
        self.assertEqual(len(recorded["fills"]), 1)
        outcome = completed["outcome"][0]
        self.assertEqual(outcome["fill_id"], recorded["fills"][0]["id"])
        self.assertEqual(recorded["fills"][0]["price"], "10.3")
        self.assertEqual(recorded["positions"][0]["symbol"], SYMBOLS[0])
        self.assertGreaterEqual(recorded["wallets"][0]["cash"], 12_000_000)
        self.assertLessEqual(recorded["positions"][0]["basis"], 2_000_000)
        self.assertEqual(len(self.strategies.managed_lots(strategy)), 1)
        self.at(12, 16)
        exit_plan = self.ok(self.post(f"/{strategy}/plans"))
        self.at(13, 9, 31)
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value={
            SYMBOLS[0]: self.quote(SYMBOLS[0], previous=10.05, price=10.05),
        })):
            exit_fill = self.ok(self.post(f"/{strategy}/plans/{exit_plan['id']}/execute"))["outcome"][0]
        self.assertEqual((exit_fill["side"], exit_fill["state"]), ("sell", "filled"))
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["positions"])
        self.assertFalse(self.strategies.managed_lots(strategy))

    def test_waiting_job_uses_same_day_benchmark_fallback_and_retries_without_placing_an_order(self):
        strategy = self.deploy()
        self.warehouse.prune("sz399107", "raw", "2026-11-09")
        previous = [row for row in self.benchmark if row["date"] < "2026-11-09"]
        self.research.warehouse_alt.return_value = (previous, "raw", "sina.test")
        response = self.post(f"/{strategy}/plans")
        self.assertEqual(response.status_code, 202)
        pending = response.json()
        self.assertEqual(pending["status"], "waiting")
        self.assertEqual(pending["retry_at"], "2026-11-09T16:05:00+08:00")
        self.assertIn("2026-11-09", pending["message"])
        self.assertEqual(self.post(f"/{strategy}/plans").json(), pending)
        self.research.warehouse_alt.assert_awaited_once()
        api_status = f"/api/paper/strategies/{strategy}/plan-status"
        self.assertEqual(self.client.get(api_status, params=self.params, headers=self.headers).json(), pending)
        self.assertEqual(self.client.get(api_status, params={"account": "wrong"}, headers=self.headers).status_code, 404)
        self.assertFalse(asyncio.run(run_due_plan(self.app.state, self.now.return_value + timedelta(minutes=4))))

        self.at(9, 16, 5)
        available = [row for row in self.benchmark if row["date"] <= "2026-11-09"]
        self.research.warehouse_alt.return_value = (available, "raw", "sina.test")
        self.assertTrue(asyncio.run(run_due_plan(self.app.state, self.now.return_value)))
        plan = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual((plan["signal_day"], plan["benchmark_source"]), ("2026-11-09", "新浪财经"))
        self.assertEqual([row["symbol"] for row in plan["orders"]], [SYMBOLS[0]])
        self.assertIsNone(self.client.get(api_status, params=self.params, headers=self.headers).json())
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["fills"])

    def test_waiting_job_expires_before_open_and_cannot_make_a_late_plan(self):
        strategy = self.deploy()
        self.warehouse.prune("sz399107", "raw", "2026-11-09")
        self.assertEqual(self.post(f"/{strategy}/plans").status_code, 202)
        self.at(10, 9, 30)
        self.assertFalse(asyncio.run(run_due_plan(self.app.state, self.now.return_value)))
        status = self.client.get(f"/api/paper/strategies/{strategy}/plan-status", params=self.params, headers=self.headers)
        self.assertEqual(status.json()["status"], "expired")
        self.assertIsNone(self.strategies.existing(strategy, "2026-11-09"))

    def test_partial_board_waits_without_promoting_a_runner_up(self):
        fixture = {**sample(), "require_complete_ranking": True}
        history = freeze_history(*backtest_input(fixture, CALENDAR, NOW))
        self.run = self.run_store.save(self.owner, self.account, history, compare(history))
        strategy = self.deploy()
        self.warehouse.prune(SYMBOLS[0], "qfq", "2026-11-09")
        response = self.post(f"/{strategy}/plans")
        self.assertEqual(response.status_code, 202)
        self.assertIn(SYMBOLS[0], response.json()["message"])
        self.assertIsNone(self.strategies.existing(strategy, "2026-11-09"))
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["fills"])

    def test_default_plan_ranks_the_available_stocks_and_identifies_the_missing_quote(self):
        strategy = self.deploy()
        self.warehouse.prune(SYMBOLS[0], "qfq", "2026-11-09")
        plan = self.ok(self.post(f"/{strategy}/plans"))
        self.assertFalse(plan["require_complete_ranking"])
        self.assertEqual((plan["eligible"], plan["sample"]), (1, 2))
        self.assertEqual([row["symbol"] for row in plan["orders"]], [SYMBOLS[1]])
        self.assertIn(SYMBOLS[0], plan["pending_data"])

    def test_independent_group_remains_reviewable_as_a_partial_plan_recovers_before_open(self):
        fixture = grouped_sample()
        fixture["require_complete_ranking"] = True
        history = freeze_history(*backtest_input(fixture, CALENDAR, NOW))
        self.run = self.run_store.save(self.owner, self.account, history, compare(history))
        strategy = self.deploy()
        records = fixture["dataset"]["data"]
        for basis, rows in records[THIRD].items():
            self.warehouse.upsert(THIRD, basis, [{**row, "time": row["date"]} for row in rows], "tencent")
        self.warehouse.prune(SYMBOLS[0], "qfq", "2026-11-09")
        partial = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual(partial["rank_gaps"], {"港口": [SYMBOLS[0]]})
        self.assertEqual(partial["preparation"]["status"], "waiting")
        self.assertEqual([row["symbol"] for row in partial["orders"]], [THIRD])
        self.at(9, 16, 5)
        self.assertTrue(asyncio.run(run_due_plan(self.app.state, self.now.return_value)))
        self.assertEqual(self.ok(self.post(f"/{strategy}/plans"))["revision"], partial["revision"])
        self.warehouse.upsert(SYMBOLS[0], "qfq", [{**r, "time": r["date"]} for r in records[SYMBOLS[0]]["qfq"]], "tencent")
        self.at(9, 16, 10)
        self.assertTrue(asyncio.run(run_due_plan(self.app.state, self.now.return_value)))
        ready = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual((ready["id"], ready["revision"]), (partial["id"], partial["revision"] + 1))
        self.assertEqual([(r["symbol"], r["group_ranks"]) for r in ready["orders"]],
                         [(SYMBOLS[0], {"港口": 1}), (THIRD, {"航运": 1})])
        self.assertEqual(ready["orders"][1]["id"], partial["orders"][0]["id"])
        self.assertIsNone(self.strategies.job(strategy))
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["fills"])
        self.at(10, 9, 31)
        quotes = {SYMBOLS[0]: self.quote(SYMBOLS[0]), THIRD: self.quote(THIRD, previous=10.4)}
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value=quotes)):
            endpoint = f"/{strategy}/plans/{ready['id']}/execute"
            for body in ({}, {"revision": partial["revision"]}):
                self.assertEqual(self.post(endpoint, body).status_code, 409)
            self.assertFalse(self.paper.snapshot(self.owner, self.account)["fills"])
            outcome = self.ok(self.post(endpoint, {"revision": ready["revision"]}))["outcome"]
            self.assertEqual([row["state"] for row in outcome], ["filled", "filled"])
            self.assertEqual(self.ok(self.post(endpoint))["outcome"], outcome)

    def test_missing_benchmark_does_not_hold_a_verified_exit_past_the_open(self):
        strategy = self.deploy()
        entry = self.ok(self.post(f"/{strategy}/plans"))
        self.at(10, 9, 31)
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value={SYMBOLS[0]: self.quote(SYMBOLS[0])})):
            self.ok(self.post(f"/{strategy}/plans/{entry['id']}/execute"))
        self.at(12, 16)
        self.warehouse.prune("sz399107", "raw", "2026-11-12")
        partial = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual([r["side"] for r in partial["orders"]], ["sell"])
        self.assertIn("深证 A 指", partial["pending_data"])
        self.assertIsNone(partial["benchmark_source"])
        self.at(13, 9, 31)
        self.assertFalse(asyncio.run(run_due_plan(self.app.state, self.now.return_value)))
        status = self.strategies.job_data(self.strategies.job(strategy), self.now.return_value)
        self.assertEqual((status["status"], status["partial_plan"]), ("expired", True))
        with patch("firewatch_paper_strategy.fetch_quotes",
                   new=AsyncMock(return_value={SYMBOLS[0]: self.quote(SYMBOLS[0], previous=10.05)})):
            done = self.ok(self.post(f"/{strategy}/plans/{partial['id']}/execute", {"revision": partial["revision"]}))
        self.assertEqual([(r["side"], r["state"]) for r in done["outcome"]], [("sell", "filled")])
        self.assertIsNone(self.strategies.job(strategy))
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["positions"])

    def test_expired_claim_cannot_overwrite_the_new_retry_attempt(self):
        strategy = self.deploy()
        at = self.now.return_value
        self.strategies.enqueue(strategy, "2026-11-09", "2026-11-10", at)
        first = self.strategies.claim(strategy, "2026-11-09", at)
        self.assertIsNone(self.strategies.claim(strategy, "2026-11-09", at + timedelta(minutes=1)))
        reclaimed_at = at + timedelta(minutes=2)
        second = self.strategies.claim(strategy, "2026-11-09", reclaimed_at)
        self.assertEqual(second["claim"], first["claim"] + 1)
        self.now.return_value = reclaimed_at
        self.assertIsNone(self.strategies.save_plan(strategy, "2026-11-09", "2026-11-10", {}, job=first))
        saved = self.strategies.save_plan(strategy, "2026-11-09", "2026-11-10", {"orders": []}, job=second)
        self.assertEqual(saved["orders"], [])

    def test_exits_are_planned_from_strategy_fills_and_manual_intervention_is_preserved(self):
        strategy = self.deploy()
        plan = self.ok(self.post(f"/{strategy}/plans"))
        self.at(10, 9, 31)
        with patch("firewatch_paper_strategy.fetch_quotes", new=AsyncMock(return_value={SYMBOLS[0]: self.quote(SYMBOLS[0])})):
            filled = self.ok(self.post(f"/{strategy}/plans/{plan['id']}/execute"))["outcome"][0]
        self.at(12, 16)
        exit_plan = self.ok(self.post(f"/{strategy}/plans"))
        self.assertEqual([(row["side"], row["buy_id"]) for row in exit_plan["orders"]], [("sell", filled["fill_id"])])
        self.paper.fill(self.owner, self.account, {"request_id": str(uuid4()), "symbol": SYMBOLS[0],
                        "side": "sell", "quantity": 100, "price": "10.2"}, None)
        self.at(13, 9, 31)
        with patch("firewatch_paper_strategy.fetch_quotes",
                   new=AsyncMock(return_value={SYMBOLS[0]: self.quote(SYMBOLS[0], previous=10.05)})):
            outcome = self.ok(self.post(f"/{strategy}/plans/{exit_plan['id']}/execute"))["outcome"][0]
        self.assertEqual(outcome["state"], "blocked")
        self.assertIn("其他成交", outcome["blocked_reason"])
        self.assertEqual(outcome["reason"], "收盘跌回突破位")
        self.assertEqual(self.paper.snapshot(self.owner, self.account)["positions"][0]["quantity"], filled["quantity"] - 100)

    def test_batch_and_accounting_rollback_together_if_a_second_fill_fails(self):
        strategy_id = self.deploy("all")
        plan = self.ok(self.post(f"/{strategy_id}/plans"))
        self.at(10, 9, 31)
        strategy = self.strategies.owned(self.owner, self.account, strategy_id)
        quotes = {SYMBOLS[0]: self.quote(SYMBOLS[0]), SYMBOLS[1]: self.quote(SYMBOLS[1], previous=10.4)}
        saved = self.paper.record_fill

        def fail_second(client, account, body, **kwargs):
            if body["symbol"] == SYMBOLS[1]:
                raise RuntimeError("write interrupted")
            return saved(client, account, body, **kwargs)

        with patch.object(self.paper, "record_fill", side_effect=fail_second), self.assertRaises(RuntimeError):
            self.strategies.execute(strategy, plan["id"], quotes, self.now.return_value)
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["fills"])
        self.assertIsNone(self.strategies.plan(strategy_id, plan["id"])["outcome"])
        with (patch("firewatch_paper_orders.record_receipts", side_effect=RuntimeError("journal interrupted")),
              self.assertRaises(RuntimeError)):
            self.strategies.execute(strategy, plan["id"], quotes, self.now.return_value)
        self.assertFalse(self.paper.snapshot(self.owner, self.account)["fills"])
        self.assertEqual([r["state"] for r in self.orders(strategy_id)["items"]], ["pending", "pending"])
        self.assertEqual(len(self.strategies.execute(strategy, plan["id"], quotes, self.now.return_value)["outcome"]), 2)

    def test_risk_rejects_stale_unverifiable_and_protected_opens(self):
        at = self.at(10, 9, 31)
        for quote, reason in [(self.quote(SYMBOLS[0], at=self.at(9, 14)), "过期"),
                              (self.quote(SYMBOLS[0], at=at, previous=10.4), "前收盘价"),
                              (self.quote(SYMBOLS[0], at=at, price=11.88), "开盘保护"),
                              (self.quote(SYMBOLS[0], at=at, volume=0), "成交量")]:
            self.assertIn(reason, confirm_open(quote, at, 10.8, "buy"))
        calendar = TradingCalendar(None)
        friday = datetime(2026, 11, 13, 16, tzinfo=CN)
        self.assertEqual(next_plan_days(calendar, friday), ("2026-11-13", "2026-11-16"))
        with self.assertRaises(HTTPException):
            next_plan_days(calendar, datetime(2026, 11, 16, 10, tzinfo=CN))
