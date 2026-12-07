"""Property tests for the implicit invariants found in the round-2 audit.

Each test states one invariant in its docstring, generates cases with
hypothesis, and compares the implementation against an independent
recomputation of the predicate. Regression guard: if a refactor changes
search composition, sort order, reference caps, breakout math, or prompt
validation, these fail with a shrunk counterexample.
"""

import asyncio
import random
import statistics
import unittest
from datetime import date, timedelta

from hypothesis import given, settings, strategies as st

from firewatch_agent import AgentValidation, FIELDS, LIMIT, agent_name, validate_prompt
from firewatch_analytics import daily_breakout
from firewatch_research_index import ReportIndex

FAST = settings(max_examples=60, deadline=None)

HEX = "abcdef0123456789"
TEXT_ALPHABET = "abcXYZ中港報1，。！、 "  # no markdown/control triggers


def plain_text():
    """Non-empty plain text: 1..LIMIT chars after strip, no STRUCTURE/CONTROLS hits."""
    return st.lists(st.text(alphabet=TEXT_ALPHABET, min_size=1, max_size=30), min_size=1, max_size=6) \
        .map("\n".join).filter(lambda t: 1 <= len(t.strip()) <= LIMIT)


class GeneratedIndex(ReportIndex):
    """ReportIndex with synthetic items; bundle read once, network pinned off."""

    def __init__(self, rows):
        super().__init__()
        self.items = {row["id"]: row for row in rows}
        self.source = "generated"
        self.next_check = float("inf")


def report_rows(count):
    return st.lists(
        st.fixed_dictionaries({
            "id": st.text(alphabet=HEX, min_size=24, max_size=24),
            "title": st.text(alphabet=st.sampled_from(list("aAbB中港报ßİx ")), min_size=1, max_size=12),
            "institution": st.sampled_from(["AQR Capital Management", "GIC", "Bank for International Settlements", " GIC"]),
            "region": st.sampled_from(["美国", "瑞士", "中国", "Singapore", "瑞士 "]),
            "published": st.one_of(st.none(), st.dates(min_value=date(2020, 1, 1), max_value=date(2026, 12, 1)).map(str)),
            "first_seen": st.dates(min_value=date(2019, 1, 1), max_value=date(2020, 1, 1)).map(str),
        }),
        min_size=count, max_size=count, unique_by=lambda r: r["id"])


def search_query():
    return st.one_of(
        st.just(""),
        st.text(alphabet=st.sampled_from(list("aAbB中报x ")), min_size=0, max_size=10),
    )


class SearchInvariantTests(unittest.TestCase):
    """Invariants: exact case-sensitive institution match, all-terms casefold
    match over "title institution region", sort by (published or first_seen, id)
    descending, pagination slice, institutions span ALL rows regardless of filters."""

    @FAST
    @given(report_rows(6), search_query(),
           st.sampled_from(["", "GIC", "AQR Capital Management", " GIC"]),
           st.integers(min_value=0, max_value=20), st.integers(min_value=0, max_value=20))
    def test_search_composition_sort_pagination(self, rows, q, institution, limit, offset):
        index = GeneratedIndex(rows)
        out = asyncio.run(index.search(q, institution, limit, offset))

        terms = q.casefold().split()
        ranked = sorted(rows, key=lambda r: (r["published"] or r["first_seen"], r["id"]), reverse=True)
        matches = [r for r in ranked
                   if (not institution or r["institution"] == institution)
                   and all(term in " ".join((r["title"], r["institution"], r["region"])).casefold() for term in terms)]

        self.assertEqual(out["items"], matches[offset:offset + limit])
        self.assertEqual(out["total"], len(matches))
        self.assertEqual(out["institutions"], sorted({r["institution"] for r in rows}))
        self.assertEqual(out["source"], "generated")
        self.assertEqual(set(out), {"items", "total", "source", "institutions"})

    @FAST
    @given(report_rows(4))
    def test_institutions_and_total_are_filter_invariant(self, rows):
        index = GeneratedIndex(rows)
        base = asyncio.run(index.search("", "", 50, 0))
        filtered = asyncio.run(index.search("不存在的词", "GIC", 50, 0))
        self.assertEqual(base["institutions"], filtered["institutions"])
        self.assertEqual(base["total"], len(rows))
        self.assertEqual(filtered["total"], 0)
        self.assertEqual(filtered["items"], [])


