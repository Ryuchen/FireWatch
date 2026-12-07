#!/usr/bin/env python3
"""Scan apps/flutter/lib for public top-level declarations nothing references.

Counts boundary references of every top-level class/mixin/enum/typedef/
extension/function across apps/flutter/lib + apps/flutter/test (generated
l10n excluded). Two Dart semantics the naive name count gets wrong:

  * extensions apply implicitly — the extension name never appears at a
    call site, so an extension is judged by its member names instead;
  * part-file declarations belong to their library, so references are
    counted across every file of the library (the whole lib/ tree).

Private members (_name) are library-internal and skipped. Class members
are out of scope: build()/lifecycle methods are framework overrides and
public methods may be reached through the widget tree or tests.

Exit code: 1 when a dead candidate is found, 0 otherwise. Candidates are
heuristic — review by hand before deleting.

Run from the repo root:  python3 scripts/dart_usage_scan.py
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "apps" / "flutter"
LIB = ROOT / "lib"
HANDWRITTEN = sorted(p for p in LIB.rglob("*.dart") if "l10n" not in p.parts)
ALL_DART = sorted(list(LIB.rglob("*.dart")) + list((ROOT / "test").rglob("*.dart")))

CLASS_DECL = re.compile(
    r"^(?:abstract\s+|final\s+|base\s+|interface\s+|sealed\s+)*class\s+(\w+)")
MIXIN_DECL = re.compile(r"^mixin\s+(\w+)")
ENUM_DECL = re.compile(r"^enum\s+(\w+)")
EXT_DECL = re.compile(r"^extension\s+(?:type\s+)?(\w+)\s+on\b")
TYPEDEF_DECL = re.compile(r"^typedef\s+(\w+)")
FUNC_DECL = re.compile(r"^([A-Za-z_][\w<>?,\s.]*)\s+(\w+)\s*\(")
KEYWORDS = {"if", "for", "while", "switch", "catch", "return", "else", "do", "try",
            "throw", "assert", "new", "const", "final", "var", "await", "yield",
            "sealed", "base", "interface"}
MEMBER_DECL = re.compile(
    r"^\s*(?:static\s+|Widget\s+|Future<[^>]*>\s+|void\s+|bool\s+|int\s+|double\s+|"
    r"String\s+|Color\s+|ColorScheme\s+|List<[^>]*>\s+|Map<[^>]*>\s+)?\w[\w<>?,\s.]*\s+"
    r"(get\s+)?(\w+)\s*(\(|=>|;)")


def strip_comments(lines):
    out = []
    for line in lines:
        out.append(re.sub(r"//.*$", "", line))
    return out


def extension_members(body_lines):
    """Member names declared inside an extension body."""
    names = []
    for line in body_lines:
        m = MEMBER_DECL.match(line)
        if m and m.group(2) and not m.group(2)[0].isupper():
            names.append(m.group(2))
    return names


def brace_span(lines, start):
    """(end_line_index, body_lines) for the block starting at lines[start] '{'."""
    depth = 0
    body = []
    for i in range(start, len(lines)):
        depth += lines[i].count("{") - lines[i].count("}")
        body.append(lines[i])
        if depth == 0 and i > start:
            return i, body
        if depth == 0 and "{" in lines[i] and "}" in lines[i]:
            return i, body
    return len(lines) - 1, body


def main():
    texts = {p: strip_comments(p.read_text(encoding="utf-8").splitlines()) for p in ALL_DART}
    decls = []  # (name, kind, file, line, member_names)
    for f in HANDWRITTEN:
        lines = texts[f]
        for i, line in enumerate(lines):
            if line.startswith((" ", "\t", "part ", "import ", "export ", "@")):
                continue
            kind = None
            for rx, name_kind in ((CLASS_DECL, "class"), (MIXIN_DECL, "mixin"),
                                  (ENUM_DECL, "enum"), (EXT_DECL, "extension"),
                                  (TYPEDEF_DECL, "typedef")):
                m = rx.match(line)
                if m:
                    decls.append((m.group(1), name_kind, f.name, i + 1, []))
                    kind = name_kind
                    break
            if kind:
                continue
            m = FUNC_DECL.match(line)
            if m and m.group(2) not in KEYWORDS:
                decls.append((m.group(2), "func", f.name, i + 1, []))

    def referenced(name, src_file, skip):
        """Boundary references of `name` anywhere, skipping the declaration lines."""
        pat = re.compile(r"\b" + re.escape(name) + r"\b")
        for p, lines in texts.items():
            for j, line in enumerate(lines, 1):
                if p.name == src_file and j in skip:
                    continue
                if pat.search(line):
                    return True
        return False

    MEMBER_DECL_LINE = (
        r"^\s*(?:static\s+)?[\w<>?,\s.\[\]]*\s+" + r"%s" + r"\s*(\(|=>|;|<)")

    dead = []
    for name, kind, fname, line, _ in decls:
        if name == "main" or name.startswith("_"):
            continue  # flutter entry point; private members are library-internal
        src = next(p for p in HANDWRITTEN if p.name == fname)
        lines = texts[src]
        if kind == "extension":
            end, body = brace_span(lines, line - 1)
            members = extension_members(body)
            if not members:
                continue  # nothing parseable — documented imprecision
            # A member's own declaration line must not count as a reference
            # (`Widget workspace() {` contains the word "workspace").
            decl_lines = set()
            for k, bl in enumerate(body, start=line):
                for m in members:
                    if re.match(MEMBER_DECL_LINE % re.escape(m), bl):
                        decl_lines.add(k)
            missing = [m for m in members if not referenced(m, fname, decl_lines)]
            if missing:
                dead.append((name + " (members: " + ", ".join(missing) + ")", kind, fname, line))
            continue
        if kind in ("class", "mixin", "enum"):
            # The whole declaration block is self-reference (constructors,
            # field initialisers, factory names inside the body).
            end, _ = brace_span(lines, line - 1)
            skip = set(range(line, end + 1))
        else:  # func / typedef: signature line only
            skip = {line}
        if not referenced(name, fname, skip):
            dead.append((name, kind, fname, line))

    print(f"dart usage scan — {len(HANDWRITTEN)} lib files, {len(decls)} top-level declarations")
    if dead:
        print(f"\n--- dead candidate ({len(dead)}) ---")
        for name, kind, fname, line in dead:
            print(f"  [{kind}] {name}  @ {fname}:{line}")
        print("\nFAIL: review each candidate by hand (extensions resolve implicitly)")
        sys.exit(1)
    print("\nOK: every public top-level declaration has a reference")


if __name__ == "__main__":
    main()