# Brokerage ledger and end-of-day audit

The Flutter desk opens the ledger and audit as separate destinations. Both use the signed-in identity and its brokerage accounts. Switching ledger accounts keeps unsaved drafts separate. Signing out clears them. Statement imports never place orders.

## Import and reconciliation

Use `POST /api/ledger/{account}/import` with a JSON object containing a `records` array or UTF-8 `text/csv` with a header. The request limit is 24,000 bytes. Keep prices and cash amounts as decimal strings in JSON. Submit activity in order. The ledger timestamps entries at import, so the monthly and daily comparisons reflect recording time for backfilled statements.

```csv
request_id,kind,currency,amount,symbol,side,price,quantity,order,note
cash-1,deposit,CNY,2000,,,,,,
fill-1,fill,,,sh600000,buy,10.00,100,order-a,"first, partial"
fill-2,fill,,,sh600000,sell,10.00,20,order-b,
```

- Cash kinds include deposit, withdraw, dividend, dividend_tax and interest. Keep each request ID unique within the account. Identical retries count as imported without adding rows. Reused IDs with conflicting details appear in `conflicts`.
- `GET /api/ledger/{account}` returns fills, cash flows, remaining positions, per-currency totals and fee settings. Amounts and cost basis are integer minor units. Missing or stale live quotes leave unrealized P&L unavailable.
- `GET /api/ledger/{account}/merged?currency=CNY` aggregates matching currency rows across the signed-in user's accounts. The path account must also belong to that user.
- `PUT /api/ledger/{account}/fees` accepts `transfer_fee_cents` from 0 to 1,000,000 per CNY fill and optional boolean `cny_buy_schedule`. The latter defaults off. When enabled with zero buy bps, the cumulative CNY buy commission is 500 cents through 1,000,000 cents of principal, then 0.0245% of the entire order rounded half up. Crossing that threshold can credit part of the previous charge. An explicit buy rate takes precedence. Split fills must share an order ID, symbol and side. The order minimum applies once across imports.

## End-of-day checks

Run `POST /api/eod-audit/{account}/audit` with an empty JSON object. Fetch the latest results with `GET /api/eod-audit/{account}/audit/history` (default 30, maximum 100). History persists in the tracking database per account.

The audit checks the local warehouse first and falls back to daily market providers. Only completed, unadjusted bars matching the expected session qualify. The stock return uses remaining basis. ETF drawdown uses the highest high across 20 bars. Missing marks suppress allocation and concentration checks for the affected currency. Insufficient high history suppresses the drawdown check. Nonpositive equity and missing inputs are reported explicitly.

Allocation uses marked holdings and net cash per currency. Monthly turnover uses buys divided by opening cash plus deposits in that currency, with a Shanghai calendar-month boundary. No positive denominator means the ratio is unavailable. The plan comparison uses the account's saved strategy orders for the execution day and excludes cancelled orders.

## Verification

The example above, under zero commission and transfer settings, leaves 80 shares with 80,000 cents of basis and 119,990 cents of cash. Repeat the import to verify idempotence. Change a price under an existing request ID to exercise conflict handling.

Run the API and Flutter regression suites from their respective directories.

```sh
python -m unittest test_firewatch_ledger test_firewatch_eod_audit
flutter test --no-pub test/ledger_test.dart test/ledger_workspace_test.dart test/eod_audit_test.dart
```

A loopback smoke test also exercised registration, account selection, saving fees, reimporting a statement, merged totals, audit execution and history readback through the Flutter clients against FastAPI with an in-memory database and a fixed closing bar.
