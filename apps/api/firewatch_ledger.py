"""Multi-brokerage ledger: account-scoped historical trades, cash flows, and exact fee breakdown."""

from dataclasses import dataclass
from datetime import datetime, timezone
from decimal import Decimal
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request
from firewatch_accounts import require_user
from firewatch_http import body_for
from firewatch_paper import cents, money, sold_basis
from firewatch_sources import market_currency, normalize

router = APIRouter(prefix="/api/ledger")
STAMP_RATE = Decimal("0.0005")  # Sell-side stamp duty: 0.05% of trade value for stocks; ETFs exempt in secondary market.
ETF_PREFIXES = ("sh51", "sh56", "sh58", "sz15", "sz16")
def is_etf(symbol):
    """True if symbol is an ETF (Shenzhen or Shanghai prefix)."""
    s = symbol.lower()
    return any(s.startswith(prefix) for prefix in ("sh51", "sh56", "sh58", "sz15", "sz16"))


def stamp_exempt(symbol):
    """True if symbol should be exempt from sell-side stamp duty."""
    # Sell stamp duty: 0.05% of trade value for stocks; ETFs exempt in secondary market.
    return not is_etf(symbol)


@dataclass(frozen=True)
class FeeRule:
    buy_bps: Decimal = Decimal(0)
    sell_bps: Decimal = Decimal(0)
    minimum_cents: int = 0
    transfer_fee_cents: int = 0


def _round_cents(value):
    return int(value.to_integral_value(rounding="ROUND_HALF_UP"))


def fee_breakdown(symbol, side, amount_cents, rule, *, min_topup_cents=0):
    """Exact fee breakdown: commission (bps, order-level minimum), sell stamp duty, transfer fee."""
    rate = rule.buy_bps if side == "buy" else rule.sell_bps
    commission = _round_cents(Decimal(amount_cents) * rate / Decimal("10000"))
    stamp = _round_cents(Decimal(amount_cents) * Decimal("0.0005")) if side == "sell" and stamp_exempt(symbol) else 0
    total = commission + stamp + rule.transfer_fee_cents + min_topup_cents
    return {"commission": commission, "stamp": stamp, "transfer": rule.transfer_fee_cents,
            "min_topup": min_topup_cents, "total": total}


def order_fee_breakdown(fills, symbol, rule):
    """Split an order's exact fees across its fills, applying the order-level minimum once."""
    # Sum commissions from all fills; apply shortfall to last fill only.
    commissions = []
    for f in fills:
        rate = rule.buy_bps if f["side"] == "buy" else rule.sell_bps
        commissions.append(_round_cents(Decimal(f["amount"]) * rate / Decimal("10000")))
    shortfall = max(rule.minimum_cents - sum(commissions), 0)
    out = []
    for i, fill in enumerate(fills):
        topup = shortfall if i == len(fills) - 1 else 0
        fee = fee_breakdown(symbol, fill["side"], fill["amount"], rule, min_topup_cents=topup)
        out.append({**fee, "commission": fee["commission"] + topup})
    return out


