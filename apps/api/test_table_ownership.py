"""AST guard: every SQLite table must be touched by SQL only in its owning module."""

import ast
import re
import unittest
from pathlib import Path

API_DIR = Path(__file__).parent

CREATE_RE = re.compile(r"\bCREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?[\"'`\[]?(\w+)", re.I)
INSERT_RE = re.compile(r"INSERT\s+(?:OR\s+\w+\s+)?INTO\s+[\"'`\[]?(\w+)", re.I)
REPLACE_RE = re.compile(r"REPLACE\s+INTO\s+[\"'`\[]?(\w+)", re.I)
UPDATE_RE = re.compile(r"UPDATE\s+[\"'`\[]?(\w+)\s+SET\b", re.I)
DELETE_RE = re.compile(r"DELETE\s+FROM\s+[\"'`\[]?(\w+)", re.I)
FROM_RE = re.compile(r"FROM\s+[\"'`\[]?(\w+)", re.I)
JOIN_RE = re.compile(r"JOIN\s+[\"'`\[]?(\w+)", re.I)
ALTER_RE = re.compile(r"ALTER\s+TABLE\s+[\"'`\[]?(\w+)", re.I)
DYNAMIC_RE = re.compile(r"(?:FROM|INTO|UPDATE)\s+__DYN__", re.I)


def _sql_templates(node):
    """Collect SQL string templates from a node, excluding docstrings."""
    templates = []
    for child in ast.walk(node):
        if isinstance(child, ast.Constant) and isinstance(child.value, str):
            templates.append(child.value)
        elif isinstance(child, ast.JoinedStr):
            parts = []
            for value in child.values:
                if isinstance(value, ast.Constant):
                    parts.append(value.value)
                else:
                    parts.append("__DYN__")
            templates.append("".join(parts))
    return templates


def _strip_docstrings(tree):
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            body = node.body
            if body and isinstance(body[0], ast.Constant) and isinstance(body[0].value, str):
                body[0] = ast.Constant(value="")
    return tree


def scan_module(path):
    tree = _strip_docstrings(ast.parse(path.read_text(encoding="utf-8")))
    return _sql_templates(tree)


def collect_owners():
    owners = {}
    for path in sorted(API_DIR.glob("firewatch_*.py")):
        for template in scan_module(path):
            for match in CREATE_RE.finditer(template):
                owners.setdefault(match.group(1).lower(), set()).add(path.name)
    return owners


def find_violations():
    owners = collect_owners()
    all_tables = set(owners)
    violations = []
    for path in sorted(API_DIR.glob("firewatch_*.py")):
        for template in scan_module(path):
            for regex in (INSERT_RE, REPLACE_RE, UPDATE_RE, DELETE_RE, FROM_RE, JOIN_RE, ALTER_RE):
                for match in regex.finditer(template):
                    table = match.group(1).lower()
                    if table in all_tables and path.name not in owners[table]:
                        violations.append((path.name, table, match.group(0).strip()))
            static_tables = {m.group(1).lower() for regex in (INSERT_RE, REPLACE_RE, UPDATE_RE, DELETE_RE, FROM_RE, JOIN_RE, ALTER_RE)
                             for m in regex.finditer(template) if m.group(1).lower() != "__dyn__"}
            dynamic_contexts = [m.group(0) for m in DYNAMIC_RE.finditer(template)]
            cross_static = static_tables - {table for table, files in owners.items() if path.name in files}
            if dynamic_contexts and cross_static:
                violations.append((path.name, "__DYN__",
                                   f"dynamic table name in SQL template alongside cross-module static tables: {dynamic_contexts}"))
    return violations


class TestTableOwnership(unittest.TestCase):
    def test_no_cross_module_sql(self):
        violations = find_violations()
        self.assertFalse(violations, f"cross-module SQL violations: {violations}")

    def test_owner_single_file(self):
        owners = collect_owners()
        for table, files in owners.items():
            self.assertEqual(len(files), 1, f"table {table} has multiple owners: {files}")

    def test_scanner_self_check(self):
        samples = [
            "SELECT *\n FROM other_table WHERE x=1",
            "INSERT OR REPLACE INTO other_table VALUES(?,?)",
            "UPDATE other_table SET x=? WHERE id=?",
            "SELECT a FROM t1 JOIN t2 ON t1.id=t2.id",
        ]
        all_tables = {"other_table", "t1", "t2"}
        for sample in samples:
            found = set()
            for regex in (INSERT_RE, REPLACE_RE, UPDATE_RE, DELETE_RE, FROM_RE, JOIN_RE):
                found.update(m.group(1).lower() for m in regex.finditer(sample))
            self.assertTrue(found & all_tables, f"scanner missed tables in {sample!r}")
        plain = "This is ordinary English text about nothing."
        for regex in (INSERT_RE, REPLACE_RE, UPDATE_RE, DELETE_RE, FROM_RE, JOIN_RE):
            self.assertIsNone(regex.search(plain), f"false positive on plain text: {plain!r}")


if __name__ == "__main__":
    unittest.main()