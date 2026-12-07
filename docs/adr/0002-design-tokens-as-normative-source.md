# 2. DESIGN.md as the normative design source

Date: 2026-12-07
Status: accepted

## Context

Visual identity (colors, type, spacing, radii, components) was spread across `theme.css`, `main.dart`, and prose. Drift happened: a heading's line-height differed between DESIGN.md and the CSS.

## Decision

- `DESIGN.md` (google-labs-code/design.md format) is the normative token source: YAML tokens plus prose explaining intent.
- Token values mirror `apps/web/src/theme.css` and `apps/flutter/lib/main.dart`.
- When docs and code disagree, **the code wins** and DESIGN.md gets updated.
- Three enforcement layers: CI lints DESIGN.md (`npx @google/design.md lint`), `apps/api/test_design_tokens.py` checks the mirrors (31 colors, 6 type styles, rounded, spacing, dark-mode prose, Flutter color pins), and AGENTS.md states the rule.

## Consequences

- A token change is a three-file change (DESIGN.md + theme.css + main.dart) or the drift test fails — that friction is the point.
- The drift test already caught one real divergence (heading-sm lineHeight 1.25 vs 1.35).
