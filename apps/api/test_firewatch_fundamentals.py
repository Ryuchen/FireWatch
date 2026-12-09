"""Contract tests for the point-in-time fundamentals/contracts evidence parsers.

This module is the screening pipeline's evidence spine (firewatch_screening
calls parse_financials / parse_contracts / fundamental_records /
fundamental_report): every validator branch produces a user-visible error or a
report line, and the cutoff semantics are what keep the evidence
point-in-time. Pinned branch by branch.
"""

import unittest
from datetime import datetime

from firewatch_fundamentals import (
    CONTRACT_STAGES,
    _amount,
    _money,
    _source,
    _text,
    fundamental_records,
    fundamental_report,
    parse_contracts,
    parse_financials,
)

CUTOFF = datetime.fromisoformat("2024-06-30T23:59:59+08:00")


def source(title="财报", url="https://example.com/filing", published="2024-04-25T18:00:00+08:00"):
    return {"title": title, "url": url, "published_at": published}


def fin_raw(**over):
    raw = {"filing": source(), "period_end": "2024-03-31",
           "ttm_adjusted_profit_cny": 1_200_000_000,
           "adjusted_profit_cny": 1_100_000_000,
           "prior_year_adjusted_profit_cny": 900_000_000,
           "latest_quarter_adjusted_profit_cny": 300_000_000,
           "operating_cash_flow_cny": 1_500_000_000,
           "cash_capex_cny": 200_000_000,
           "receivables_cny": 400_000_000,
           "flags": ["distorted_base"]}
    raw.update(over)
    return raw


def cap_raw(**over):
    cap = {"date": "2024-06-14", "amount_cny": 50_000_000_000,
           "source": source(title="市值快照", url="https://example.com/cap", published="2024-06-14T16:00:00+08:00")}
    cap.update(over)
    return cap


def contract(stage="award", subject="供货协议", published="2024-05-10T10:00:00+08:00", **over):
    item = {"stage": stage, "subject": subject,
            "source": source(title="合同公告", url="https://example.com/contract", published=published)}
    item.update(over)
    return item


class TextAmountSourceTests(unittest.TestCase):
    def test_text_collapses_whitespace(self):
        self.assertEqual(_text("  a   b  ", "字段"), "a b")

    def test_text_rejects_non_string_empty_and_over_limit(self):
        for bad in (None, 123, "", "   ", "x" * 241):
            with self.assertRaises(ValueError):
                _text(bad, "字段")
        self.assertEqual(len(_text("x" * 240, "字段")), 240)

    def test_amount_none_passthrough(self):
        self.assertIsNone(_amount(None, "字段"))

    def test_amount_accepts_finite_numbers(self):
        self.assertEqual(_amount(1_000, "字段"), 1_000)
        self.assertEqual(_amount(-1_000, "字段"), -1_000)

    def test_amount_rejects_bool_string_and_nonfinite(self):
        for bad in (True, False, "1000", float("inf"), float("nan")):
            with self.assertRaises(ValueError):
                _amount(bad, "字段")

    def test_amount_nonnegative_bound(self):
        with self.assertRaises(ValueError):
            _amount(-1, "字段", nonnegative=True)
        self.assertEqual(_amount(0, "字段", nonnegative=True), 0)

    def test_source_converts_to_cn_and_keeps_fields(self):
        parsed = _source(source(published="2024-04-25T18:00:00+08:00"))
        self.assertEqual(parsed["title"], "财报")
        self.assertEqual(parsed["url"], "https://example.com/filing")
        self.assertEqual(parsed["published_at"].utcoffset().total_seconds(), 8 * 3600)

    def test_source_rejects_non_https_credential_and_whitespace_urls(self):
        for url in ("http://example.com/filing", "https://user:pass@example.com/f", "https://example.com/a b"):
            with self.assertRaises(ValueError):
                _source(source(url=url))

    def test_source_requires_tz_aware_published_at(self):
        with self.assertRaises(ValueError):
            _source(source(published="2024-04-25T18:00:00"))


