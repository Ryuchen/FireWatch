"""Contract pins for the multi-brokerage ledger: exact fee breakdown, idempotent import, reconciliation."""

import unittest
from decimal import Decimal
from uuid import uuid4

from fastapi.testclient import TestClient
from server import app
from firewatch_ledger import FeeRule, fee_breakdown, order_fee_breakdown


def rid():
    return str(uuid4())


class FeeBreakdownTests(unittest.TestCase):
    def test_commission_bps_and_minimum(self):
        rule = FeeRule(buy_bps=Decimal("2.5"), sell_bps=Decimal("8"), minimum_cents=500)
        # Buy 100 shares at 10 CNY = 100000 cents; commission = 25 cents (< min 500), so min applies.
        buy = fee_breakdown("sh600000", "buy", 100_000, rule)
        self.assertEqual(buy["commission"], 25)
        self.assertEqual(buy["stamp"], 0)
        self.assertEqual(buy["total"], 25)  # min_topup not yet applied; order-level split handles it
        # Order-level split with one fill: shortfall 475 goes to that fill.
        split = order_fee_breakdown([{"side": "buy", "amount": 100_000}], "sh600000", rule)
        self.assertEqual(split[0]["commission"], 500)
        self.assertEqual(split[0]["total"], 500)

    def test_sell_stamp_duty_stock_vs_etf(self):
        rule = FeeRule(buy_bps=Decimal("0"), sell_bps=Decimal("0"), minimum_cents=0)
        stock = fee_breakdown("sh600000", "sell", 100_000, rule)
        etf = fee_breakdown("sh510300", "sell", 100_000, rule)
        self.assertEqual(stock["stamp"], 50)   # 0.05% of 1000 CNY = 0.5 CNY = 50 cents
        self.assertEqual(etf["stamp"], 0)      # ETF secondary-market exempt

    def test_transfer_fee_itemized_and_included(self):
        rule = FeeRule(buy_bps=Decimal("2.5"), sell_bps=Decimal("8"), minimum_cents=500, transfer_fee_cents=2)
        fill = fee_breakdown("sh600000", "buy", 100_000, rule)
        self.assertEqual(fill["transfer"], 2)
        self.assertEqual(fill["total"], 25 + 2)  # commission + transfer (min not applied in single-fill breakdown)


class LedgerImportTests(unittest.TestCase):
    def setUp(self):
        from unittest.mock import patch
        import os
        self.enterContext(patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}))
        self.client = self.enterContext(TestClient(app, base_url="http://localhost"))
        self.url = "/api/identity"
        self.credentials = {"username": "研究员", "password": "test-password", "broker": "第一证券"}
        self.assertEqual(self.client.post(self.url + "/register", json=self.credentials).status_code, 201)
        session = self.client.get(self.url + "/session").json()
        self.account = session["accounts"][0]["id"]

    def test_cash_csv_replay_and_partial_disposal(self):
        url = f"/api/ledger/{self.account}"
        csv_text = ("request_id,kind,currency,amount,symbol,side,price,quantity,note\r\n"
                    'cash,deposit,CNY,2000,,,,,\r\ntrade,fill,,,sh600000,buy,10.00,100,"a,b"\r\n'
                    'sold,fill,,,sh600000,sell,10,20,\r\n')
        for _ in range(2):
            response = self.client.post(url + "/import", content=csv_text, headers={"content-type": "text/csv; charset=utf-8"})
            self.assertEqual(response.status_code, 201)
            result = response.json()
            self.assertEqual(result["conflicts"], [])
            self.assertEqual(result["imported"], 3)
        snapshot = self.client.get(url).json()
        self.assertEqual(len(snapshot["fills"]), 2)
        self.assertEqual(snapshot["fills"][0]["note"], "a,b")
        self.assertEqual(snapshot["fills"][0]["price"], "10.00")
        self.assertEqual(snapshot["positions"]["sh600000"]["basis"], 80000)
        self.assertEqual(snapshot["totals"]["CNY"]["cash"], 119990)
        batch = [{"request_id": "more", "kind": "deposit", "currency": "CNY", "amount": "5"},
                 {"request_id": "trade", "kind": "interest", "currency": "CNY", "amount": "5"},
                 {"request_id": "exit", "symbol": "sh600000", "side": "sell", "price": "10", "quantity": 80}]
        result = self.client.post(url + "/import", json={"records": batch}).json()
        self.assertEqual(result["snapshot"]["cash_flows"][-1]["balance"], 120490)
        self.assertEqual(result["conflicts"][0]["request_id"], "trade")
        self.assertEqual(result["snapshot"]["positions"], {})

    def test_invalid_csv_and_json(self):
        url = f"/api/ledger/{self.account}/import"
        for content in [b"bad", b"request_id,quantity\na,invalid", b"request_id,request_id\na,b", b"\xff"]:
            response = self.client.post(url, content=content, headers={"content-type": "text/csv"})
            self.assertEqual(response.status_code, 422)
        self.assertEqual(self.client.post(url, json={"records": [None]}).status_code, 422)
        self.assertEqual(self.client.post(url, content=b"x"*24001, headers={"content-type": "text/csv"}).status_code, 413)

    def test_opt_in_schedule_and_order_minimum_across_batches(self):
        url = f"/api/ledger/{self.account}"
        fees = {"transfer_fee_cents": 2, "cny_buy_schedule": True}
        self.assertEqual(self.client.put(url + "/fees", json=fees).json(), fees)
        self.assertTrue(self.client.get(url).json()["cny_buy_schedule"])
        for request_id, quantity, expected in [("a", 500, 500), ("b", 500, 500), ("c", 2000, 735)]:
            row = {"request_id": request_id, "order": "one", "symbol": "510300", "side": "buy", "price": "10", "quantity": quantity}
            result = self.client.post(url + "/import", json={"records": [row]}).json()
            fills = result["snapshot"]["fills"]
            self.assertEqual(fills[-1]["currency"], "CNY")
            self.assertEqual(sum(f["commission"] for f in fills), expected)
        self.assertEqual(result["snapshot"]["totals"]["CNY"]["fees"], 741)
        self.assertEqual(fee_breakdown("sh600001", "buy", 1_000_001, FeeRule(cny_buy_schedule=True))["commission"], 245)
        self.assertEqual(fee_breakdown("AAPL", "buy", 100, FeeRule(cny_buy_schedule=True))["commission"], 0)
        self.assertEqual(fee_breakdown("sh600001", "buy", 100000, FeeRule(buy_bps=Decimal(3), cny_buy_schedule=True))["commission"], 30)

    def test_idempotent_import_and_conflict_feedback(self):
        records = [
            {"request_id": rid(), "symbol": "sh600000", "side": "buy", "price": "10", "quantity": 100},
            {"request_id": rid(), "symbol": "sh600000", "side": "sell", "price": "12", "quantity": 50},
        ]
        first = self.client.post(f"/api/ledger/{self.account}/import", json={"records": records}).json()
        self.assertEqual(first["imported"], 2)
        self.assertEqual(len(first["snapshot"]["fills"]), 2)
        # Retry with same request_ids: idempotent, no new rows.
        second = self.client.post(f"/api/ledger/{self.account}/import", json={"records": records}).json()
        self.assertEqual(second["imported"], 2)  # record_fill returns existing id, still counted as imported
        self.assertEqual(len(second["snapshot"]["fills"]), 2)
        # Conflict: same request_id but different price -> reported as conflict, fills unchanged.
        conflict = [{"request_id": records[0]["request_id"], "symbol": "sh600000", "side": "buy", "price": "11", "quantity": 100}]
        result = self.client.post(f"/api/ledger/{self.account}/import", json={"records": conflict}).json()
        self.assertEqual(result["conflicts"], [{"request_id": records[0]["request_id"], "reason": "此流水号已用于其他操作"}])
        self.assertEqual(len(result["snapshot"]["fills"]), 2)


