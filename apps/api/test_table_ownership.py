"""Guard test: single-owner SQL writes/DDL and explicit allowlist for cross-table read JOINs.

Cross-module write/DDL and cross-module direct SELECT on a single non-owned table are
forbidden: callers go through module-level helpers in the table's owner module. Four
pre-existing multi-table read-only queries are pinned by SHA-256 of their normalized SQL
template so new JOINs cannot sneak in silently, and the allowlist must stay exact (stale
entries fail). Dynamic table-target interpolation is pinned to two known own-table cases.
"""

import ast
import hashlib
import re
import unittest
from pathlib import Path

API_DIR = Path(__file__).resolve().parent
CREATE_RE = re.compile(r"\bCREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?[\"'`\[]?(\w+)", re.I)

PATTERNS = (
    ("write", re.compile(r"INSERT\s+(?:OR\s+\w+\s+)?INTO\s+[\"'`\[]?(\w+)", re.I)),
    ("write", re.compile(r"REPLACE\s+INTO\s+[\"'`\[]?(\w+)", re.I)),
    ("write", re.compile(r"UPDATE\s+[\"'`\[]?(\w+)\s+SET\b", re.I)),
    ("write", re.compile(r"DELETE\s+FROM\s+[\"'`\[]?(\w+)", re.I)),
    ("write", re.compile(r"ALTER\s+TABLE\s+[\"'`\[]?(\w+)", re.I)),
    ("read", re.compile(r"FROM\s+[\"'`\[]?(\w+)", re.I)),
    ("read", re.compile(r"JOIN\s+[\"'`\[]?(\w+)", re.I)),
)
DYNAMIC_RE = re.compile(r"\b(?:FROM|INTO|UPDATE)\s+__DYN__", re.I)

ALLOWED_CROSS_READ_SHA = {
    ("firewatch_paper_liquidity.py", "6b465daa19c7795164d71b70911059b9182195ed3155006f38d633a726487d26"),
    ("firewatch_paper_orders.py", "3a0ad3e0d9099a8c3b71f87fdf062bbf9fb9a2ad486227f8ab658ed0f60532dd"),
    ("firewatch_paper_orders.py", "ed25be1789438ad02dd579a541fcb4755bb903e67cbd4faca616321659ca5445"),
    ("firewatch_paper_strategy.py", "2ee941c2246b5451c027bd036b7d61ea5e65824aacd7c71fe5542a46274c8948"),
}

ALLOWED_DYNAMIC_TEMPLATES = {
    ("firewatch_evolution.py", "delete from __dyn__ where campaign=? and client=? and account=?"),
    ("firewatch_paper.py", "select coalesce(max(id),0) from __dyn__ where client=? and account=?"),
}


def module_templates(path):
    """Extract non-docstring string templates; f-string interpolations become __DYN__."""
    tree = ast.parse(path.read_text(encoding="utf-8"))
    doc_ids = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) and node.body:
            first = node.body[0]
            if isinstance(first, ast.Expr) and isinstance(first.value, ast.Constant) and isinstance(first.value.value, str):
                doc_ids.add(id(first.value))
    out = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Constant) and isinstance(node.value, str) and id(node) not in doc_ids:
            out.append(node.value)
        elif isinstance(node, ast.JoinedStr):
            out.append("".join(v.value if isinstance(v, ast.Constant) and isinstance(v.value, str) else "__DYN__"
                               for v in node.values))
    return out


def production_files():
    return sorted(p for p in API_DIR.rglob("*.py")
                  if not p.name.startswith("test_")
                  and not any(part.startswith(".") or part == "vendor" for part in p.relative_to(API_DIR).parts))


def norm_template(text):
    return " ".join(text.split()).lower()


def collect_owners(files):
    owners = {}
    for path in files:
        for template in module_templates(path):
            for match in CREATE_RE.finditer(template):
                owners.setdefault(match.group(1).lower(), set()).add(path.name)
    return owners