class ParseFinancialsTests(unittest.TestCase):
    def test_filing_after_cutoff_is_dropped(self):
        raw = fin_raw(filing=source(published="2024-07-01T18:00:00+08:00"))
        self.assertIsNone(parse_financials(raw, CUTOFF))

    def test_period_end_after_filing_date_rejected(self):
        with self.assertRaisesRegex(ValueError, "期末"):
            parse_financials(fin_raw(period_end="2024-04-26"), CUTOFF)

    def test_valid_snapshot_carries_every_field(self):
        snap = parse_financials(fin_raw(), CUTOFF)
        self.assertEqual(snap["ttm_adjusted_profit_cny"], 1_200_000_000)
        self.assertEqual(snap["cash_capex_cny"], 200_000_000)
        self.assertEqual(snap["period_end"], "2024-03-31")
        self.assertEqual(snap["filing"]["title"], "财报")
        self.assertEqual(snap["flags"], ["distorted_base"])

    def test_missing_fields_default_to_none(self):
        raw = fin_raw()
        for key in ("ttm_adjusted_profit_cny", "receivables_cny"):
            del raw[key]
        snap = parse_financials(raw, CUTOFF)
        self.assertIsNone(snap["ttm_adjusted_profit_cny"])
        self.assertIsNone(snap["receivables_cny"])

    def test_unknown_flag_rejected_and_known_flags_deduped(self):
        with self.assertRaisesRegex(ValueError, "flags"):
            parse_financials(fin_raw(flags=["bogus"]), CUTOFF)
        snap = parse_financials(fin_raw(flags=["distorted_base", "distorted_base", "consolidation_change"]), CUTOFF)
        self.assertEqual(snap["flags"], ["distorted_base", "consolidation_change"])

    def test_negative_cash_capex_rejected(self):
        with self.assertRaises(ValueError):
            parse_financials(fin_raw(cash_capex_cny=-1), CUTOFF)

    def test_market_cap_snapshot_attached(self):
        snap = parse_financials(fin_raw(market_cap=cap_raw()), CUTOFF)
        self.assertEqual(snap["market_cap"]["amount"], 50_000_000_000)
        self.assertEqual(snap["market_cap"]["date"], "2024-06-14")
        self.assertNotIn("valuation_gap", snap)

    def test_market_cap_source_before_close_rejected(self):
        cap = cap_raw(source=source(published="2024-06-14T14:00:00+08:00"))
        with self.assertRaisesRegex(ValueError, "收盘"):
            parse_financials(fin_raw(market_cap=cap), CUTOFF)

    def test_market_cap_source_after_cutoff_omitted(self):
        cap = cap_raw(source=source(published="2024-07-01T16:00:00+08:00"))
        snap = parse_financials(fin_raw(market_cap=cap), CUTOFF)
        self.assertNotIn("market_cap", snap)
        self.assertNotIn("valuation_gap", snap)

    def test_market_cap_must_be_positive(self):
        with self.assertRaisesRegex(ValueError, "大于零"):
            parse_financials(fin_raw(market_cap=cap_raw(amount_cny=0)), CUTOFF)

    def test_valuation_gap_when_filing_published_after_cap_close(self):
        raw = fin_raw(filing=source(published="2024-06-20T18:00:00+08:00"), market_cap=cap_raw())
        snap = parse_financials(raw, CUTOFF)
        self.assertNotIn("market_cap", snap)
        self.assertEqual(snap["valuation_gap"], "财报披露晚于估值日收盘")


class ParseContractsTests(unittest.TestCase):
    def test_non_list_rejected(self):
        with self.assertRaises(ValueError):
            parse_contracts({"stage": "award"}, CUTOFF)

    def test_valid_event_shape(self):
        events = parse_contracts([contract(counterparty="某客户", amount_cny=5_000_000)], CUTOFF)
        self.assertEqual(len(events), 1)
        event = events[0]
        self.assertEqual(event["stage"], "award")
        self.assertEqual(event["subject"], "供货协议")
        self.assertEqual(event["counterparty"], "某客户")
        self.assertEqual(event["amount"], 5_000_000)

    def test_item_after_cutoff_skipped(self):
        events = parse_contracts([contract(published="2024-07-01T10:00:00+08:00")], CUTOFF)
        self.assertEqual(events, [])

    def test_unknown_stage_rejected(self):
        with self.assertRaisesRegex(ValueError, "未知合同证据阶段"):
            parse_contracts([contract(stage="rumor")], CUTOFF)

    def test_events_sorted_by_published_at_descending(self):
        events = parse_contracts([contract(published="2024-05-10T10:00:00+08:00"),
                                  contract(published="2024-06-01T10:00:00+08:00"),
                                  contract(published="2024-04-01T10:00:00+08:00")], CUTOFF)
        self.assertEqual([event["source"]["published_at"].month for event in events], [6, 5, 4])

    def test_negative_amount_rejected(self):
        with self.assertRaises(ValueError):
            parse_contracts([contract(amount_cny=-1)], CUTOFF)