class LedgerStore:
    def __init__(self, db):
        self.db = db
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS ledger_fills (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                account TEXT NOT NULL REFERENCES brokerage_accounts(id) ON DELETE CASCADE,
                request TEXT NOT NULL, order_id TEXT NOT NULL, source TEXT NOT NULL DEFAULT 'simulated',
                currency TEXT NOT NULL, symbol TEXT NOT NULL, side TEXT NOT NULL,
                quantity INTEGER NOT NULL, price NUMERIC NOT NULL, amount NUMERIC NOT NULL,
                commission NUMERIC NOT NULL DEFAULT 0, stamp NUMERIC NOT NULL DEFAULT 0,
                transfer NUMERIC NOT NULL DEFAULT 0, min_topup NUMERIC NOT NULL DEFAULT 0,
                fee NUMERIC NOT NULL DEFAULT 0, realized NUMERIC NOT NULL DEFAULT 0,
                filled_at TEXT NOT NULL, note TEXT NOT NULL DEFAULT '', UNIQUE(account, request));
            CREATE TABLE IF NOT EXISTS ledger_cash (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                account TEXT NOT NULL REFERENCES brokerage_accounts(id) ON DELETE CASCADE,
                request TEXT NOT NULL, kind TEXT NOT NULL, currency TEXT NOT NULL,
                delta NUMERIC NOT NULL, balance NUMERIC NOT NULL,
                created_at TEXT NOT NULL, source TEXT NOT NULL DEFAULT 'simulated',
                UNIQUE(account, request));
            CREATE TABLE IF NOT EXISTS ledger_positions (
                account TEXT NOT NULL, symbol TEXT NOT NULL, currency TEXT NOT NULL,
                quantity INTEGER NOT NULL, basis NUMERIC NOT NULL, PRIMARY KEY(account, symbol));
            CREATE TABLE IF NOT EXISTS ledger_fee_rules (
                account TEXT PRIMARY KEY REFERENCES brokerage_accounts(id) ON DELETE CASCADE,
                transfer_fee_cents INTEGER NOT NULL DEFAULT 0);
        """)

    def fee_rule(self, account):
        row = self.db.execute("SELECT buy_bps,sell_bps,minimum FROM brokerage_accounts WHERE id=?", (account,)).fetchone()
        if not row:
            raise HTTPException(404, "找不到该证券账户")
        transfer = self.db.execute("SELECT transfer_fee_cents FROM ledger_fee_rules WHERE account=?", (account,)).fetchone()
        return FeeRule(buy_bps=Decimal(str(row["buy_bps"])), sell_bps=Decimal(str(row["sell_bps"])),
                       minimum_cents=row["minimum"], transfer_fee_cents=transfer["transfer_fee_cents"] if transfer else 0)

    def set_transfer_fee(self, account, transfer_fee_cents):
        with self.db:
            self.db.execute("""INSERT INTO ledger_fee_rules(account,transfer_fee_cents) VALUES(?,?)
                               ON CONFLICT(account) DO UPDATE SET transfer_fee_cents=excluded.transfer_fee_cents""",
                            (account, transfer_fee_cents))
        return {"transfer_fee_cents": transfer_fee_cents}

    def record_fill(self, account, body, *, source="simulated"):
        request_id = body.get("request_id")
        if not isinstance(request_id, str) or str(UUID(request_id, version=4)) != request_id:
            raise ValueError("模拟成交请求标识无效")
        symbol = normalize(body.get("symbol"))
        side, qty = body.get("side"), body.get("quantity")
        if side not in ("buy", "sell") or type(qty) is not int or not 1 <= qty <= 10_000_000:
            raise ValueError("请选择买卖方向，数量须为 1 至 1000 万的整数")
        price = money(body.get("price"), 4, "成交单价")
        amount = cents(price * Decimal(qty))
        rule = self.fee_rule(account)
        fee = order_fee_breakdown([{"side": side, "amount": amount}], symbol, rule)[0]
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            prior = self.db.execute("""SELECT id,symbol,side,price,quantity FROM ledger_fills
                WHERE account=? AND request=?""", (account, request_id)).fetchone()
            if prior:
                if tuple(str(prior[i]) for i in range(1, 4)) + (prior[4],) != (symbol, side, str(price), qty):
                    raise ValueError("此流水号已用于其他操作")
                return prior["id"]
            realized = 0
            if side == "sell":
                pos = self.db.execute("""SELECT quantity,basis FROM ledger_positions
                    WHERE account=? AND symbol=?""", (account, symbol)).fetchone()
                if pos is None or pos["quantity"] < qty:
                    raise ValueError("可卖数量不足")
                removed = sold_basis(pos["basis"], qty, pos["quantity"])
                realized = amount - fee["total"] - removed
            self.db.execute("""INSERT INTO ledger_fills(account,request,order_id,source,currency,symbol,side,
                quantity,price,amount,commission,stamp,transfer,min_topup,fee,realized,filled_at,note)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
                            (account, request_id, body.get("order", request_id), source, market_currency(symbol),
                             symbol, side, qty, str(price), amount, fee["commission"], fee["stamp"],
                             fee["transfer"], fee["min_topup"], fee["total"], realized,
                             datetime.now(timezone.utc).isoformat(), body.get("note", "")))
            pos = self.db.execute("""SELECT quantity,basis FROM ledger_positions
                WHERE account=? AND symbol=?""", (account, symbol)).fetchone()
            old_qty = pos["quantity"] if pos else 0
            old_basis = pos["basis"] if pos else 0
            new_qty = (old_qty + qty) if side == "buy" else (old_qty - qty)
            new_basis = (old_basis + amount + fee["total"]) if side == "buy" \
                else max(old_basis - sold_basis(old_basis, qty, old_qty), 0)
            if new_qty:
                self.db.execute("""INSERT INTO ledger_positions(account,symbol,currency,quantity,basis)
                    VALUES(?,?,?,?,?) ON CONFLICT(account,symbol) DO UPDATE SET quantity=excluded.quantity,
                    basis=excluded.basis""", (account, symbol, market_currency(symbol), new_qty, new_basis))
            else:
                self.db.execute("DELETE FROM ledger_positions WHERE account=? AND symbol=?", (account, symbol))
        return self.snapshot(account)

    def record_cash(self, account, body, *, kind="deposit", source="simulated"):
        request_id = body.get("request_id")
        if not isinstance(request_id, str) or str(UUID(request_id, version=4)) != request_id:
            raise ValueError("无效的资金流水标识")
        currency = body.get("currency")
        amount = cents(money(body.get("amount"), 2, "金额"))
        delta = amount if kind in ("deposit", "dividend", "interest") else -amount
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            prior = self.db.execute("""SELECT id,currency,delta FROM ledger_cash
                WHERE account=? AND request=?""", (account, request_id)).fetchone()
            if prior:
                if tuple(str(prior[i]) for i in range(1, 3)) != (currency, str(delta)):
                    raise ValueError("此流水号已用于其他操作")
                return prior["id"]
            balance = self.db.execute("""SELECT coalesce(sum(c.delta),0) +
                coalesce(sum(CASE WHEN f.side='buy' THEN -(f.amount+f.fee) ELSE f.amount-f.fee END),0)
                FROM (SELECT delta FROM ledger_cash WHERE account=? AND currency=?
                      UNION ALL SELECT CASE WHEN f.side='buy' THEN -(f.amount+f.fee) ELSE f.amount-f.fee END
                      FROM ledger_fills f WHERE account=? AND f.currency=?)""",
                             (account, currency, account, currency)).fetchone()[0]
            self.db.execute("""INSERT INTO ledger_cash(account,request,kind,currency,delta,balance,created_at,source)
                VALUES(?,?,?,?,?,?,?,?)""",
                            (account, request_id, kind, currency, delta, balance + delta,
                             datetime.now(timezone.utc).isoformat(), source))
        return self.snapshot(account)

    def import_batch(self, account, records, *, source="statement"):
        imported, skipped, conflicts = [], [], []
        for record in records:
            request_id = record.get("request_id")
            if not isinstance(request_id, str):
                conflicts.append({"request_id": request_id, "reason": "missing request_id"})
                continue
            try:
                kind = record.get("kind", "fill")
                if kind in ("deposit", "withdraw", "dividend", "dividend_tax", "interest"):
                    self.record_cash(account, {**record, "request_id": request_id}, kind=kind, source=source)
                else:
                    self.record_fill(account, {**record, "request_id": request_id}, source=source)
                imported.append(request_id)
            except ValueError as exc:
                conflicts.append({"request_id": request_id, "reason": str(exc)})
        return {"imported": len(imported), "skipped": len(skipped), "conflicts": conflicts}

    def snapshot(self, account):
        fills = [dict(row) for row in self.db.execute("""SELECT id,request,order_id,source,currency,symbol,side,
            quantity,price,amount,commission,stamp,transfer,min_topup,fee,realized,filled_at,note
            FROM ledger_fills WHERE account=? ORDER BY filled_at""", (account,))]
        cash = [dict(row) for row in self.db.execute("""SELECT id,request,kind,currency,delta,balance,created_at,source
            FROM ledger_cash WHERE account=? ORDER BY created_at""", (account,))]
        positions = {}
        for fill in fills:
            pos = positions.setdefault(fill["symbol"], {"currency": fill["currency"], "quantity": 0, "basis": 0})
            if fill["side"] == "buy":
                pos["quantity"] += fill["quantity"]
                pos["basis"] += fill["amount"] + fill["fee"]
            else:
                pos["quantity"] -= fill["quantity"]
                pos["basis"] = sold_basis(pos["basis"], fill["quantity"], pos["quantity"] + fill["quantity"])
        totals = {}
        for currency in sorted({f["currency"] for f in fills} | {c["currency"] for c in cash}):
            buy_delta = sum(-(f["amount"] + f["fee"]) for f in fills if f["currency"] == currency and f["side"] == "buy")
            sell_delta = sum(f["amount"] - f["fee"] for f in fills if f["currency"] == currency and f["side"] == "sell")
            cash_delta = sum(c["delta"] for c in cash if c["currency"] == currency)
            realized = sum(f["realized"] or 0 for f in fills if f["currency"] == currency)
            # Calculate unrealized P&L based on current price vs basis (placeholder).
            unrealized = sum(
                int(pos["quantity"] * Decimal(str(pos.get("current_price", pos["basis"] / max(1, pos["quantity"])))) - pos["basis"])
                for pos in positions.values() if pos["currency"] == currency
            )
            totals[currency] = {
                "cash": cash_delta + buy_delta + sell_delta,
                "realized": realized,
                "unrealized_pnl": int(unrealized),
                "fees": sum(f["fee"] for f in fills if f["currency"] == currency),
            }
        return {"account": account, "fills": fills, "cash_flows": cash, "positions": positions, "totals": totals}

    def merged_snapshot(self, user, currency):
        rows = [dict(row) for row in self.db.execute("""SELECT id,request,order_id,source,currency,symbol,side,
            quantity,price,amount,commission,stamp,transfer,min_topup,fee,realized,filled_at,note
            FROM ledger_fills WHERE account IN (SELECT id FROM brokerage_accounts WHERE user=?)
            AND currency=? ORDER BY filled_at""", (user, currency))]
        cash = [dict(row) for row in self.db.execute("""SELECT id,request,kind,currency,delta,balance,created_at,source
            FROM ledger_cash WHERE account IN (SELECT id FROM brokerage_accounts WHERE user=?)
            AND currency=? ORDER BY created_at""", (user, currency))]
        total_cash = sum(c["delta"] for c in cash) + sum(
            -(f["amount"] + f["fee"]) if f["side"] == "buy" else f["amount"] - f["fee"] for f in rows)
        realized = sum(f["realized"] or 0 for f in rows)
        fees = sum(f["fee"] for f in rows)
        buy_fees = sum(f["fee"] for f in rows if f["side"] == "buy")
        sell_fees = sum(f["fee"] for f in rows if f["side"] == "sell")
        buy_amounts = sum(f["amount"] for f in rows if f["side"] == "buy")
        sell_amounts = sum(f["amount"] for f in rows if f["side"] == "sell")
        effective_buy_bps = round(buy_fees / buy_amounts * 10000, 2) if buy_amounts else 0.0
        effective_sell_bps = round(sell_fees / sell_amounts * 10000, 2) if sell_amounts else 0.0
        return {"currency": currency, "fills": rows, "cash_flows": cash, "total_cash": total_cash,
                "realized_pnl": realized, "fee_total": fees, "effective_buy_bps": effective_buy_bps,
                "effective_sell_bps": effective_sell_bps,
                "round_trip_bps": round((buy_fees + sell_fees) / (buy_amounts + sell_amounts) * 10000, 2) if rows else 0.0}