def scan_violations(templates_by_file, owners, allow_read, allow_dyn):
    all_tables = set(owners)
    violations = []
    used_read, used_dyn = set(), set()
    for fname, templates in sorted(templates_by_file.items()):
        for template in templates:
            cross_write, cross_read = set(), set()
            for kind, regex in PATTERNS:
                for match in regex.finditer(template):
                    table = match.group(1).lower()
                    if table in all_tables and fname not in owners[table]:
                        (cross_write if kind == "write" else cross_read).add(table)
            if cross_write:
                violations.append(f"{fname} writes non-owned tables: {sorted(cross_write)}")
            if cross_read:
                key = (fname, hashlib.sha256(norm_template(template).encode()).hexdigest())
                if key in allow_read:
                    used_read.add(key)
                else:
                    violations.append(f"{fname} unapproved cross-table read on {sorted(cross_read)}: {norm_template(template)[:140]}")
            if DYNAMIC_RE.search(template):
                dkey = (fname, norm_template(template))
                if dkey in allow_dyn:
                    used_dyn.add(dkey)
                else:
                    violations.append(f"{fname} unapproved dynamic table target: {norm_template(template)[:120]}")
    if allow_read - used_read:
        violations.append(f"stale read allowlist entries: {len(allow_read - used_read)}")
    if allow_dyn - used_dyn:
        violations.append(f"stale dynamic allowlist entries: {len(allow_dyn - used_dyn)}")
    return violations


class TestTableOwnership(unittest.TestCase):
    def test_no_cross_module_sql_violations(self):
        files = production_files()
        templates_by_file = {p.name: module_templates(p) for p in files}
        violations = scan_violations(templates_by_file, collect_owners(files),
                                     ALLOWED_CROSS_READ_SHA, ALLOWED_DYNAMIC_TEMPLATES)
        self.assertEqual(violations, [], "\n".join(violations))

    def test_every_table_has_single_owner_and_expected_tables_covered(self):
        owners = collect_owners(production_files())
        self.assertGreaterEqual(len(owners), 50)
        multi = {t: fs for t, fs in owners.items() if len(fs) != 1}
        self.assertEqual(multi, {})
        expected = {"brokerage_accounts", "paper_fills", "paper_strategy_plans", "paper_strategy_order_events",
                    "ledger_audits", "tracking_tasks", "bars", "schema_migrations"}
        self.assertTrue(expected <= set(owners), f"missing expected tables in scan: {expected - set(owners)}")

    def test_guard_logic_and_patterns_self_check(self):
        owners = {"t1": {"owner_a.py"}, "t2": {"owner_b.py"}}
        bad = {"owner_b.py": ["SELECT *\n FROM t1 WHERE id=?", "INSERT OR REPLACE INTO t1 (id) VALUES (?)"]}
        v = scan_violations(bad, owners, set(), set())
        self.assertTrue(any("writes" in x for x in v), v)
        self.assertTrue(any("cross-table read" in x for x in v), v)

        ok_owner = {"owner_a.py": ["SELECT * FROM t1"]}
        self.assertEqual(scan_violations(ok_owner, owners, set(), set()), [])

        joined = ["DELETE FROM __DYN__ WHERE id=?"]
        self.assertTrue(scan_violations({"owner_a.py": joined}, owners, set(), set()))
        self.assertEqual(scan_violations({"owner_a.py": joined}, owners, set(), {("owner_a.py", norm_template(joined[0]))}), [])
        self.assertEqual(norm_template("SELECT  a\n FROM t1"), "select a from t1")

        parsed = ast.parse('f"DELETE FROM {tbl} WHERE id=?"')
        joined_templates = ["".join(v.value if isinstance(v, ast.Constant) else "__DYN__" for v in n.values)
                            for n in ast.walk(parsed) if isinstance(n, ast.JoinedStr)]
        self.assertEqual(joined_templates, joined)


if __name__ == "__main__":
    unittest.main()