class RecordsAndMoneyTests(unittest.TestCase):
    def test_records_carry_channels_and_contexts(self):
        row = {"symbol": "SH600000",
               "financials": parse_financials(fin_raw(market_cap=cap_raw()), CUTOFF),
               "contracts": parse_contracts([contract()], CUTOFF)}
        records = fundamental_records(row)
        channels = [record["channel"] for record in records]
        self.assertEqual(channels, ["filing", "market_cap", "contract"])
        self.assertEqual(records[0]["context"], "财报期末 2024-03-31")
        self.assertEqual(records[1]["context"], "估值日 2024-06-14")
        self.assertEqual(records[2]["context"], CONTRACT_STAGES["award"] + " · 供货协议")
        for record in records:
            self.assertEqual(record["provider"], "dataset")
            self.assertEqual(record["status"], "available")
            self.assertFalse(record["stale"])

    def test_records_empty_for_row_without_evidence(self):
        self.assertEqual(fundamental_records({"symbol": "SH600000"}), [])

    def test_contract_records_capped_at_ten(self):
        row = {"symbol": "SH600000", "contracts": parse_contracts([contract() for _ in range(12)], CUTOFF)}
        records = fundamental_records(row)
        self.assertEqual(sum(1 for record in records if record["channel"] == "contract"), 10)

    def test_money_units(self):
        self.assertEqual(_money(None), "未知")
        self.assertEqual(_money(120_000_000), "1.20 亿元")
        self.assertEqual(_money(-120_000_000), "-1.20 亿元")
        self.assertEqual(_money(12_000_000), "1,200.00 万元")
        self.assertEqual(_money(9_999), "9,999.00 元")


class FundamentalReportTests(unittest.TestCase):
    def name(self, row):
        return row["symbol"]

    def test_empty_evidence_yields_default_lines(self):
        lines = fundamental_report([], self.name)
        self.assertEqual(lines[0], "基本面证据待核验")
        self.assertEqual(len(lines), 3)

    def test_supplied_row_renders_pe_and_periods(self):
        row = {"symbol": "SH600000", "financials": parse_financials(fin_raw(market_cap=cap_raw()), CUTOFF)}
        lines = fundamental_report([row], self.name)
        self.assertTrue(any("SH600000" in line for line in lines))
        self.assertTrue(any("PE 41.67 倍" in line for line in lines))
        self.assertTrue(any("财报期末 2024-03-31" in line for line in lines))

    def test_peer_group_median_line(self):
        rows = [
            {"symbol": "SH600000",
             "financials": parse_financials(fin_raw(market_cap=cap_raw()), CUTOFF)},
            {"symbol": "000001",
             "financials": parse_financials(fin_raw(ttm_adjusted_profit_cny=600_000_000,
                                                    market_cap=cap_raw(amount_cny=30_000_000_000)), CUTOFF)},
        ]
        lines = fundamental_report(rows, self.name)
        cross = [line for line in lines if "同日同财报期估值横评" in line]
        self.assertEqual(len(cross), 1)
        self.assertIn("45.83", cross[0])

    def test_fallback_line_when_peer_group_too_small(self):
        row = {"symbol": "SH600000", "financials": parse_financials(fin_raw(market_cap=cap_raw()), CUTOFF)}
        lines = fundamental_report([row], self.name)
        self.assertTrue(any("至少两只" in line for line in lines))

    def test_display_capped_at_twenty_five_supplied_rows(self):
        rows = [{"symbol": f"SH{600000 + index}",
                 "financials": parse_financials(fin_raw(), CUTOFF)} for index in range(26)]
        lines = fundamental_report(rows, self.name)
        self.assertTrue(any("以上展示前 25 个" in line and "其余 1 只" in line for line in lines))


if __name__ == "__main__":
    unittest.main()