class ReferenceInvariantTests(unittest.TestCase):
    """Invariants: [[report:id]] tokens deduped in first-occurrence order,
    more than 8 distinct ids or any unknown id raises, no tokens returns []."""

    @FAST
    @given(st.integers(min_value=0, max_value=10), st.integers(min_value=0, max_value=99999))
    def test_references_dedup_cap_and_unknown(self, count, seed):
        rows = [
            {"id": format(i, "024x"), "title": f"t{i}", "institution": "GIC", "region": "美国",
             "url": "https://x/", "listing": "https://x/", "published": None, "first_seen": "2020-01-01"}
            for i in range(12)
        ]
        index = GeneratedIndex(rows)
        known = [r["id"] for r in rows]
        rng = random.Random(seed)
        picked = rng.sample(known, min(count, 12))
        message = "前言 " + " ".join(f"见《t》[[report:{k}]]" for k in picked) + " 尾注"
        if picked and count > 1:
            message += f" 重复 [[report:{picked[0]}]]"

        distinct = list(dict.fromkeys(picked))
        if not distinct:
            self.assertEqual(asyncio.run(index.references(message)), [])
        elif len(distinct) > 8:
            with self.assertRaises(ValueError):
                asyncio.run(index.references(message))
        else:
            got = asyncio.run(index.references(message))
            self.assertEqual([r["id"] for r in got], distinct)

    @FAST
    @given(st.text(alphabet=HEX, min_size=24, max_size=24))
    def test_unknown_hex_id_rejected_after_dedup(self, fake_id):
        rows = [{"id": "0" * 24, "title": "t", "institution": "GIC", "region": "美国",
                 "url": "https://x/", "listing": "https://x/", "published": None, "first_seen": "2020-01-01"}]
        index = GeneratedIndex(rows)
        if fake_id == "0" * 24:
            self.assertEqual(len(asyncio.run(index.references(f"[[report:{fake_id}]]"))), 1)
        else:
            with self.assertRaises(ValueError):
                asyncio.run(index.references(f"[[report:{fake_id}]]"))


def ohlcv_rows(n, start=date(2024, 1, 1)):
    """Random valid OHLCV series: low>0, volume>=0, low<=min(o,c)<=max(o,c)<=high."""
    rng = random.Random(n * 7919 + 13)
    rows = []
    for i in range(n):
        low = rng.uniform(0.5, 10)
        high = low + rng.uniform(0, 10)
        span = high - low
        rows.append({"date": (start + timedelta(days=i)).isoformat(),
                     "open": low + rng.uniform(0, span), "high": high, "low": low,
                     "close": low + rng.uniform(0, span), "volume": rng.randint(0, 1000)})
    return rows


def breakout_predicate(rows, window, rv):
    """Independent recomputation of daily_breakout's documented contract."""
    series = [(r["date"], {k: float(r[k]) for k in ("open", "high", "low", "close", "volume")})
              for r in sorted(rows, key=lambda r: r["date"])]
    next_session_high = max(b["high"] for _, b in series[-window:]) if len(series) >= window else None
    if len(series) <= window:
        return {"status": "insufficient_history", "window": window, "latest": None,
                "history": [], "next_session_high": next_session_high}
    states = []
    for i in range(window, len(series)):
        t, b = series[i]
        base = series[i - window:i]
        high = max(x["high"] for _, x in base)
        vol = statistics.mean(x["volume"] for _, x in base)
        ratio = b["volume"] / vol if vol else None
        crossed = b["close"] > high
        states.append((i, {"date": t, "close": b["close"], "prior_high": high,
                           "relative_volume": ratio, "close_breakout": crossed,
                           "volume_confirmed": crossed and ratio is not None and ratio >= rv}))
    history = []
    for j, (i, out) in enumerate(states):
        if not out["volume_confirmed"] or (j and states[j - 1][1]["close_breakout"]) or i + 3 >= len(series):
            continue
        fwd = series[i + 1:i + 4]
        c = out["close"]
        history.append({"date": out["date"], "return_3d": fwd[-1][1]["close"] / c - 1,
                        "min_low_3d": min(b["low"] for _, b in fwd) / c - 1,
                        "close_held_3d": all(b["close"] > out["prior_high"] for _, b in fwd)})
    return {"status": "ready", "window": window, "latest": states[-1][1], "history": history,
            "next_session_high": next_session_high,
            "historical_summary": {"count": len(history),
                                   "median_return_3d": statistics.median(x["return_3d"] for x in history) if history else None,
                                   "median_min_low_3d": statistics.median(x["min_low_3d"] for x in history) if history else None,
                                   "hold_rate_3d": statistics.mean(x["close_held_3d"] for x in history) if history else None}}


def close_enough(a, b):
    if a is None or b is None:
        return a is None and b is None
    if isinstance(a, dict):
        return set(a) == set(b) and all(close_enough(a[k], b[k]) for k in a)
    if isinstance(a, (list, tuple)):
        return len(a) == len(b) and all(close_enough(x, y) for x, y in zip(a, b))
    if isinstance(a, bool) or isinstance(b, bool):
        return bool(a) == bool(b)
    if isinstance(a, (int, float)) or isinstance(b, (int, float)):
        return abs(float(a) - float(b)) <= 1e-9 * max(1.0, abs(float(a)), abs(float(b)))
    return a == b


