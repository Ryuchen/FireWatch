"""Multi-brokerage ledger: account-scoped historical trades, cash flows, and exact fee breakdown."""
from typing import Any

import csv
import io
from dataclasses import dataclass
from datetime import datetime, timezone
from decimal import Decimal

from fastapi import APIRouter, HTTPException, Request
from firewatch_accounts import brokerage_fee_rule, require_user, user_account_ids
from firewatch_http import body_for
from firewatch_paper import cents, money, sold_basis
from firewatch_sources import INDEX_SYMBOLS, MARKETS, market_currency, normalize

router = APIRouter(prefix="/api/ledger")


def insert_audit(db, account, result_json):
    return db.execute("INSERT INTO ledger_audits(account,result) VALUES(?,?)", (account, result_json))


def audit_history(db, account, limit):
    return db.execute("SELECT result FROM ledger_audits WHERE account=? ORDER BY id DESC LIMIT ?", (account, limit))
STAMP_RATE = Decimal("0.0005")  # Sell-side stamp duty: 0.05% of trade value for stocks; ETFs exempt in secondary market.
ETF_PREFIXES = ("sh51", "sh56", "sh58", "sz15", "sz16")
CASH_KINDS = {"deposit", "withdraw", "dividend", "dividend_tax", "interest"}
CURRENCIES = {currency for _, currency in MARKETS.values()}


def is_etf(symbol):
    return symbol.lower().startswith(ETF_PREFIXES)


@dataclass(frozen=True)
class FeeRule:
    buy_bps: Decimal = Decimal(0)
    sell_bps: Decimal = Decimal(0)
    minimum_cents: int = 0
    transfer_fee_cents: int = 0
    cny_buy_schedule: bool = False


def _round_cents(value):
    return int(value.to_integral_value(rounding="ROUND_HALF_UP"))


def _commission(symbol, side, amount, rule):
    rate = rule.buy_bps if side == "buy" else rule.sell_bps
    if rule.cny_buy_schedule and side == "buy" and not rate and market_currency(symbol) == "CNY":
        return 500 if amount <= 1_000_000 else _round_cents(Decimal(amount) * Decimal("0.000245"))
    return _round_cents(Decimal(amount) * rate / 10_000)


def fee_breakdown(symbol, side, amount_cents, rule, *, min_topup_cents=0):
    commission = _commission(symbol, side, amount_cents, rule)
    domestic = market_currency(symbol) == "CNY"
    stamp = _round_cents(Decimal(amount_cents) * STAMP_RATE) if domestic and side == "sell" and not is_etf(symbol) else 0
    transfer = rule.transfer_fee_cents if domestic else 0
    return {"commission": commission, "stamp": stamp, "transfer": transfer, "min_topup": min_topup_cents,
            "total": commission + stamp + transfer + min_topup_cents}


def order_fee_breakdown(fills, symbol, rule, *, prior_amount=0, prior_paid=0):
    """Charge the incremental order commission, including fills imported in earlier batches."""
    result = []
    for fill in fills:
        prior_amount += fill["amount"]
        base = _commission(symbol, fill["side"], prior_amount, rule)
        due = max(base, rule.minimum_cents)
        topup = max(0, due - max(base, prior_paid))
        fee = fee_breakdown(symbol, fill["side"], fill["amount"], rule)
        fee.update(commission=due - prior_paid, min_topup=topup,
                   total=due - prior_paid + fee["stamp"] + fee["transfer"])
        result.append(fee)
        prior_paid = due
    return result


def csv_records(raw):
    try:
        reader = csv.DictReader(io.StringIO(raw.decode("utf-8-sig"), newline=""), strict=True)
        headers = reader.fieldnames or []
        if "request_id" not in headers or len(set(headers)) != len(headers) or "" in headers:
            raise ValueError()
        records = []
        for row in reader:
            if None in row or None in row.values():
                raise ValueError()
            record = {key: value.strip() for key, value in row.items() if value.strip()}
            if "quantity" in record:
                record["quantity"] = int(record["quantity"])
            records.append(record)
        return records
    except (csv.Error, ValueError) as exc:
        raise HTTPException(422, "请检查 CSV 编码、列名与数据格式") from exc


def validate_id(value):
    # Broker statement references can be opaque strings, including non-UUIDs.
    if not isinstance(value, str) or not value.strip() or len(value) > 160:
        raise ValueError("无效的流水号")


