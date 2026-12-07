import unittest
from decimal import Decimal

from firewatch_strategy_definitions import execution_rules
from firewatch_strategy_risk import EXPOSURES, budget_fit_lots, sized_entry


class OpeningExposureTests(unittest.TestCase):
    def test_caps_are_opt_in_and_zero_is_distinct_from_absent(self):
        self.assertTrue(set(EXPOSURES).isdisjoint(execution_rules({})))
        self.assertEqual(execution_rules({"group_exposure_pct": 0.0, "gross_exposure_pct": 7.25})["group_exposure_pct"], 0)
        for value in (True, -1, 100.01, 7.001, "10", float("nan")):
            with self.subTest(value=value), self.assertRaises(ValueError):
                execution_rules({"stock_exposure_pct": value})

    def test_at_exact_limit_one_cent_of_fees_changes_the_last_lot(self):
        rules = execution_rules({"stock_exposure_pct": 10})
        args = ("sh600017", Decimal(10), 3_000_000, 20_000_000, {}, {}, {}, {}, rules)
        self.assertEqual(sized_entry(*args, lambda amount: 0)[0], 2000)
        qty, reason, audit = sized_entry(*args, lambda amount: 1)
        self.assertEqual((qty, reason, audit["requested_quantity"], audit["nav_after"]), (1900, None, 2900, 19_999_999))
        self.assertEqual(audit["limits"][0]["ceiling"], 1_999_999)

    def test_each_overlapping_sector_counts_whole_holdings_but_gross_counts_once(self):
        positions = {"old": 1400}
        groups = {"old": ["甲", "乙"], "new": ["甲", "乙"]}
        qty, reason, audit = sized_entry("new", Decimal(10), 100_000, 600_000, positions, {"old": Decimal(10)}, {},
                                         groups, execution_rules({"group_exposure_pct": 75, "gross_exposure_pct": 80}), lambda a: 0)
        self.assertEqual((qty, reason, audit["nav_before"]), (100, None, 2_000_000))
        self.assertEqual([(r["before"], r["after"]) for r in audit["limits"]], [(1_400_000, 1_500_000)] * 3)

    def test_fee_may_breach_an_unrelated_holding_and_both_of_its_concepts(self):
        qty, reason, audit = sized_entry("new", Decimal(10), 120_000, 800_000, {"old": 200}, {"old": Decimal(10)},
                                         {}, {"old": ["甲", "丙"], "new": ["乙"]},
                                         execution_rules({"stock_exposure_pct": 20, "group_exposure_pct": 20}), lambda a: 5000)
        self.assertEqual((qty, audit["requested_quantity"]), (0, 100))
        self.assertIn("敞口", reason)
        self.assertEqual({limit["name"] for limit in audit["limits"] if limit["binding"]}, {"old", "甲", "丙"})
        self.assertEqual(audit["nav_after"], audit["nav_before"])

    def test_zero_cap_missing_open_and_excess_fee_explain_the_block(self):
        def size(rules, positions=None, charge=0):
            return sized_entry("new", Decimal(1), 2_000_000, 20_000_000, positions or {}, {}, {"old": "停牌"},
                               {}, execution_rules(rules), lambda a: charge)
        self.assertIn("敞口", size({"gross_exposure_pct": 0})[1])
        missing = size({"gross_exposure_pct": 20}, {"old": 100})[2]
        self.assertIsNone(missing["nav_before"])
        self.assertEqual(missing["missing_marks"], [{"symbol": "old", "reason": "停牌"}])
        self.assertIn("费用超过", size({"gross_exposure_pct": .3}, charge=70000)[1])


class BudgetFitTests(unittest.TestCase):
    def test_largest_affordable_lot_count_with_fees(self):
        seen = []

        def half_fee(gross):
            seen.append(gross)
            return gross // 2

        # 2500-yuan budget, 10-yuan price, lot 100: 200 shares cost 3000 yuan with fees; 100 fit.
        self.assertEqual(budget_fit_lots(Decimal(10), 100, 250_000, half_fee), 100)
        self.assertEqual(seen[0], 200_000)

    def test_zero_when_one_lot_plus_fees_exceeds_the_budget(self):
        self.assertEqual(budget_fit_lots(Decimal(10), 100, 149_999, lambda gross: gross // 2), 0)

    def test_negative_budget_and_ten_million_share_cap(self):
        self.assertEqual(budget_fit_lots(Decimal(10), 100, -5_000, lambda gross: 0), 0)
        self.assertEqual(budget_fit_lots(Decimal("0.01"), 100, 10**12, lambda gross: 0), 10_000_000)
