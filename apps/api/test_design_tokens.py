"""DESIGN.md ↔ theme.css / main.dart token-mirror drift guard.

DESIGN.md mirrors the live design tokens; AGENTS.md says the code wins and
DESIGN.md gets updated when they disagree. This test parses both sides and
pins the mirror: light colors, dark-mode prose pins, typography steps, the
rounded/spacing scales, the motion prose values, and the Flutter theme pins.

When a value moves in theme.css or main.dart this test fails — update
DESIGN.md in the same change. The mapping tables below are the contract:
DESIGN.md token name → CSS variable. Renames on either side are intentional
and live here, not in prose.
"""

import re
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]

COLOR_MAP = {
    "primary": "--brand-blue",
    "primary-hover": "--accent-hover",
    "on-primary": "--accent-ink",
    "primary-dim": "--accent-dim",
    "brand-ink": "--brand-ink",
    "signal": "--brand-signal",
    "canvas": "--canvas",
    "card": "--card",
    "popover": "--popover",
    "secondary": "--secondary",
    "panel": "--panel",
    "inset": "--inset",
    "hover": "--hover",
    "border": "--border",
    "lighter-border": "--lighter-border",
    "ink": "--ink",
    "muted": "--muted",
    "quiet": "--quiet",
    "up": "--up",
    "up-text": "--up-text",
    "down": "--down",
    "down-text": "--down-text",
    "warning": "--warning",
    "warning-text": "--warning-text",
    "chart-1": "--chart-1",
    "chart-2": "--chart-2",
    "chart-3": "--chart-3",
    "nav-surface": "--nav-surface",
    "nav-selected": "--nav-selected",
    "nav-ink": "--nav-ink",
    "chrome": "--chrome",
    "chrome-line": "--chrome-line",
    "scrim": "--scrim",
    "track": "--track",
}

TYPO_MAP = {
    "label-micro": {
        "fontSize": "--text-micro",
        "fontWeight": "--weight-medium",
        "lineHeight": "--leading-micro",
        "letterSpacing": "--tracking-eyebrow",
    },
    "body": {"fontSize": "--text-body", "lineHeight": "--leading-body"},
    "body-strong": {
        "fontSize": "--text-body-strong",
        "fontWeight": "--weight-semibold",
        "lineHeight": "--leading-body",
    },
    "heading-sm": {
        "fontSize": "--text-heading-sm",
        "fontWeight": "--weight-semibold",
        "lineHeight": "--leading-heading-sm",
        "letterSpacing": "--tracking-subhead",
    },
    "heading": {
        "fontSize": "--text-heading",
        "fontWeight": "--weight-semibold",
        "lineHeight": "--leading-heading",
        "letterSpacing": "--tracking-heading",
    },
    # 24px lands in the 20–27px tracking band (--tracking-title), not the
    # display-xl band; the step value is the 24px rung of the scale.
    "display": {
        "fontSize": "--text-display",
        "fontWeight": "--weight-bold",
        "lineHeight": "--leading-display",
        "letterSpacing": "--tracking-title",
    },
}

ROUNDED_MAP = {
    "pill": "--pill-radius",
    "control": "--control-radius",
    "card": "--card-radius",
    "sheet": "--sheet-radius",
}
# rounded.full (9999px) has no theme variable — state dots use 50%; the spec
# scale names the convention, so it is the one documented unmapped level.

SPACING_MAP = {f"space-{i}": f"--space-{i}" for i in range(1, 13)}

DARK_PROSE_MAP = {
    "canvas": "--canvas",
    "panel": "--panel",
    "ink": "--ink",
    "accent": "--accent",
    "accent-ink": "--accent-ink",
    "accent-text": "--accent-text",
    "up": "--up",
    "green": "--green",
    "scrim": "--scrim",
}


def _design():
    text = (ROOT / "DESIGN.md").read_text(encoding="utf-8")
    assert text.startswith("---\n"), "DESIGN.md must open with a --- frontmatter fence"
    end = text.index("\n---\n", 3)
    fm = yaml.safe_load(text[4 : end + 1])
    return fm, text[end + 5 :]


def _block_from(text, i):
    """Brace-match the block starting at/after text index i; return (body, end)."""
    j = text.index("{", i)
    depth = 0
    for k in range(j, len(text)):
        if text[k] == "{":
            depth += 1
        elif text[k] == "}":
            depth -= 1
            if depth == 0:
                return text[j + 1 : k], k
    raise AssertionError("unbalanced CSS block")


def _resolve_vars(table):
    """Expand var(--name) aliases inside a scope so mirrors compare literal values."""
    def resolve(value, depth=0):
        m = re.fullmatch(r"var\((--[\w-]+)\)", str(value).strip())
        if m and depth < 10 and m.group(1) in table:
            return resolve(table[m.group(1)], depth + 1)
        return value

    return {key: resolve(val) for key, val in table.items()}