class LedgerStore:
    def __init__(self, db):
        self.db = db
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS ledger_fills (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                account TEXT NOT NULL REFERENCES brokerage_accounts(id) ON DELETE CASCADE,
                request TEXT NOT NULL, order_id TEXT NOT NULL, source TEXT NOT NULL DEFAULT 'simulated',
                currency TEXT NOT NULL, symbol TEXT NOT NULL, side TEXT NOT NULL,
                quantity INTEGER NOT NULL, price TEXT NOT NULL, amount NUMERIC NOT NULL,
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
            CREATE INDEX IF NOT EXISTS ledger_orders ON ledger_fills(account, order_id);
            CREATE TABLE IF NOT EXISTS ledger_audits (
                id INTEGER PRIMARY KEY, account TEXT NOT NULL REFERENCES brokerage_accounts(id) ON DELETE CASCADE,
                result TEXT NOT NULL);
            CREATE INDEX IF NOT EXISTS ledger_history ON ledger_audits(account, id);
        """)

        if "cny_buy_schedule" not in {row[1] for row in db.execute("PRAGMA table_info(ledger_fee_rules)")}:
            db.execute("ALTER TABLE ledger_fee_rules ADD COLUMN cny_buy_schedule INTEGER NOT NULL DEFAULT 0")

    def fee_rule(self, account):
        row = brokerage_fee_rule(self.db, account)
        if not row:
            raise HTTPException(404, "找不到该证券账户")
        transfer = self.db.execute("SELECT transfer_fee_cents,cny_buy_schedule FROM ledger_fee_rules WHERE account=?",
                                   (account,)).fetchone()
        return FeeRule(buy_bps=Decimal(str(row["buy_bps"])), sell_bps=Decimal(str(row["sell_bps"])),
                       minimum_cents=row["minimum"], transfer_fee_cents=transfer["transfer_fee_cents"] if transfer else 0,
                       cny_buy_schedule=bool(transfer and transfer["cny_buy_schedule"]))

    def set_transfer_fee(self, account, transfer_fee_cents, schedule=None):
        with self.db:
            self.db.execute("""INSERT INTO ledger_fee_rules(account,transfer_fee_cents) VALUES(?,?)
                               ON CONFLICT(account) DO UPDATE SET transfer_fee_cents=excluded.transfer_fee_cents""",
                            (account, transfer_fee_cents))
            if schedule is not None:
                self.db.execute("UPDATE ledger_fee_rules SET cny_buy_schedule=? WHERE account=?", (schedule, account))
        return {"transfer_fee_cents": transfer_fee_cents, "cny_buy_schedule": self.fee_rule(account).cny_buy_schedule}

    def record_fill(self, account, body, *, source="simulated"):
        request_id = body.get("request_id")
        validate_id(request_id)
        order = body.get("order", request_id)
        validate_id(order)
        note = body.get("note", "")
        if not isinstance(note, str) or len(note) > 500:
            raise ValueError("请检查成交备注")
        symbol = normalize(body.get("symbol"))
        if symbol in INDEX_SYMBOLS:
            raise ValueError("请填写可交易标的代码")
        side, qty = body.get("side"), body.get("quantity")
        if side not in ("buy", "sell") or type(qty) is not int or not 1 <= qty <= 10_000_000:
            raise ValueError("请选择买卖方向，数量须为 1 至 1000 万的整数")
        price = money(body.get("price"), 4, "成交单价")
        amount = cents(price * Decimal(qty))
        if not 0 < amount <= 10**15:
            raise ValueError("成交金额超出范围")
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            prior = self.db.execute("""SELECT id,symbol,side,price,quantity,order_id,note FROM ledger_fills
                WHERE account=? AND request=?""", (account, request_id)).fetchone()
            if prior:
                if (prior["symbol"], prior["side"], Decimal(str(prior["price"])), prior["quantity"],
                        prior["order_id"], prior["note"]) != (symbol, side, price, qty, order, note):
                    raise ValueError("此流水号已用于其他操作")
                return prior["id"]
            if self.db.execute("SELECT 1 FROM ledger_cash WHERE account=? AND request=?", (account, request_id)).fetchone():
                raise ValueError("此流水号已用于其他操作")
            previous = self.db.execute("""SELECT symbol,side,sum(amount),sum(commission) FROM ledger_fills
                WHERE account=? AND order_id=? GROUP BY symbol,side""", (account, order)).fetchall()
            if previous and (len(previous) != 1 or tuple(previous[0][:2]) != (symbol, side)):
                raise ValueError("同一委托的标的与方向必须一致")
            fee = order_fee_breakdown([{"side": side, "amount": amount}], symbol, self.fee_rule(account),
                                      prior_amount=previous[0][2] if previous else 0,
                                      prior_paid=previous[0][3] if previous else 0)[0]
            pos = self.db.execute("""SELECT quantity,basis FROM ledger_positions
                WHERE account=? AND symbol=?""", (account, symbol)).fetchone()
            old_qty = pos["quantity"] if pos else 0
            old_basis = pos["basis"] if pos else 0
            realized = removed = 0
            if side == "sell":
                if pos is None or pos["quantity"] < qty:
                    raise ValueError("可卖数量不足")
                removed = sold_basis(pos["basis"], qty, pos["quantity"])
                realized = amount - fee["total"] - removed
            self.db.execute("""INSERT INTO ledger_fills(account,request,order_id,source,currency,symbol,side,
                quantity,price,amount,commission,stamp,transfer,min_topup,fee,realized,filled_at,note)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
                            (account, request_id, order, source, market_currency(symbol),
                             symbol, side, qty, str(price), amount, fee["commission"], fee["stamp"],
                             fee["transfer"], fee["min_topup"], fee["total"], realized,
                             datetime.now(timezone.utc).isoformat(), body.get("note", "")))
            new_qty = old_qty + qty if side == "buy" else old_qty - qty
            new_basis = old_basis + amount + fee["total"] if side == "buy" else old_basis - removed
            if new_qty:
                self.db.execute("""INSERT INTO ledger_positions(account,symbol,currency,quantity,basis)
                    VALUES(?,?,?,?,?) ON CONFLICT(account,symbol) DO UPDATE SET quantity=excluded.quantity,
                    basis=excluded.basis""", (account, symbol, market_currency(symbol), new_qty, new_basis))
            else:
                self.db.execute("DELETE FROM ledger_positions WHERE account=? AND symbol=?", (account, symbol))

    def record_cash(self, account, body, *, kind="deposit", source="simulated"):
        request_id = body.get("request_id")
        validate_id(request_id)
        currency = body.get("currency")
        if not isinstance(currency, str) or currency not in CURRENCIES:
            raise ValueError("不支持的币种")
        amount = cents(money(body.get("amount"), 2, "金额"))
        delta = amount if kind in ("deposit", "dividend", "interest") else -amount
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            prior = self.db.execute("""SELECT id,currency,delta,kind FROM ledger_cash
                WHERE account=? AND request=?""", (account, request_id)).fetchone()
            if prior:
                if tuple(prior[1:]) != (currency, delta, kind):
                    raise ValueError("此流水号已用于其他操作")
                return prior["id"]
            if self.db.execute("SELECT 1 FROM ledger_fills WHERE account=? AND request=?", (account, request_id)).fetchone():
                raise ValueError("此流水号已用于其他操作")
            balance = self.db.execute("""SELECT coalesce(sum(delta),0)
                FROM (SELECT delta FROM ledger_cash WHERE account=? AND currency=?
                      UNION ALL SELECT CASE WHEN f.side='buy' THEN -(f.amount+f.fee) ELSE f.amount-f.fee END
                      FROM ledger_fills f WHERE account=? AND f.currency=?)""",
                             (account, currency, account, currency)).fetchone()[0]
            self.db.execute("""INSERT INTO ledger_cash(account,request,kind,currency,delta,balance,created_at,source)
                VALUES(?,?,?,?,?,?,?,?)""",
                            (account, request_id, kind, currency, delta, balance + delta,
                             datetime.now(timezone.utc).isoformat(), source))

    def import_batch(self, account, records, *, source="statement"):
        imported, conflicts = 0, []
        for record in records:
            request_id = record.get("request_id")
            if not isinstance(request_id, str):
                conflicts.append({"request_id": None, "reason": "missing request_id"})
                continue
            try:
                kind = record.get("kind", "fill")
                if not isinstance(kind, str) or (kind != "fill" and kind not in CASH_KINDS):
                    raise ValueError("不支持的流水类型")
                if kind in CASH_KINDS:
                    self.record_cash(account, record, kind=kind, source=source)
                else:
                    self.record_fill(account, record, source=source)
                imported += 1
            except ValueError as exc:
                conflicts.append({"request_id": request_id, "reason": str(exc)})
        return {"imported": imported, "skipped": 0, "conflicts": conflicts}

    def snapshot(self, account, market=None):
        fills = [dict(row) for row in self.db.execute("""SELECT id,request,order_id,source,currency,symbol,side,
            quantity,CAST(price AS TEXT) AS price,amount,commission,stamp,transfer,min_topup,fee,realized,filled_at,note
            FROM ledger_fills WHERE account=? ORDER BY filled_at""", (account,))]
        cash = [dict(row) for row in self.db.execute("""SELECT id,request,kind,currency,delta,balance,created_at,source
            FROM ledger_cash WHERE account=? ORDER BY created_at""", (account,))]
        positions = {row["symbol"]: dict(row) for row in self.db.execute(
            "SELECT symbol,currency,quantity,basis FROM ledger_positions WHERE account=?", (account,))}
        totals = {}
        for currency in sorted({f["currency"] for f in fills} | {c["currency"] for c in cash}):
            buy_delta = sum(-(f["amount"] + f["fee"]) for f in fills if f["currency"] == currency and f["side"] == "buy")
            sell_delta = sum(f["amount"] - f["fee"] for f in fills if f["currency"] == currency and f["side"] == "sell")
            cash_delta = sum(c["delta"] for c in cash if c["currency"] == currency)
            realized = sum(f["realized"] or 0 for f in fills if f["currency"] == currency)
            held = [pos for pos in positions.values() if pos["currency"] == currency]
            unrealized = 0
            for pos in held:
                quote = market.quote_lookup(pos["symbol"]) if market else None
                if (not quote or quote.get("stale") or not quote.get("price")
                        or quote.get("quote_currency", quote.get("currency", currency)) != currency):
                    unrealized = None
                    break
                unrealized += cents(Decimal(str(quote["price"])) * pos["quantity"]) - pos["basis"]
            totals[currency] = {
                "cash": cash_delta + buy_delta + sell_delta,
                "realized": realized,
                "unrealized_pnl": unrealized,
                "fees": sum(f["fee"] for f in fills if f["currency"] == currency),
            }
        rule = self.fee_rule(account)
        return {"account": account, "fills": fills, "cash_flows": cash, "positions": positions, "totals": totals,
                "transfer_fee_cents": rule.transfer_fee_cents, "cny_buy_schedule": rule.cny_buy_schedule}

    def merged_snapshot(self, user, currency):
        account_ids = user_account_ids(self.db, user)
        placeholders = ",".join("?" for _ in account_ids) or "NULL"
        rows = [dict(row) for row in self.db.execute(f"""SELECT id,request,order_id,source,currency,symbol,side,
            quantity,CAST(price AS TEXT) AS price,amount,commission,stamp,transfer,min_topup,fee,realized,filled_at,note
            FROM ledger_fills WHERE account IN ({placeholders})
            AND currency=? ORDER BY filled_at""", (*account_ids, currency))]
        cash = [dict(row) for row in self.db.execute(f"""SELECT id,request,kind,currency,delta,balance,created_at,source
            FROM ledger_cash WHERE account IN ({placeholders})
            AND currency=? ORDER BY created_at""", (*account_ids, currency))]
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


