"""Contract pins for EOD audit rules: tier bands, per-name caps, count limits, stop losses, and turnover."""

import unittest
from decimal import Decimal
from uuid import uuid4

from fastapi.testclient import TestClient
from server import app
from firewatch_eod_audit import (
    validate_tier_allocation, check_per_name_caps, count_positions,
    stock_stop_loss_check, partial_profit_trigger, losing_position_add_warning,
    monthly_turnover_check, intraday_vs_plan_comparison
)


class EODAuditTests(unittest.TestCase):
    def setUp(self):
        from unittest.mock import patch
        import os
        self.enterContext(patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}))
        self.client = self.enterContext(TestClient(app, base_url="http://localhost"))
        self.url = "/api/identity"
        self.credentials = {"username": "研究员", "password": "test-password", "broker": "第一证券"}
        self.assertEqual(self.client.post(self.url + "/register", json=self.credentials).status_code, 201)
        session = self.client.get(self.url + "/session").json()
        self.account_id = session["accounts"][0]["id"]

    def test_tier_band_validation_returns_percentages(self):
        client = self.client
        acct = self.account_id
        # Use sh510300 (ETF) and sh600001 (stock).
        etf1 = {"request_id": str(uuid4()), "symbol": "sh510300", "side": "buy", "price": "4.0", "quantity": 7_000}   # ~28M cents
        stock1 = {"request_id": str(uuid4()), "symbol": "sh600001", "side": "buy", "price": "10.0", "quantity": 2_000} # ~20M cents
        records = [etf1, stock1]
        result = client.post(f"/api/ledger/{acct}/import", json={"records": records}).json()
        positions = []
        for sym, pos_data in result["snapshot"]["positions"].items():
            positions.append({"symbol": sym, "value_cents": int(pos_data.get("basis", 0))})
        tier_allocation = validate_tier_allocation({"CNY": positions})
        # At least two tiers should have non-zero percentages.
        nonzero_count = sum(1 for row in tier_allocation if float(row["pct"]) > 0.0)
        self.assertGreaterEqual(nonzero_count, 2)

    def test_per_name_cap_exceeded_flagged(self):
        client = self.client
        acct = self.account_id
        # Use sh510300 (ETF), cap=25%.
        record = [{"request_id": str(uuid4()), "symbol": "sh510300", "side": "buy", "price": "15.0", "quantity": 100}]
        result = client.post(f"/api/ledger/{acct}/import", json={"records": record}).json()
        positions = []
        for sym, pos_data in result["snapshot"]["positions"].items():
            positions.append({"symbol": sym, "value_cents": int(pos_data.get("basis", 0))})
        flags = check_per_name_caps({"CNY": positions})
        # Single position = 100% > 25% ETF cap → should be flagged.
        self.assertEqual(len(flags), 1)
        self.assertTrue(flags[0]["exceeded"])
        self.assertEqual(flags[0]["cap_pct"], 25)

    def test_count_limits_checked(self):
        client = self.client
        acct = self.account_id
        # Use sz0-prefixed symbols since they're classified as satellite_core_equity.
        records = [{"request_id": str(uuid4()), "symbol": f"sz{i:05d}",
                    "side": "buy", "price": "10.0", "quantity": 1} for i in range(1, 7)]
        result = client.post(f"/api/ledger/{acct}/import", json={"records": records}).json()
        positions = []
        for sym, pos_data in result["snapshot"]["positions"].items():
            positions.append({"symbol": sym, "value_cents": int(pos_data.get("basis", 0))})
        checks = count_positions({"CNY": positions})
        # With 6 satellites (outside [3, 4] band), we expect a flag for satellite_core_equity.
        self.assertGreaterEqual(len(checks), 1)

    def test_stock_hard_stop_loss_triggered_at_minus_8_percent(self):
        # Use sh6-prefixed symbols since they're classified as satellite_core_equity.
        positions = [{"symbol": "sh600002", "return_pct": Decimal("-10")}]
        flags = stock_stop_loss_check({"CNY": positions})
        triggered = any(flag["rule"] == "stock_hard_stop_loss(-8)" for flag in flags)
        self.assertTrue(triggered)

    def test_partial_profit_trigger_at_plus_15_percent(self):
        positions = [{"symbol": "sh600001", "return_pct": Decimal("18")},
                     {"symbol": "sh600002", "return_pct": Decimal("14")}]
        flags = partial_profit_trigger({"CNY": positions}, threshold_pct=15)
        self.assertEqual(len(flags), 1)
        self.assertTrue(flags[0]["triggered"])
        self.assertEqual(flags[0]["return_pct"], 18)

    def test_losing_position_add_warning_below_minus_8_percent(self):
        # Use sh6-prefixed symbols since they're classified as satellite_core_equity.
        positions = [{"symbol": "sh600003", "return_pct": Decimal("-12")},
                     {"symbol": "sh600004", "return_pct": Decimal("-6")}]
        warnings = losing_position_add_warning({"CNY": positions}, thresholds=(-8,))
        self.assertEqual(len(warnings), 1)
        self.assertTrue(warnings[0]["warn_against_add"])
        self.assertEqual(warnings[0]["threshold"], -8)

    def test_monthly_turnover_cap_at_50_percent(self):
        cash_flows = [{"side": "buy", "amount_cents": 30_000_000}, {"side": "sell", "amount_cents": 0}]
        starting_cash_cents = 50_000_000
        result = monthly_turnover_check(cash_flows, starting_cash_cents, turnover_cap_pct=50)
        self.assertAlmostEqual(result["turnover_pct"], 60.0)
        self.assertTrue(result["exceeded"])

    def test_intraday_vs_plan_comparison_unplanned_buys_flagged(self):
        intraday_buys = [
            {"symbol": "sh600001", "actual_price": Decimal("11.0")},
            {"symbol": "sz000004", "actual_price": Decimal("9.0")},   # Not in plan → unplanned
        ]
        saved_plan = {
            "planned_buys": ["sh600001", "sh600002"],
            "sh600001": {"price": Decimal("10.0")}
        }
        comparison = intraday_vs_plan_comparison(intraday_buys, saved_plan)
        self.assertEqual(comparison["unplanned_count"], 1)


if __name__ == "__main__":
    unittest.main()
