#!/usr/bin/env python3
"""Lint the web workbench CSS for selectors nothing references at runtime.

Extracts classes, ids, @keyframes names, custom properties and attribute
selectors from apps/web/src/*.css and checks each against the runtime
corpus (apps/web/index.html + apps/web/src/*.js). Usage tiers:

  dead        0 boundary hits in the runtime corpus and no dynamic-usage
              signal — the selector matches nothing ever rendered
  dynamic     0 boundary hits but a construction signal exists (template
              literal prefix, string concat, camelCase identifier, or
              dataset access) — informational, likely alive
  test_only   only test files reference it — dead at runtime, informational
  alive       boundary hit in the runtime corpus

Exit code: 1 when any `dead` token is found, 0 otherwise. Warnings never
fail the build. Refines two audit false-positive families (2026-12-07):
hex-color-looking ids (#ffbf5d) and attribute selectors whose runtime
usage goes through element.dataset.<camelCase>.

Run from the repo root:  python3 scripts/css_usage_lint.py
"""

import re
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "apps" / "web"
CSS_FILES = sorted((ROOT / "src").glob("*.css"))
HTML = (ROOT / "index.html").read_text(encoding="utf-8")
JS = "\n".join(p.read_text(encoding="utf-8") for p in sorted((ROOT / "src").glob("*.js")))
RUNTIME = HTML + "\n" + JS
TESTS = "\n".join(
    p.read_text(encoding="utf-8") for p in sorted((ROOT / "test").glob("*.js"))
)

CLASS_RE = re.compile(r"\.([a-zA-Z_][\w-]*)")
ID_RE = re.compile(r"#([a-zA-Z_][\w-]*)")
HEXISH = re.compile(r"^[0-9a-fA-F]{3,8}$")
KF_RE = re.compile(r"@keyframes\s+([\w-]+)")
CP_DEF_RE = re.compile(r"(--[\w-]+)\s*:")
ATTR_RE = re.compile(r"\[([a-zA-Z][\w-]*)(?:[~^$*]?=)")


def boundary(token):
    return re.compile(r"(?<![\w-])" + re.escape(token) + r"(?![\w-])")


def bcount(token, text):
    return len(boundary(token).findall(text))


def camel(name):
    parts = name.split("-")
    return parts[0] + "".join(p.capitalize() for p in parts[1:])


def strip_noise(text):
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"url\([^)]*\)", "url()", text)


# ---- definitions -----------------------------------------------------------
defs = defaultdict(lambda: defaultdict(list))  # kind -> token -> [(file, line)]
for f in CSS_FILES:
    text = strip_noise(f.read_text(encoding="utf-8"))
    for i, line in enumerate(text.splitlines(), 1):
        for m in CLASS_RE.finditer(line):
            defs["class"][m.group(1)].append((f.name, i))
        for m in ID_RE.finditer(line):
            tok = m.group(1)
            if not HEXISH.match(tok):  # #ffbf5d is a color, not an id
                defs["id"][tok].append((f.name, i))
        for m in KF_RE.finditer(line):
            defs["keyframes"][m.group(1)].append((f.name, i))
        for m in CP_DEF_RE.finditer(line):
            defs["customprop"][m.group(1)].append((f.name, i))
        for m in ATTR_RE.finditer(line):
            defs["attr"][m.group(1)].append((f.name, i))

CSS_ALL = "\n".join(strip_noise(f.read_text(encoding="utf-8")) for f in CSS_FILES)


def attr_usage(token):
    """Attribute selectors are often applied via dataset/setAttribute, not literals.
    dataset.<prop> is the token minus its "data-" prefix, camelCased (data-kind → dataset.kind)."""
    n = bcount(token, RUNTIME)
    if n:
        return n
    name = token[len("data-"):] if token.startswith("data-") else token
    ds = len(re.findall(r"dataset\." + re.escape(camel(name)), JS))
    ds += len(re.findall(r"dataset\[[\"']" + re.escape(token) + r"[\"']\]", JS))
    ds += len(re.findall(r"[\"']" + re.escape(token) + r"[\"']", RUNTIME))
    ds += len(re.findall(re.escape(token) + r"\s*=", HTML))
    ds += len(re.findall(r"\[" + re.escape(token) + r"\]", JS))
    return ds


def keyframes_usage(token):
    without_def = re.sub(r"@keyframes\s+[\w-]+", "@keyframes", CSS_ALL)
    return bcount(token, without_def) + bcount(token, RUNTIME)


def customprop_usage(token):
    n = len(re.findall(re.escape("var(") + r"\s*" + re.escape(token), CSS_ALL))
    return n + bcount(token, RUNTIME)


def dynamic_signals(token):
    """True when JS/HTML could still produce this class at runtime."""
    prefix = token.rsplit("-", 1)[0] + "-" if "-" in token else ""
    if prefix:
        tmpl = re.findall(r"[" + "'`]" + re.escape(prefix) + r"\$\{", JS)
        concat = re.findall(r"[" + "'`]" + re.escape(prefix) + r"[" + "'`]" + r"\s*\+", JS)
        if tmpl or concat:
            return True
    camelv = camel(token)
    if camelv != token and re.search(r"\b" + re.escape(camelv) + r"\b", JS):
        return True
    return False


def tier_of(kind, token):
    if kind == "keyframes":
        n = keyframes_usage(token)
    elif kind == "customprop":
        n = customprop_usage(token)
    elif kind == "attr":
        n = attr_usage(token)
    else:
        n = bcount(token, RUNTIME)
    if n:
        return "alive"
    if dynamic_signals(token):
        return "dynamic"
    if bcount(token, TESTS):
        return "test_only"
    return "dead"


# ---- verdicts --------------------------------------------------------------
buckets = defaultdict(list)
for kind in ("class", "id", "keyframes", "customprop", "attr"):
    for token, where in sorted(defs[kind].items()):
        verdict = tier_of(kind, token)
        if verdict != "alive":
            loc = ", ".join(f"{f}:{ln}" for f, ln in where[:3])
            buckets[verdict].append((kind, token, loc))

dead = buckets["dead"]
print(f"css usage lint — {len(CSS_FILES)} files, {sum(len(v) for v in defs.values())} selectors")
for verdict in ("dead", "dynamic", "test_only"):
    items = buckets[verdict]
    if not items:
        continue
    print(f"\n--- {verdict} ({len(items)}) ---")
    for kind, token, loc in items:
        print(f"  [{kind}] {token}  @ {loc}")

if dead:
    print(f"\nFAIL: {len(dead)} selector(s) match nothing at runtime")
    sys.exit(1)
print("\nOK: every CSS selector has a runtime usage signal")