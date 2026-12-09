"""Contract pins for the pure computation core of the simulated-trading engine.

The paper family's DB-touching wrappers are exercised end-to-end by
``PaperStrategyTests`` (G008 audit); this file pins the pure functions
underneath them — money math, position mutation, top-of-book parsing, and the
execution-expiry canon — branch by branch, so a regression in P&L arithmetic or
expiry boundaries fails here first instead of silently corrupting the ledger
(G016). Host modules: ``firewatch_paper``, ``firewatch_strategy_performance``,
``firewatch_paper_liquidity``, ``firewatch_paper_orders``.
"""

import unittest
from datetime import datetime, time, timedelta
from decimal import Decimal

from firewatch_paper import cents, sold_basis
from firewatch_paper_liquidity import BOOK_IOC, crosses_limit, matching_mode, opposite_level
from firewatch_paper_orders import EXECUTION_END, deadline
from firewatch_sources import CN
from firewatch_strategy_performance import apply_sale, closing_value


def open_position(**overrides):
    """A 10-share lot bought for 105 total cost (100 amount + 5 fee)."""
    position = {
        "symbol": "sh600000", "state": "open", "buy_id": 11, "buy_plan": "p1",
        "opened": "2026-11-02", "signal_day": "2026-10-30", "quantity": 10,
        "buy_price": Decimal("10.00"), "buy_fee": Decimal("5"), "cost": Decimal("105"),
        "reference": Decimal("10.00"), "remaining_quantity": 10,
        "remaining_cost": Decimal("105"), "sales": [],
    }
    position.update(overrides)
    return position


def sell_fill(**overrides):
    fill = {
        "id": 21, "side": "sell", "quantity": 10, "price": Decimal("12.00"),
        "amount": Decimal("120"), "fee": Decimal("2"), "realized": Decimal("13"),
    }
    fill.update(overrides)
    return fill


class MoneyMathTests(unittest.TestCase):
    """sold_basis (weighted-average cost, floored) and cents (ROUND_HALF_UP)."""

    def test_sold_basis_is_weighted_average_floored(self):
        # (2*100*5 + 10) // (2*10) = 1010 // 20 = 50
        self.assertEqual(sold_basis(100, 5, 10), 50)

    def test_sold_basis_full_sale_removes_basis_minus_rounding(self):
        # (2*1000*10 + 10) // 20 = 20010 // 20 = 1000 (the 0.5 rounds down)
        self.assertEqual(sold_basis(1000, 10, 10), 1000)

    def test_sold_basis_single_share_lot(self):
        self.assertEqual(sold_basis(100, 1, 1), 100)

    def test_sold_basis_partial_sale_floors_remainder(self):
        # (2*1000*3 + 10) // 20 = 6010 // 20 = 300 (300.5 floors)
        self.assertEqual(sold_basis(1000, 3, 10), 300)

    def test_cents_rounds_half_up(self):
        self.assertEqual(cents(Decimal("1.005")), 101)
        self.assertEqual(cents(Decimal("11.005")), 1101)

    def test_cents_negative_half_away_from_zero(self):
        self.assertEqual(cents(Decimal("-1.005")), -101)

    def test_cents_below_half_truncates(self):
        self.assertEqual(cents(Decimal("1.004")), 100)

    def test_cents_zero(self):
        self.assertEqual(cents(Decimal("0")), 0)


