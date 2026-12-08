// Canonical numeric-display helpers shared across the workbench (governance D-format).
//
// `money` is the single CNY currency formatter and `clamp` the single numeric
// clamp; both were previously re-defined verbatim per module (money ×3 across
// the trading modules, clamp ×2 across the chart modules). Import them here
// instead of re-declaring.
//
// Semantically-distinct per-module variants are intentionally NOT merged
// (see MAPS D-format): paper.js `money` (plain decimal, no currency symbol),
// station-brief.js `money` (cents→string via `number()`), mind-camera.js
// `clamp` (single-arg against module scale constants), and the `percent` /
// `signedMoney` / `yuan` / `number` variants differ in guards, sign handling,
// or units. `format-boundary.test.js` pins this rule.
//
// Leaf module: imports nothing from src/ and evaluates without a DOM.
export const money = new Intl.NumberFormat('zh-CN', {style: 'currency', currency: 'CNY'});
export const clamp = (value, min, max) => Math.min(max, Math.max(min, value));