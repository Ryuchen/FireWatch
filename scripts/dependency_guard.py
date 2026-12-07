#!/usr/bin/env python3
"""Dependency guard: machine-enforced architecture rules for the FireWatch backend.

Wired into CI (the backend job runs this on every PR and push). Four checks:

  1. acyclicity      — the production import graph has no cycles (self-imports count)
  2. tier-0 purity   — foundation modules import nothing outside tier 0, so every
                       domain module can depend on them without pulling the graph in
  3. docstrings      — every production module starts with a module docstring
  4. test isolation  — production modules never import test modules

Tier 0 = firewatch_sources, firewatch_breaker, firewatch_config, firewatch_http.
Extend TIER0 only when a new foundation module is deliberately introduced.

Usage: python scripts/dependency_guard.py [api_dir]   (default: <repo>/apps/api)
Exit 0 when clean, 1 with a violation list.
"""

import ast
import sys
from pathlib import Path

TIER0 = {"firewatch_sources", "firewatch_breaker", "firewatch_config", "firewatch_http", "firewatch_retry"}


def production_files(api_dir):
    """Sorted production modules of apps/api (test_* files excluded)."""
    return sorted(p for p in Path(api_dir).glob("*.py") if not p.name.startswith("test_"))


def import_roots(path):
    """Every first segment imported by one module: plain imports and level-0 from-imports."""
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    roots = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            roots.update(alias.name.split(".")[0] for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
            roots.add(node.module.split(".")[0])
    return roots


def build_graph(api_dir):
    """stem -> internal dependency stems, over all production modules."""
    files = production_files(api_dir)
    names = {f.stem for f in files}
    return {f.stem: {root for root in import_roots(f) if root in names} for f in files}


def find_cycles(graph):
    """Import cycles as node paths, via DFS with a gray stack. Self-imports are cycles."""
    cycles = []
    color = {node: 0 for node in graph}  # 0 white, 1 gray, 2 black
    stack = []

    def dfs(node):
        color[node] = 1
        stack.append(node)
        for dep in sorted(graph.get(node, ())):
            if dep == node:
                cycles.append([node, node])
            elif color.get(dep, 0) == 1:
                cycles.append(stack[stack.index(dep):] + [dep])
            elif color.get(dep, 0) == 0:
                dfs(dep)
        stack.pop()
        color[node] = 2

    for node in sorted(graph):
        if color[node] == 0:
            dfs(node)
    return cycles


def missing_docstrings(api_dir):
    """Production modules whose file does not start with a module docstring."""
    missing = []
    for path in production_files(api_dir):
        tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
        if ast.get_docstring(tree) is None:
            missing.append(path.name)
    return missing


def test_imports(api_dir):
    """Production modules that import a test_* module."""
    offenders = []
    for path in production_files(api_dir):
        hits = sorted(root for root in import_roots(path) if root.startswith("test_"))
        if hits:
            offenders.append((path.name, hits))
    return offenders


def check(api_dir):
    """All guard violations in one api directory; empty list means clean."""
    api_dir = Path(api_dir)
    graph = build_graph(api_dir)
    violations = []
    for cycle in find_cycles(graph):
        violations.append("import cycle: " + " -> ".join(cycle))
    for module in sorted(TIER0 & set(graph)):
        outsiders = sorted(graph[module] - TIER0)
        if outsiders:
            violations.append(f"tier-0 module {module} imports outside tier 0: {', '.join(outsiders)}")
    for name in missing_docstrings(api_dir):
        violations.append(f"{name}: missing module docstring")
    for name, hits in test_imports(api_dir):
        violations.append(f"{name}: production module imports test module(s): {', '.join(hits)}")
    return violations


def main(argv):
    api_dir = Path(argv[1]) if len(argv) > 1 else Path(__file__).resolve().parents[1] / "apps" / "api"
    violations = check(api_dir)
    if violations:
        print(f"dependency guard: {len(violations)} violation(s)")
        for violation in violations:
            print(f"  - {violation}")
        return 1
    count = len(production_files(api_dir))
    print(f"dependency guard: clean ({count} production modules, tier 0 = {', '.join(sorted(TIER0))})")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
