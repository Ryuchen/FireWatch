# 2. DESIGN.md as the normative design source

Date: 2026-12-07
Status: accepted

## Context

Visual identity (colors, type, spacing, radii, components) was spread across `theme.css`, `DesignTokens.swift`, and prose. Drift happened: a heading's line-height differed between DESIGN.md and the CSS.

## Decision

- `DESIGN.md` (google-labs-code/design.md format) is the normative token source: YAML tokens plus prose explaining intent.
- Token values mirror `apps/macos/FireWatch/DesignTokens.swift`.
- When docs and code disagree, **the code wins** and DESIGN.md gets updated.

## Consequences

- Update DESIGN.md and DesignTokens.swift together when token values change.