class MultiBrokerReconciliationTests(unittest.TestCase):
    def setUp(self):
        from unittest.mock import patch
        import os
        self.enterContext(patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}))
        self.client = self.enterContext(TestClient(app, base_url="http://localhost"))
        self.url = "/api/identity"
        self.credentials = {"username": "研究员", "password": "test-password", "broker": "第一证券"}
        self.assertEqual(self.client.post(self.url + "/register", json=self.credentials).status_code, 201)
        session = self.client.get(self.url + "/session").json()
        self.acct_a = session["accounts"][0]["id"]
        # Create second account in same currency.
        self.acct_b = self.client.post(f"{self.url}/accounts", json={"name": "第二账户", "broker": "第二证券"}).json()["id"]

    def test_synthetic_multi_brokerage_reconciles_to_zero(self):
        # Broker A: buy 100 shares of sh600000 at 10 CNY (fee 0), sell 50 at 12 CNY (stamp 0.05%).
        self.client.post(f"/api/ledger/{self.acct_a}/import", json={"records": [
            {"request_id": rid(), "symbol": "sh600000", "side": "buy", "price": "10", "quantity": 100},
            {"request_id": rid(), "symbol": "sh600000", "side": "sell", "price": "12", "quantity": 50},
        ]})
        # Broker B: buy 200 shares of sh600000 at 11 CNY (fee 0), sell 200 at 9 CNY (stamp 0.05%).
        self.client.post(f"/api/ledger/{self.acct_b}/import", json={"records": [
            {"request_id": rid(), "symbol": "sh600000", "side": "buy", "price": "11", "quantity": 200},
            {"request_id": rid(), "symbol": "sh600000", "side": "sell", "price": "9", "quantity": 200},
        ]})
        merged = self.client.get(f"/api/ledger/{self.acct_a}/merged", params={"currency": "CNY"}).json()
        # Cash: A buys 100*10=1000 CNY, sells 50*12=600 CNY minus stamp 0.05%*600=0.3 CNY => net -400.3? Wait, sell proceeds = amount - fee.
        # A: buy 1000 CNY out, sell 600 CNY in, stamp 0.3 CNY out => total_cash_A = -1000 + 600 - 0.3 = -400.3
        # B: buy 200*11=2200 CNY out, sell 200*9=1800 CNY in, stamp 0.05%*1800=0.9 CNY out => total_cash_B = -2200 + 1800 - 0.9 = -400.9
        # Merged total_cash = -400.3 + (-400.9) = -801.2
        # But cents are integers: 100000 - 60000 + 30 = -40030; 220000 - 180000 + 90 = -40090; sum = -80120 cents = -801.20 CNY.
        self.assertEqual(merged["total_cash"], -80120)
        # Realized P&L: A sold 50 at 12 (proceeds 600 - fee 0.3 = 599.7), cost basis 50*10=500 => realized +99.7.
        # B sold 200 at 9 (proceeds 1800 - fee 0.9 = 1799.1), cost basis 200*11=2200 => realized -400.9.
        # Merged realized = 99.7 + (-400.9) = -301.2
        self.assertEqual(merged["realized_pnl"], -30120)
        # Fee total: A stamp 0.3 CNY, B stamp 0.9 CNY => 1.2 CNY = 120 cents.
        self.assertEqual(merged["fee_total"], 120)


if __name__ == "__main__":
    unittest.main()