@router.get("/{account}")
async def snapshot(request: Request, account: str):
    user = require_user(request)["id"]
    identity = request.app.state.identity
    identity.owned(user, account)
    return request.app.state.ledger.snapshot(account)


@router.get("/{account}/merged")
async def merged_snapshot(request: Request, account: str, currency: str | None = None):
    user = require_user(request)["id"]
    identity = request.app.state.identity
    identity.owned(user, account)
    return request.app.state.ledger.merged_snapshot(user, currency or "CNY")


@router.post("/{account}/import", status_code=201)
async def import_batch(request: Request, account: str):
    user = require_user(request)["id"]
    identity = request.app.state.identity
    identity.owned(user, account)

    # Accept both JSON and CSV input formats.
    body = None
    if request.headers.get("content-type", "").startswith("text/csv"):
        csv_text = await request.body()
        records = [{"request_id": f"csv-{i}", **row} for i, row in enumerate(csv_text.decode().splitlines())]
    else:
        body = await body_for(request, "台账导入")
        records = body.get("records") if isinstance(body, dict) else body

    if not isinstance(records, list):
        raise HTTPException(422, "请提供记录列表")
    source = (body or {}).get("source", "statement") if isinstance(body, dict) else "statement"
    result = request.app.state.ledger.import_batch(account, records, source=source)
    return {**result, "snapshot": request.app.state.ledger.snapshot(account)}


@router.put("/{account}/fees")
async def set_transfer_fee(request: Request, account: str):
    user = require_user(request)["id"]
    identity = request.app.state.identity
    identity.owned(user, account)
    body = await body_for(request, "费率设置")
    transfer = body.get("transfer_fee_cents", 0)
    if type(transfer) is not int or not 0 <= transfer <= 1_000_000:
        raise HTTPException(422, "过户费须为 0 至 10000 元之间的整数分")
    return request.app.state.ledger.set_transfer_fee(account, transfer)