def _theme_vars():
    """Merge light :root blocks and dark blocks (data-theme='dark' or dark media query) in theme.css."""
    text = (ROOT / "apps/web/src/theme.css").read_text(encoding="utf-8")
    var_re = re.compile(r"(--[\w-]+):\s*([^;{}]+);")
    dark_spans = []
    dark = {}
    for m in re.finditer(r"@media \(prefers-color-scheme: dark\)", text):
        body, end = _block_from(text, m.start())
        dark_spans.append((m.start(), end))
        for vm in var_re.finditer(body):
            dark[vm.group(1)] = vm.group(2).strip()
    for m in re.finditer(r":root\[data-theme=['\"]dark['\"]\]", text):
        body, end = _block_from(text, m.end())
        dark_spans.append((m.start(), end))
        for vm in var_re.finditer(body):
            dark[vm.group(1)] = vm.group(2).strip()
    light = {}
    for rm in re.finditer(r":root\s*\{", text):
        if any(start <= rm.start() < end for start, end in dark_spans):
            continue
        body, _ = _block_from(text, rm.start())
        for vm in var_re.finditer(body):
            light[vm.group(1)] = vm.group(2).strip()
    return _resolve_vars(light), _resolve_vars(dark)


def _norm_color(value):
    v = re.sub(r"\s+", "", str(value).strip().lower())
    m = re.fullmatch(r"#([0-9a-f])([0-9a-f])([0-9a-f])", v)
    if m:
        v = "#" + "".join(c * 2 for c in m.groups())
    return v


def _secs(value):
    v = str(value).strip().lower()
    if v.endswith("ms"):
        return float(v[:-2]) / 1000.0
    if v.endswith("s"):
        return float(v[:-1])
    return float(v)


def _em(value):
    v = str(value).strip().lower().replace("+", "")
    return float(v[:-2] if v.endswith("em") else v)


def _num(value):
    return float(str(value).strip())


def _dart_color(hex8):
    return "#" + hex8[-6:]


class ColorMirrorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.fm, _ = _design()
        cls.light, _ = _theme_vars()

    def test_mapping_covers_every_design_color(self):
        self.assertEqual(set(self.fm["colors"]), set(COLOR_MAP))

    def test_light_colors_match_theme_root(self):
        missing = [v for v in COLOR_MAP.values() if v not in self.light]
        self.assertEqual(missing, [], "theme.css variables missing from the light scope")
        for token, var in COLOR_MAP.items():
            self.assertEqual(
                _norm_color(self.fm["colors"][token]),
                _norm_color(self.light[var]),
                f"colors.{token} drifted from {var}",
            )


DARK_PROSE_PATTERNS = {
    "canvas": r"canvas/background\s+(#[0-9a-f]{6})",
    "panel": r"card/popover/panel\s+(#[0-9a-f]{6})",
    "ink": r"foreground/ink\s+(#[0-9a-f]{6})",
    "accent": r"primary/accent\s+(#[0-9a-f]{6})",
    "accent-ink": r"accent-ink\s+(#[0-9a-f]{6})",
    "accent-text": r"accent-text\s+(#[0-9a-f]{6})",
    "up": r"up\s+(#[0-9a-f]{6})",
    "green": r"down\s+(#[0-9a-f]{6})",
    "scrim": r"scrim\s+(rgba\([^)]*\))",
}


class DarkProseTests(unittest.TestCase):
    def test_dark_prose_pairs_match_dark_blocks(self):
        _, body = _design()
        _, dark = _theme_vars()
        m = re.search(r"- \*\*深色 Dark[^\n]*", body)
        self.assertIsNotNone(m, "dark-mode prose bullet missing")
        line = m.group(0).replace("`", "")
        pairs = [(name, re.search(pat, line)) for name, pat in DARK_PROSE_PATTERNS.items()]
        self.assertEqual(set(DARK_PROSE_MAP), set(DARK_PROSE_PATTERNS), "dark prose map keys changed")
        for name, match in pairs:
            self.assertIsNotNone(match, f"dark prose {name} pin missing")
            self.assertEqual(
                _norm_color(match.group(1)),
                _norm_color(dark[DARK_PROSE_MAP[name]]),
                f"dark prose {name} drifted from {DARK_PROSE_MAP[name]}",
            )


class TypographyTests(unittest.TestCase):
    def setUp(self):
        self.fm, _ = _design()
        self.light, _ = _theme_vars()

    def test_map_covers_every_step(self):
        self.assertEqual(set(self.fm["typography"]), set(TYPO_MAP))

    def test_steps_match_theme(self):
        for step, fields in TYPO_MAP.items():
            spec = self.fm["typography"][step]
            for field, var in fields.items():
                got, want = spec[field], self.light[var]
                if field == "letterSpacing":
                    self.assertEqual(_em(got), _em(want), f"typography.{step}.{field} drifted from {var}")
                elif field in ("fontWeight", "lineHeight"):
                    self.assertEqual(_num(got), _num(want), f"typography.{step}.{field} drifted from {var}")
                else:
                    self.assertEqual(
                        str(got).strip().lower(),
                        str(want).strip().lower(),
                        f"typography.{step}.{field} drifted from {var}",
                    )

    def test_body_weight_is_the_css_default(self):
        # theme.css has no --weight-regular: body text runs the 400 default.
        self.assertEqual(_num(self.fm["typography"]["body"]["fontWeight"]), 400)