class ApplySaleTests(unittest.TestCase):
    """apply_sale: the realized-P&L identity guard and the close transition."""

    def order(self, **overrides):
        order = {"buy_id": 11, "requested_quantity": 10}
        order.update(overrides)
        return order

    def test_full_sale_closes_position_and_records_the_sale(self):
        position = open_position()
        self.assertTrue(apply_sale(position, sell_fill(), self.order(), "2026-11-20", "p1"))
        # removed = sold_basis(105, 10, 10) = 105; realized = 120 - 2 - 105 = 13
        self.assertEqual(position["remaining_quantity"], 0)
        self.assertEqual(position["remaining_cost"], 0)
        self.assertEqual(position["realized"], Decimal("13"))
        self.assertEqual(position["state"], "closed")
        self.assertEqual(position["ended"], "2026-11-20")
        self.assertEqual(position["sell_id"], 21)
        self.assertEqual(position["sell_plan"], "p1")
        self.assertEqual(position["sell_price"], Decimal("12.00"))
        self.assertEqual(position["sell_fee"], Decimal("2"))
        self.assertEqual(len(position["sales"]), 1)
        sale = position["sales"][0]
        self.assertEqual(sale["date"], "2026-11-20")
        self.assertEqual(sale["fill_id"], 21)
        self.assertEqual(sale["basis"], Decimal("105"))
        self.assertEqual(sale["realized"], Decimal("13"))

    def test_partial_sale_keeps_position_open(self):
        position = open_position()
        fill = sell_fill(quantity=4, price=Decimal("12.00"), amount=Decimal("48"),
                         fee=Decimal("1"), realized=Decimal("5"))
        # removed = sold_basis(105, 4, 10) = (840+10)//20 = 42; 48 - 1 - 42 = 5
        self.assertTrue(apply_sale(position, fill, self.order(), "2026-11-10", "p1"))
        self.assertEqual(position["remaining_quantity"], 6)
        self.assertEqual(position["remaining_cost"], Decimal("63"))
        self.assertEqual(position["realized"], Decimal("5"))
        self.assertEqual(position["state"], "open")

    def test_realized_accumulates_across_partial_sales(self):
        position = open_position()
        first = sell_fill(quantity=4, amount=Decimal("48"), fee=Decimal("1"), realized=Decimal("5"))
        self.assertTrue(apply_sale(position, first, self.order(), "2026-11-10", "p1"))
        second = sell_fill(id=22, quantity=6, amount=Decimal("72"), fee=Decimal("1"), realized=Decimal("8"))
        # removed = sold_basis(63, 6, 6) = (756+6)//12 = 63; 72 - 1 - 63 = 8
        self.assertTrue(apply_sale(position, second, self.order(requested_quantity=6), "2026-11-20", "p2"))
        self.assertEqual(position["realized"], Decimal("13"))
        self.assertEqual(position["state"], "closed")
        self.assertEqual(position["sell_fee"], Decimal("2"))
        self.assertEqual(len(position["sales"]), 2)

    def test_missing_or_empty_position_returns_false(self):
        self.assertFalse(apply_sale(None, sell_fill(), self.order(), "2026-11-20", "p1"))
        self.assertFalse(apply_sale({}, sell_fill(), self.order(), "2026-11-20", "p1"))

    def test_buy_id_mismatch_returns_false_without_mutation(self):
        position = open_position()
        self.assertFalse(apply_sale(position, sell_fill(), self.order(buy_id=99), "2026-11-20", "p1"))
        self.assertEqual(position["remaining_quantity"], 10)
        self.assertEqual(position["sales"], [])

    def test_quantity_out_of_range_returns_false(self):
        position = open_position()
        self.assertFalse(apply_sale(position, sell_fill(quantity=0), self.order(), "2026-11-20", "p1"))
        self.assertFalse(apply_sale(position, sell_fill(quantity=11), self.order(), "2026-11-20", "p1"))

    def test_requested_quantity_mismatch_returns_false(self):
        position = open_position()
        self.assertFalse(apply_sale(position, sell_fill(), self.order(requested_quantity=8), "2026-11-20", "p1"))
        self.assertEqual(position["sales"], [])

    def test_requested_quantity_defaults_to_fill_quantity(self):
        position = open_position()
        fill = sell_fill(quantity=10)
        self.assertTrue(apply_sale(position, fill, {"buy_id": 11}, "2026-11-20", "p1"))
        self.assertEqual(position["state"], "closed")

    def test_realized_identity_mismatch_returns_false_without_mutation(self):
        position = open_position()
        fill = sell_fill(realized=Decimal("999"))
        self.assertFalse(apply_sale(position, fill, self.order(), "2026-11-20", "p1"))
        self.assertEqual(position["remaining_quantity"], 10)
        self.assertEqual(position["remaining_cost"], Decimal("105"))
        self.assertEqual(position["sales"], [])
        self.assertNotIn("realized", position)