@router.get("/{account}", response_model=dict[str, Any])
def snapshot(request: Request, account: str):
    user = require_user(request)["id"]
    identity = request.app.state.identity
    identity.owned(user, account)
    return request.app.state.ledger.snapshot(account, request.app.state.market)


@router.get("/{account}/merged", response_model=dict[str, Any])
def merged_snapshot(request: Request, account: str, currency: str | None = None):
    user = require_user(request)["id"]
    identity = request.app.state.identity
    identity.owned(user, account)
    return request.app.state.ledger.merged_snapshot(user, currency or "CNY")


@router.post("/{account}/import", status_code=201, response_model=dict[str, Any])
async def import_batch(request: Request, account: str):
    user = require_user(request)["id"]
    identity = request.app.state.identity
    identity.owned(user, account)

    source = "statement"
    if request.headers.get("content-type", "").partition(";")[0].strip().lower() == "text/csv":
        raw = bytearray()
        async for block in request.stream():
            raw.extend(block)
            if len(raw) > 24000:
                raise HTTPException(413, "台账导入过长")
        records = csv_records(raw)
    else:
        body = await body_for(request, "台账导入")
        records = body.get("records")
        source = body.get("source", source)
    if not isinstance(records, list) or not records or not all(isinstance(row, dict) for row in records):
        raise HTTPException(422, "请提供记录列表")
    if not isinstance(source, str) or len(source) > 64:
        raise HTTPException(422, "请检查记录来源")
    result = request.app.state.ledger.import_batch(account, records, source=source)
    return {**result, "snapshot": request.app.state.ledger.snapshot(account, request.app.state.market)}


@router.put("/{account}/fees", response_model=dict[str, Any])
async def set_transfer_fee(request: Request, account: str):
    user = require_user(request)["id"]
    identity = request.app.state.identity
    identity.owned(user, account)
    body = await body_for(request, "费率设置")
    transfer = body.get("transfer_fee_cents", 0)
    if type(transfer) is not int or not 0 <= transfer <= 1_000_000:
        raise HTTPException(422, "过户费须为 0 至 10000 元之间的整数分")
    schedule = body.get("cny_buy_schedule")
    if schedule is not None and type(schedule) is not bool:
        raise HTTPException(422, "请选择有效的佣金规则")
    return request.app.state.ledger.set_transfer_fee(account, transfer, schedule)
