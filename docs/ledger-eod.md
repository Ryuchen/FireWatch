# Brokerage ledger and end-of-day audit

Ledger and audit endpoints use the signed-in identity and its brokerage accounts. Statement imports never place orders.

## Import and reconciliation

The paths below identify in-process Swift operations in `APIClient`. Use the native statement importer for files.

Use `POST /api/ledger/{account}/import` with a JSON object containing a `records` array or UTF-8 `text/csv` with a header. The request limit is 24,000 bytes. Keep prices and cash amounts as decimal strings in JSON. Submit activity in order. The ledger timestamps entries at import, so the monthly and daily comparisons reflect recording time for backfilled statements.

```csv
request_id,kind,currency,amount,symbol,side,price,quantity,order,note,occurred_at
cash-1,deposit,CNY,2000,,,,,,,2026-06-09T09:00:00+08:00
fill-1,fill,,,sh600000,buy,10.00,100,order-a,"first, partial",2026-06-09T10:00:00+08:00
fill-2,fill,,,sh600000,sell,10.00,20,order-b,,2026-06-10T02:00:00Z
```

- Cash kinds include deposit, withdraw, dividend, dividend_tax and interest. Keep each request ID unique within the account. Identical retries count as imported without adding rows. Reused IDs with conflicting details appear in `conflicts`.
- `GET /api/ledger/{account}` returns fills, cash flows, remaining positions, per-currency totals and fee settings. Amounts and cost basis are integer minor units. Missing or stale live quotes leave unrealized P&L unavailable.
- `GET /api/ledger/{account}/merged?currency=CNY` aggregates matching currency rows across the signed-in user's accounts. The path account must also belong to that user.
- `PUT /api/ledger/{account}/fees` accepts `transfer_fee_cents` from 0 to 1,000,000 per CNY fill and optional boolean `cny_buy_schedule`. The latter defaults off. When enabled with zero buy bps, the cumulative CNY buy commission is 500 cents through 1,000,000 cents of principal, then 0.0245% of the entire order rounded half up. Crossing that threshold can credit part of the previous charge. An explicit buy rate takes precedence. Split fills must share an order ID, symbol and side. The order minimum applies once across imports.

## Transaction times and decision matching

Both CSV and JSON accept an optional `occurred_at` on cash flows and fills. Use an ISO 8601 timestamp with seconds and either `Z` or an explicit offset. Up to six fractional digits are allowed. A future timestamp, a date without a time, a missing offset or `-00:00` produces a row conflict. Omitting the field keeps the original import behavior. The ledger retains `filled_at` for fills and `created_at` for cash flows as recording times.

Use the selected row in **组合 → 券商台账** to add or correct the occurrence time. The local operation `PUT /api/ledger/{account}/occurrence` accepts `request_id`, `occurred_at`, a nonempty `source` of up to 160 characters, and `expected` set to the last `recorded_at` or JSON null for the first correction. Refresh after a conflict. Earlier times and sources remain in `time_history`. Reimport checks the original supplied occurrence time and preserves later corrections.

Select an unmatched fill and confirm its decision version. The candidate list checks the account, symbol, currency and direction. A known occurrence time narrows the list to versions active at that instant unless the user includes exceptions. Each fill can belong to one active decision version. Multiple partial fills can belong to that version. Missing times exclude timing comparisons. Removing a match preserves the original fill, previous reviews and the paper balance.

## End-of-day checks

Run `POST /api/eod-audit/{account}/audit` with an empty JSON object. Fetch the latest results with `GET /api/eod-audit/{account}/audit/history` (default 30, maximum 100). History persists in the tracking database per account.

The audit checks the local warehouse first and falls back to daily market providers. Only completed, unadjusted bars matching the expected session qualify. The stock return uses remaining basis. ETF drawdown uses the highest high across 20 bars. Missing marks suppress allocation and concentration checks for the affected currency. Insufficient high history suppresses the drawdown check. Nonpositive equity and missing inputs are reported explicitly.

Allocation uses marked holdings and net cash per currency. Monthly turnover uses buys divided by opening cash plus deposits in that currency, with a Shanghai calendar-month boundary. No positive denominator means the ratio is unavailable. The plan comparison uses the account's saved strategy orders for the execution day and excludes cancelled orders.

## Verification

The example above, under zero commission and transfer settings, leaves 80 shares with 80,000 cents of basis and 119,990 cents of cash. Repeat the import to verify idempotence. Change a price under an existing request ID to exercise conflict handling.

Run `./dev.sh test --filter "NativeLedgerTests|NativeServicesTests.testStatement|DecisionReviewTests"` from the repository root.
