#!/usr/bin/env python3
"""Dependency guard: machine-enforced architecture rules for the FireWatch backend.

Wired into CI (the backend job runs this on every PR and push). Four checks:

  1. acyclicity      — the production import graph has no cycles (self-imports count)
  2. tier-0 purity   — foundation modules import nothing outside tier 0, so every
                       domain module can depend on them without pulling the graph in
  3. docstrings      — every production module starts with a module docstring
  4. test isolation  — production modules never import test modules

Scanning is recursive: every production package under apps/api joins the same
graph as the top-level modules. Top-level nodes keep their file stem; sub-package
modules are named by their dotted path relative to apps/api (pkg.sub.mod). Both
absolute internal imports (import pkg.sub.mod, from pkg.sub import mod) and
package-relative imports (from . import foo, from .mod import x) resolve to the
right internal node; external packages such as fastapi or httpx are ignored.
Tier-0 purity is judged by the root module name (firewatch_*), so a sub-package
module named firewatch_x is held to the same standard as the top-level one.

The vendor/ directory is excluded from every check: vendor/Kronos is a
third-party vendored repository whose code must not be held to FireWatch's
architecture rules. Hidden directories (.*), __pycache__ and .venv are skipped
as non-production.

Tier 0 = firewatch_sources, firewatch_breaker, firewatch_config, firewatch_http, firewatch_retry.
Extend TIER0 only when a new foundation module is deliberately introduced.

Usage: python scripts/dependency_guard.py [api_dir]   (default: <repo>/apps/api)
Exit 0 when clean, 1 with a violation list.
"""

import ast
import sys
from pathlib import Path

TIER0 = {"firewatch_sources", "firewatch_breaker", "firewatch_config", "firewatch_http", "firewatch_retry"}

EXCLUDED_DIRS = {"__pycache__", ".venv", "vendor"}


def _excluded(part):
    return part.startswith("test_") or part.startswith(".") or part in EXCLUDED_DIRS


def production_files(api_dir):
    """Sorted production modules under api_dir, recursively; test_*, hidden dirs, __pycache__, .venv and vendor/ excluded."""
    base = Path(api_dir)
    return sorted(p for p in base.rglob("*.py") if not any(_excluded(part) for part in p.relative_to(base).parts))


def module_name(path, api_dir):
    """Graph node for a file: its stem for top-level modules, dotted package path for sub-packages."""
    parts = list(Path(path).relative_to(Path(api_dir)).parts)
    stem = parts[-1][:-3]
    return stem if len(parts) == 1 else ".".join(parts[:-1] + [stem])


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


def resolve_internal(path, api_dir, nodes):
    """Internal nodes this module imports: absolute internal modules and package-relative imports resolved against this file's location."""
    base = Path(api_dir)
    package = list(Path(path).relative_to(base).parts[:-1])
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    candidates = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            candidates.update(alias.name for alias in node.names)
        elif isinstance(node, ast.ImportFrom):
            if node.level == 0:
                if node.module:
                    candidates.add(node.module)
                    candidates.update(f"{node.module}.{alias.name}" for alias in node.names)
            else:
                anchor = ".".join(package[:len(package) - (node.level - 1)])
                if node.module:
                    candidates.add(f"{anchor}.{node.module}" if anchor else node.module)
                else:
                    candidates.update(f"{anchor}.{alias.name}" if anchor else alias.name for alias in node.names)
    return {name for name in candidates if name in nodes}


def build_graph(api_dir):
    """Node -> internal dependencies, over all production modules; top-level nodes keep their stem, sub-packages use dotted paths."""
    files = production_files(api_dir)
    names = {module_name(f, api_dir) for f in files}
    return {module_name(f, api_dir): resolve_internal(f, api_dir, names) for f in files}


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
            missing.append(module_name(path, api_dir))
    return missing


def test_imports(api_dir):
    """Production modules that import a test_* module."""
    offenders = []
    for path in production_files(api_dir):
        hits = sorted(root for root in import_roots(path) if root.startswith("test_"))
        if hits:
            offenders.append((module_name(path, api_dir), hits))
    return offenders


def check(api_dir):
    """All guard violations in one api directory; empty list means clean."""
    api_dir = Path(api_dir)
    graph = build_graph(api_dir)
    violations = []
    for cycle in find_cycles(graph):
        violations.append("import cycle: " + " -> ".join(cycle))
    for module in sorted(node for node in graph if node.split(".")[0] in TIER0):
        outsiders = sorted(node for node in graph[module] if node.split(".")[0] not in TIER0)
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