class ScaleTests(unittest.TestCase):
    def test_rounded_and_spacing_match_theme(self):
        fm, _ = _design()
        light, _ = _theme_vars()
        self.assertEqual(set(fm["rounded"]) - set(ROUNDED_MAP), {"full"})
        for token, var in ROUNDED_MAP.items():
            self.assertEqual(
                str(fm["rounded"][token]).strip().lower(),
                str(light[var]).strip().lower(),
                f"rounded.{token} drifted from {var}",
            )
        self.assertEqual(set(fm["spacing"]), set(SPACING_MAP))
        for token, var in SPACING_MAP.items():
            self.assertEqual(
                str(fm["spacing"][token]).strip().lower(),
                str(light[var]).strip().lower(),
                f"spacing.{token} drifted from {var}",
            )


class MotionProseTests(unittest.TestCase):
    def test_motion_prose_matches_theme_durations_and_curves(self):
        _, body = _design()
        light, _ = _theme_vars()
        m = re.search(
            r"(\d+)ms 控件微反馈、(\d+)ms 面板与状态、(\d+)ms 弹出与 spring 入场、(\d+)ms 状态点呼吸",
            body,
        )
        self.assertIsNotNone(m, "motion duration prose changed shape")
        for got, var in zip(m.groups(), ("--dur-micro", "--dur-panel", "--dur-enter", "--dur-pulse")):
            self.assertEqual(_secs(got + "ms"), _secs(light[var]), f"{var} drifted from the motion prose")
        curves = re.findall(r"`(cubic-bezier\([^)]*\))`", body)
        self.assertGreaterEqual(len(curves), 2, "motion curves missing from prose")
        for curve, var in zip(curves[:2], ("--ease", "--spring")):
            self.assertEqual(
                re.sub(r"\s+", "", curve),
                re.sub(r"\s+", "", light[var]),
                f"{var} drifted from the motion prose",
            )


class FlutterPinTests(unittest.TestCase):
    def test_flutter_theme_pins_match_main_dart(self):
        fm, body = _design()
        dart = (ROOT / "apps/flutter/lib/main.dart").read_text(encoding="utf-8")
        seed = re.search(r"seedColor: const Color\(0x([0-9a-f]{8})\)", dart)
        primary = re.search(
            r"primary: dark \? const Color\(0x([0-9a-f]{8})\) : const Color\(0x([0-9a-f]{8})\)", dart
        )
        container = re.search(
            r"primaryContainer: dark \? const Color\(0x([0-9a-f]{8})\) : const Color\(0x([0-9a-f]{8})\)",
            dart,
        )
        surface = re.search(
            r"surface: dark \? const Color\(0x([0-9a-f]{8})\) : const Color\(0x([0-9a-f]{8})\)", dart
        )
        navy = re.search(r"_brandNavy = Color\(0x([0-9a-f]{8})\)", dart)
        radius = re.search(r"BorderRadius\.circular\((\d+)\)", dart)
        for m in (seed, primary, container, surface, navy, radius):
            self.assertIsNotNone(m, "main.dart theme pin changed shape")
        prose_seed = re.search(r"seedColor `?(#[0-9a-f]{6})`?", body)
        prose_primary = re.search(r"primary 浅色 `?(#[0-9a-f]{6})`? / 深色 `?(#[0-9a-f]{6})`?", body)
        prose_container = re.search(r"primaryContainer `?(#[0-9a-f]{6})`? / `?(#[0-9a-f]{6})`?", body)
        prose_surface = re.search(r"surface `?(#[0-9a-f]{3,6})`? / `?(#[0-9a-f]{3,6})`?", body)
        for m in (prose_seed, prose_primary, prose_container, prose_surface):
            self.assertIsNotNone(m, "DESIGN.md Flutter prose pin changed shape")

        self.assertEqual(_norm_color(fm["colors"]["primary"]), _norm_color(prose_seed.group(1)))
        self.assertEqual(_norm_color(fm["colors"]["primary"]), _dart_color(seed.group(1)))
        self.assertEqual(_norm_color(_dart_color(primary.group(2))), _norm_color(prose_primary.group(1)))
        self.assertEqual(_norm_color(_dart_color(primary.group(1))), _norm_color(prose_primary.group(2)))
        self.assertEqual(_norm_color(_dart_color(container.group(2))), _norm_color(prose_container.group(1)))
        self.assertEqual(_norm_color(_dart_color(container.group(1))), _norm_color(prose_container.group(2)))
        self.assertEqual(_norm_color(_dart_color(surface.group(2))), _norm_color(prose_surface.group(1)))
        self.assertEqual(_norm_color(_dart_color(surface.group(1))), _norm_color(prose_surface.group(2)))
        self.assertEqual(_norm_color(fm["colors"]["brand-ink"]), _norm_color(_dart_color(navy.group(1))))
        self.assertEqual(
            int(str(fm["rounded"]["control"]).removesuffix("px")),
            int(radius.group(1)),
            "rounded.control drifted from the Flutter shape radius",
        )


if __name__ == "__main__":
    unittest.main()
