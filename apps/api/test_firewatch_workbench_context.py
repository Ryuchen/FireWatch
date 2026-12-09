"""Contract tests for the bounded page-snapshot validator (workbench context).

`page_context` is the gate between the research request body and the chat
engine: every branch here is a user-visible error message, so the matrix is
pinned branch by branch (firewatch_chat.py calls it at the research entry).
"""

import unittest

from firewatch_workbench_context import page_context


def regular(**over):
    snap = {"kind": "stock", "title": "个股详情", "text": "材料正文", "symbols": ["SH600000"]}
    snap.update(over)
    return snap


def ranked(**over):
    snap = {"kind": "ranked", "title": "排名复核", "text": "复核材料",
            "symbols": ["SH600000", "000001"],
            "rows": [{"symbol": "sh600000", "date": "2024-06-14", "summary": "摘要一"},
                     {"symbol": "sz000001", "date": None, "summary": "摘要二"}]}
    snap.update(over)
    return snap


class PageContextTests(unittest.TestCase):
    def test_none_passthrough(self):
        self.assertIsNone(page_context(None, ["SH600000"]))

    def test_valid_regular_snapshot_normalizes_and_strips(self):
        # CN codes canonicalize to the lowercase exchange-prefixed form.
        ctx = page_context(regular(title=" 个股详情 ", text=" 材料正文 ", symbols=["SH600000"]), ["sh600000"])
        self.assertEqual(ctx["kind"], "stock")
        self.assertEqual(ctx["title"], "个股详情")
        self.assertEqual(ctx["text"], "材料正文")
        self.assertEqual(ctx["symbols"], ["sh600000"])
        self.assertNotIn("rows", ctx)

    def test_non_dict_rejected(self):
        with self.assertRaises(ValueError):
            page_context(["stock", "个股详情"], ["SH600000"])

    def test_exact_key_set_required(self):
        snap = regular()
        del snap["text"]
        with self.assertRaisesRegex(ValueError, "Invalid page snapshot"):
            page_context(snap, ["SH600000"])
        with self.assertRaisesRegex(ValueError, "Invalid page snapshot"):
            page_context(regular(extra="x"), ["SH600000"])

    def test_ranked_requires_rows_key_and_vice_versa(self):
        snap = ranked()
        del snap["rows"]
        with self.assertRaisesRegex(ValueError, "Invalid page snapshot"):
            page_context(snap, ["SH600000", "000001"])
        with self.assertRaisesRegex(ValueError, "Invalid page snapshot"):
            page_context(regular(rows=[]), ["SH600000"])

    def test_unknown_kind_rejected(self):
        with self.assertRaises(ValueError):
            page_context(regular(kind="bogus"), ["SH600000"])

    def test_title_bounds(self):
        for title in ("", "   ", "x" * 121):
            with self.assertRaises(ValueError):
                page_context(regular(title=title), ["SH600000"])

    def test_text_bound(self):
        with self.assertRaises(ValueError):
            page_context(regular(text="x" * 3001), ["SH600000"])

    def test_symbols_must_match_scope(self):
        with self.assertRaisesRegex(ValueError, "research scope"):
            page_context(regular(symbols=["000001"]), ["SH600000"])

    def test_duplicate_symbols_rejected(self):
        with self.assertRaisesRegex(ValueError, "research scope"):
            page_context(regular(symbols=["SH600000", "sh600000"]), ["SH600000"])

    def test_non_string_symbol_rejected(self):
        with self.assertRaises(ValueError):
            page_context(regular(symbols=[600000]), ["SH600000"])

    def test_regular_symbol_bound_six(self):
        symbols = [f"SH{600000 + index}" for index in range(7)]
        with self.assertRaises(ValueError):
            page_context(regular(symbols=symbols), symbols)

    def test_empty_symbols_need_report_or_mind_with_text(self):
        with self.assertRaisesRegex(ValueError, "selected material"):
            page_context(regular(symbols=[]), [])
        ctx = page_context(regular(kind="report", symbols=[]), [])
        self.assertEqual(ctx["symbols"], [])
        with self.assertRaisesRegex(ValueError, "selected material"):
            page_context(regular(kind="report", symbols=[], text="   "), [])

    def test_valid_ranked_snapshot(self):
        ctx = page_context(ranked(), ["SH600000", "000001"])
        self.assertEqual(ctx["kind"], "ranked")
        self.assertEqual([row["symbol"] for row in ctx["rows"]], ["sh600000", "sz000001"])

    def test_ranked_rows_must_match_symbol_count(self):
        with self.assertRaisesRegex(ValueError, "Ranked rows"):
            page_context(ranked(rows=ranked()["rows"][:1]), ["SH600000", "000001"])

    def test_ranked_row_exact_keys(self):
        rows = ranked()["rows"]
        rows[0] = {"symbol": "SH600000", "summary": "摘要一"}
        with self.assertRaises(ValueError):
            page_context(ranked(rows=rows), ["SH600000", "000001"])

    def test_ranked_row_symbol_must_match_normalized(self):
        rows = ranked()["rows"]
        rows[0]["symbol"] = "SH600000"
        with self.assertRaises(ValueError):
            page_context(ranked(rows=rows), ["SH600000", "000001"])

    def test_ranked_summary_bounds(self):
        rows = ranked()["rows"]
        rows[0]["summary"] = "x" * 1001
        with self.assertRaises(ValueError):
            page_context(ranked(rows=rows), ["SH600000", "000001"])

    def test_ranked_date_must_be_canonical_or_none(self):
        rows = ranked()["rows"]
        rows[0]["date"] = "2024-6-14"
        with self.assertRaises(ValueError):
            page_context(ranked(rows=rows), ["SH600000", "000001"])
        rows[0]["date"] = "not-a-date"
        with self.assertRaises(ValueError):
            page_context(ranked(rows=rows), ["SH600000", "000001"])

    def test_ranked_symbol_bound_ten(self):
        symbols = [f"SH{600000 + index}" for index in range(11)]
        rows = [{"symbol": symbol, "date": None, "summary": "摘要"} for symbol in symbols]
        with self.assertRaises(ValueError):
            page_context(ranked(symbols=symbols, rows=rows), symbols)


if __name__ == "__main__":
    unittest.main()