class ClosingValueTests(unittest.TestCase):
    """closing_value: the valuation guards around the raw close price."""

    def position(self, **overrides):
        position = {"signal_day": "2026-10-30", "reference": Decimal("10.00")}
        position.update(overrides)
        return position

    def series(self, raw=None, qfq=None):
        return {
            "raw": raw or {"2026-10-30": Decimal("10.00"), "2026-11-02": Decimal("11.00")},
            "qfq": qfq or {"2026-10-30": Decimal("10.00"), "2026-11-02": Decimal("11.00")},
        }

    def test_happy_path_cents_the_raw_close(self):
        # 11.00 yuan × 100 shares = 1100.00 yuan → 110000 cents
        self.assertEqual(closing_value(self.position(), self.series(), "2026-11-02", 100), (110000, None))

    def test_missing_close_day_is_reported(self):
        value, reason = closing_value(self.position(), self.series(), "2026-11-03", 100)
        self.assertIsNone(value)
        self.assertEqual(reason, "缺当日收盘价")

    def test_missing_signal_day_in_raw_is_reported(self):
        series = self.series(raw={"2026-11-02": Decimal("11.00")})
        value, reason = closing_value(self.position(), series, "2026-11-02", 100)
        self.assertIsNone(value)
        self.assertEqual(reason, "缺复权核对数据")

    def test_missing_qfq_entries_are_reported(self):
        series = self.series(qfq={"2026-10-30": Decimal("10.00")})
        value, reason = closing_value(self.position(), series, "2026-11-02", 100)
        self.assertIsNone(value)
        self.assertEqual(reason, "缺复权核对数据")

    def test_reference_drift_is_rejected(self):
        series = self.series(raw={"2026-10-30": Decimal("10.02"), "2026-11-02": Decimal("11.00")})
        value, reason = closing_value(self.position(), series, "2026-11-02", 100)
        self.assertIsNone(value)
        self.assertEqual(reason, "信号日收盘价待核对")

    def test_reference_drift_boundary_is_inclusive(self):
        # exactly 0.011 drift is rejected (>=); 0.010 passes
        drift = self.series(raw={"2026-10-30": Decimal("10.011"), "2026-11-02": Decimal("11.00")})
        self.assertEqual(closing_value(self.position(), drift, "2026-11-02", 100)[1], "信号日收盘价待核对")
        near = self.series(raw={"2026-10-30": Decimal("10.010"), "2026-11-02": Decimal("11.00")})
        self.assertEqual(closing_value(self.position(), near, "2026-11-02", 100), (110000, None))

    def test_adjustment_change_window_is_rejected(self):
        position = self.position(adjustment_change_day="2026-11-01")
        value, reason = closing_value(position, self.series(), "2026-11-02", 100)
        self.assertIsNone(value)
        self.assertEqual(reason, "公司行动待核对")
        # a day strictly before the window still values
        self.assertEqual(closing_value(position, self.series(), "2026-10-30", 100), (100000, None))

    def test_value_rounds_half_up(self):
        series = self.series(raw={"2026-10-30": Decimal("10.00"), "2026-11-02": Decimal("11.005")})
        self.assertEqual(closing_value(self.position(), series, "2026-11-02", 1), (1101, None))