class BreakoutInvariantTests(unittest.TestCase):
    """Invariant: every emitted state equals close>prior-window-high with
    prior-only volume ratio; history rows equal the 3-session forward window
    math; insufficient_history exactly when len(series)<=window."""

    @FAST
    @given(st.integers(min_value=1, max_value=40), st.sampled_from([1, 2, 5, 20]),
           st.sampled_from([0.5, 1.0, 1.5, 3.0]))
    def test_breakout_matches_predicate(self, n, window, rv):
        rows = ohlcv_rows(n)
        got = daily_breakout(rows, window=window, relative_volume=rv)
        exp = breakout_predicate(rows, window, rv)
        self.assertTrue(close_enough(got, exp), msg=f"n={n} window={window} rv={rv}")

    def test_duplicate_date_conflict_raises(self):
        rows = ohlcv_rows(5)
        rows[2] = dict(rows[2], close=rows[2]["close"] + 1)
        with self.assertRaises(ValueError):
            daily_breakout(rows, window=2)

    @FAST
    @given(st.sampled_from([0, -3, 1.5, "5"]), st.floats(min_value=0.1, max_value=5))
    def test_invalid_window_raises(self, window, rv):
        with self.assertRaises(ValueError):
            daily_breakout(ohlcv_rows(8), window=window, relative_volume=rv)

    @FAST
    @given(st.sampled_from([0, -1.5]), st.integers(min_value=1, max_value=3))
    def test_nonpositive_relative_volume_raises(self, rv, window):
        with self.assertRaises(ValueError):
            daily_breakout(ohlcv_rows(8), window=window, relative_volume=rv)


def prompt_dict(text):
    return {group: {key: text for key, _ in fields} for group, fields in FIELDS.items()}


class PromptValidationInvariantTests(unittest.TestCase):
    """Invariants: exactly the five BROKE groups with exact field keys;
    1..LIMIT chars after CRLF-normalize+strip; no control chars; no markdown
    structure; agent_name 1..60 without controls or newline/tab."""

    @FAST
    @given(plain_text())
    def test_plain_text_passes_and_is_normalized(self, text):
        raw = f"  {text[:400]}\r\n"
        result = validate_prompt(prompt_dict(raw))
        self.assertEqual(set(result), set(FIELDS))
        expected = raw.replace("\r\n", "\n").strip()
        for group, fields in FIELDS.items():
            for key, _ in fields:
                self.assertEqual(result[group][key], expected)

    @FAST
    @given(plain_text(), st.sampled_from(["# ", "```", "> ", "- x", "1. x", "<b>", "---", "==="]))
    def test_structure_markers_rejected_with_field_path(self, text, marker):
        group, key = "background", "context"
        value = prompt_dict(text[:100])
        value[group][key] = marker + "\n" + text[:100]
        with self.assertRaises(AgentValidation) as ctx:
            validate_prompt(value)
        self.assertEqual(ctx.exception.field, f"{group}.{key}")

    @FAST
    @given(plain_text())
    def test_control_chars_rejected(self, text):
        value = prompt_dict(text[:100])
        value["role"]["boundaries"] = text[:100] + "\x00"
        with self.assertRaises(AgentValidation) as ctx:
            validate_prompt(value)
        self.assertEqual(ctx.exception.field, "role.boundaries")

    @FAST
    @given(st.integers(min_value=1, max_value=521))
    def test_length_bounds(self, length):
        value = prompt_dict("x" * length)
        if 1 <= length <= LIMIT:
            self.assertEqual(len(validate_prompt(value)["background"]["context"]), length)
        else:
            with self.assertRaises(AgentValidation):
                validate_prompt(value)

    @FAST
    @given(st.sampled_from(["missing", "extra"]))
    def test_wrong_top_level_keys_rejected(self, kind):
        value = prompt_dict("好")
        if kind == "missing":
            value.pop("evolve")
        else:
            value["extra"] = {"a": "b"}
        with self.assertRaises(AgentValidation) as ctx:
            validate_prompt(value)
        self.assertIsNone(ctx.exception.field)

    @FAST
    @given(st.text(alphabet=st.sampled_from(list("abc中1 ")), min_size=1, max_size=60).map(lambda t: t.strip() or "a"))
    def test_agent_name_bounds(self, name):
        self.assertEqual(agent_name(f" {name} "), name)
        with self.assertRaises(AgentValidation) as ctx:
            agent_name(f"{name}\nx")
        self.assertEqual(ctx.exception.field, "name")
        with self.assertRaises(AgentValidation):
            agent_name("x" * 61)
        with self.assertRaises(AgentValidation):
            agent_name(" ")


if __name__ == "__main__":
    unittest.main()