class BookParsingTests(unittest.TestCase):
    """opposite_level / crosses_limit / matching_mode: the IOC book contract."""

    def test_buy_reads_the_ask_level(self):
        quote = {"ask": [{"price": 10.5, "size": 100}], "bid": [{"price": 10.4, "size": 200}]}
        self.assertEqual(opposite_level(quote, "buy"), (Decimal("10.5"), 100))

    def test_sell_reads_the_bid_level(self):
        quote = {"ask": [{"price": 10.5, "size": 100}], "bid": [{"price": 10.4, "size": 200}]}
        self.assertEqual(opposite_level(quote, "sell"), (Decimal("10.4"), 200))

    def test_missing_or_empty_level_is_rejected(self):
        for quote, label in (({}, "卖一"), ({"ask": []}, "卖一"), ({"bid": []}, "买一")):
            side = "buy" if label == "卖一" else "sell"
            with self.assertRaises(ValueError) as ctx:
                opposite_level(quote, side)
            self.assertIn(label + "缺少可核对的盘口价量", str(ctx.exception))

    def test_non_dict_level_is_rejected(self):
        with self.assertRaises(ValueError):
            opposite_level({"ask": [None]}, "buy")

    def test_invalid_price_is_rejected(self):
        for price in (True, 0, -1, 10**12 + 1, float("nan"), float("inf")):
            with self.subTest(price=price):
                with self.assertRaises(ValueError) as ctx:
                    opposite_level({"ask": [{"price": price, "size": 100}]}, "buy")
                self.assertIn("价格或挂单股数无效", str(ctx.exception))

    def test_invalid_size_is_rejected(self):
        for size in (True, -1, 10**14 + 1, 100.5):
            with self.subTest(size=size):
                with self.assertRaises(ValueError):
                    opposite_level({"ask": [{"price": 10.0, "size": size}]}, "buy")

    def test_integral_float_size_is_accepted(self):
        self.assertEqual(opposite_level({"ask": [{"price": 10.0, "size": 100.0}]}, "buy"), (Decimal("10.0"), 100))

    def test_crosses_limit_is_side_aware_and_inclusive(self):
        self.assertTrue(crosses_limit(Decimal("9.9"), Decimal("10"), "buy"))
        self.assertFalse(crosses_limit(Decimal("10.1"), Decimal("10"), "buy"))
        self.assertTrue(crosses_limit(Decimal("10.1"), Decimal("10"), "sell"))
        self.assertFalse(crosses_limit(Decimal("9.9"), Decimal("10"), "sell"))
        self.assertTrue(crosses_limit(Decimal("10"), Decimal("10"), "buy"))
        self.assertTrue(crosses_limit(Decimal("10"), Decimal("10"), "sell"))

    def test_matching_mode_accepts_only_the_two_modes(self):
        self.assertEqual(matching_mode("open"), "open")
        self.assertEqual(matching_mode(BOOK_IOC), BOOK_IOC)
        for value in ("OPEN", "ioc", "", None):
            with self.subTest(value=value):
                with self.assertRaises(ValueError) as ctx:
                    matching_mode(value)
                self.assertEqual(str(ctx.exception), "请选择有效的模拟撮合方式")


class DeadlineTests(unittest.TestCase):
    """deadline: the execution-expiry canon migrated in G008 (09:45 CN)."""

    def test_execution_end_is_nine_forty_five(self):
        self.assertEqual(EXECUTION_END, time(9, 45))

    def test_deadline_is_execution_end_on_the_trading_day(self):
        self.assertEqual(deadline("2026-12-08"), datetime(2026, 12, 8, 9, 45, tzinfo=CN))

    def test_deadline_ignores_the_time_component_of_the_input(self):
        self.assertEqual(deadline("2026-12-08T15:00:00+08:00"), datetime(2026, 12, 8, 9, 45, tzinfo=CN))

    def test_expiry_boundary_is_inclusive_at_nine_forty_five(self):
        day = "2026-12-08"
        before = datetime(2026, 12, 8, 9, 44, 59, tzinfo=CN)
        at_boundary = datetime(2026, 12, 8, 9, 45, 0, tzinfo=CN)
        after = datetime(2026, 12, 8, 9, 45, 1, tzinfo=CN)
        cutoff = deadline(day)
        self.assertLess(before, cutoff)
        self.assertGreaterEqual(at_boundary, cutoff)
        self.assertGreaterEqual(after, cutoff)

    def test_deadline_is_timezone_aware(self):
        self.assertEqual(deadline("2026-12-08").utcoffset(), timedelta(hours=8))


if __name__ == "__main__":
    unittest.main()
