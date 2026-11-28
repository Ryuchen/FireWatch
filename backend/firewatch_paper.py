"""Account-scoped cash and fills for the local paper trading ledger."""

from datetime import datetime, timezone
from decimal import Decimal, ROUND_HALF_UP
import re
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request

from firewatch_sources import INDEX_SYMBOLS, MARKETS, market_currency, normalize
from firewatch_tracking import body_for, local_client

router = APIRouter(prefix="/api/paper")
CURRENCIES = tuple(currency for _, currency in MARKETS.values())
PAGE = 30
FILL_COLUMNS = "id, currency, symbol, side, quantity, price, fee, amount, realized, filled_at, note, anchor, quote_as_of"


def money(value, places, label, *, allow_zero=False):
    if not isinstance(value, str) or not re.fullmatch(rf"[0-9]{{1,10}}(?:\.[0-9]{{1,{places}}})?", value):
        raise ValueError(f"请填写有效的{label}，最多 {places} 位小数")
    amount = Decimal(value)
    if not allow_zero and not amount:
        raise ValueError(f"{label}须大于零")
    return amount


def cents(value):
    return int((value * 100).to_integral_value(rounding=ROUND_HALF_UP))


def trade_fields(body, market):
    request_id = body.get("request_id")
    if not isinstance(request_id, str) or str(UUID(request_id, version=4)) != request_id:
        raise ValueError("模拟成交请求标识无效")
    try:
        symbol = normalize(body.get("symbol"))
    except ValueError as exc:
        raise ValueError("请输入有效的股票代码") from exc
    if symbol in INDEX_SYMBOLS:
        raise ValueError("指数仅供观察，请填写可交易标的代码")
    currency = market_currency(symbol)
    side, qty = body.get("side"), body.get("quantity")
    if side not in ("buy", "sell") or type(qty) is not int or not 1 <= qty <= 10_000_000:
        raise ValueError("请选择买卖方向，数量须为 1 至 1000 万的整数")
    fee = cents(money(body.get("fee", "0"), 2, "费用", allow_zero=True))
    note = body.get("note", "")
    anchor = body.get("anchor", "")
    if not isinstance(note, str) or len(note) > 500 or not isinstance(anchor, str) or len(anchor) > 140:
        raise ValueError("交易笔记或研究节点标识过长")
    price = money(body.get("price"), 4, "成交单价")
    source = body.get("quote_as_of")
    if source is not None:
        quote = market.quote_at(symbol, source)
        if not quote or quote.get("quote_currency", quote.get("currency", currency)) != currency or Decimal(str(quote["price"])) != price:
            raise HTTPException(409, "参考快照已更新或已离线，请重新带入快照或录入模拟价格")
    amount = cents(price * qty)
    if not 0 < amount <= 10 ** 13 or fee > amount:
        raise ValueError("成交金额须大于 0.00 且不超过 1000 亿元，费用不得超过成交金额")
    return request_id, symbol, currency, side, qty, format(price.normalize(), "f"), fee, amount, note.strip(), anchor, source


class PaperStore:
    def __init__(self, db):
        self.db = db
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS paper_wallets (
                client TEXT NOT NULL, account TEXT NOT NULL, currency TEXT NOT NULL,
                initial INTEGER NOT NULL, cash INTEGER NOT NULL, realized INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY(client, account, currency)
            );
            CREATE TABLE IF NOT EXISTS paper_positions (
                client TEXT NOT NULL, account TEXT NOT NULL, currency TEXT NOT NULL,
                symbol TEXT NOT NULL, quantity INTEGER NOT NULL, basis INTEGER NOT NULL,
                PRIMARY KEY(client, account, symbol),
                FOREIGN KEY(client, account, currency) REFERENCES paper_wallets ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS paper_fills (
                id INTEGER PRIMARY KEY AUTOINCREMENT, request TEXT NOT NULL, client TEXT NOT NULL,
                account TEXT NOT NULL, currency TEXT NOT NULL, symbol TEXT NOT NULL, side TEXT NOT NULL,
                quantity INTEGER NOT NULL, price TEXT NOT NULL, fee INTEGER NOT NULL, amount INTEGER NOT NULL,
                realized INTEGER, filled_at TEXT NOT NULL, note TEXT NOT NULL, anchor TEXT NOT NULL, quote_as_of TEXT,
                UNIQUE(client, account, request),
                FOREIGN KEY(client, account, currency) REFERENCES paper_wallets ON DELETE CASCADE
            );
            CREATE INDEX IF NOT EXISTS paper_history ON paper_fills(client, account, id DESC);
        """)

    def history(self, client, account, before=None):
        rows = self.db.execute(f"""SELECT {FILL_COLUMNS} FROM paper_fills
            WHERE client=? AND account=? AND (? IS NULL OR id < ?) ORDER BY id DESC LIMIT ?""",
                               (client, account, before, before, PAGE + 1)).fetchall()
        return {"fills": [dict(row) for row in rows[:PAGE]], "next": rows[PAGE-1]["id"] if len(rows) > PAGE else None}

    def fill_record(self, client, account, fill_id):
        row = self.db.execute(f"SELECT {FILL_COLUMNS} FROM paper_fills WHERE client=? AND account=? AND id=?",
                              (client, account, fill_id)).fetchone()
        return dict(row) if row else None

    def latest_fills(self, client, account, symbols):
        if not symbols:
            return {}
        placeholders = ",".join("?" for _ in symbols)
        rows = self.db.execute(f"""SELECT {FILL_COLUMNS} FROM paper_fills WHERE id IN (
            SELECT max(id) FROM paper_fills WHERE client=? AND account=? AND symbol IN ({placeholders}) GROUP BY symbol
        )""", (client, account, *symbols)).fetchall()
        return {row["symbol"]: dict(row) for row in rows}

    def snapshot(self, client, account):
        wallets = self.db.execute("SELECT currency, initial, cash, realized FROM paper_wallets WHERE client=? AND account=?",
                                  (client, account)).fetchall()
        positions = self.db.execute("""SELECT symbol, currency, quantity, basis FROM paper_positions
            WHERE client=? AND account=? ORDER BY currency, symbol""", (client, account)).fetchall()
        return {"wallets": [dict(row) for row in wallets], "positions": [dict(row) for row in positions],
                **self.history(client, account)}

    def fund(self, client, account, currency, initial):
        with self.db:
            self.db.execute("INSERT OR IGNORE INTO paper_wallets(client, account, currency, initial, cash) VALUES (?,?,?,?,?)",
                            (client, account, currency, initial, initial))
            row = self.db.execute("SELECT initial FROM paper_wallets WHERE client=? AND account=? AND currency=?",
                                  (client, account, currency)).fetchone()
            if row["initial"] != initial:
                raise HTTPException(409, "该币种的模拟资金已初始化")
        return self.snapshot(client, account)

    def fill(self, client, account, body, market):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            exists = self.db.execute("SELECT id FROM paper_fills WHERE client=? AND account=? AND request=?",
                                     (client, account, body.get("request_id") if isinstance(body.get("request_id"), str) else None)).fetchone()
            if exists:
                return self.snapshot(client, account)
            request, symbol, currency, side, qty, price, fee, amount, note, anchor, source = trade_fields(body, market)
            wallet = self.db.execute("SELECT cash FROM paper_wallets WHERE client=? AND account=? AND currency=?",
                                     (client, account, currency)).fetchone()
            if wallet is None:
                raise HTTPException(409, f"请先设置 {currency} 模拟资金")
            position = self.db.execute("SELECT quantity, basis FROM paper_positions WHERE client=? AND account=? AND symbol=?",
                                       (client, account, symbol)).fetchone()
            prior_quantity, basis = tuple(position) if position else (0, 0)
            realized = None
            if side == "buy":
                cash_delta = -(amount + fee)
                if wallet["cash"] < -cash_delta:
                    raise HTTPException(409, "可用模拟资金不足")
                quantity, basis = prior_quantity + qty, basis - cash_delta
            else:
                if prior_quantity < qty:
                    raise HTTPException(409, "可卖数量不足")
                cash_delta = amount - fee
                removed = (2 * basis * qty + prior_quantity) // (2 * prior_quantity)
                quantity, basis = prior_quantity - qty, basis - removed
                realized = cash_delta - removed
            if quantity:
                self.db.execute("""INSERT INTO paper_positions VALUES(?,?,?,?,?,?)
                    ON CONFLICT(client,account,symbol) DO UPDATE SET quantity=excluded.quantity, basis=excluded.basis""",
                                (client, account, currency, symbol, quantity, basis))
            else:
                self.db.execute("DELETE FROM paper_positions WHERE client=? AND account=? AND symbol=?", (client, account, symbol))
            self.db.execute("UPDATE paper_wallets SET cash=cash+?,realized=realized+? WHERE client=? AND account=? AND currency=?",
                            (cash_delta, realized or 0, client, account, currency))
            self.db.execute("""INSERT INTO paper_fills(request,client,account,currency,symbol,side,quantity,price,fee,
                amount,realized,filled_at,note,anchor,quote_as_of) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
                            (request, client, account, currency, symbol, side, qty, price, fee, amount, realized,
                             datetime.now(timezone.utc).isoformat(), note, anchor, source))
        return self.snapshot(client, account)


@router.get("")
async def snapshot(request: Request, account: str):
    return request.app.state.paper.snapshot(local_client(request, account, "模拟盘"), account)


@router.get("/fills")
async def history(request: Request, account: str, before: int):
    return request.app.state.paper.history(local_client(request, account, "模拟盘"), account, before)


@router.get("/fills/{fill_id}")
async def fill_record(request: Request, account: str, fill_id: int):
    client = local_client(request, account, "模拟盘")
    if not 0 < fill_id < 2 ** 63:
        raise HTTPException(404, "当前账户找不到这笔模拟成交")
    row = request.app.state.paper.fill_record(client, account, fill_id)
    if row is None:
        raise HTTPException(404, "当前账户找不到这笔模拟成交")
    return row


@router.post("/fund")
async def fund(request: Request, account: str):
    client = local_client(request, account, "模拟盘")
    body = await body_for(request, "模拟资金设置")
    currency = body.get("currency")
    try:
        if currency not in CURRENCIES:
            raise ValueError("请选择支持的模拟资金币种")
        initial = cents(money(body.get("initial"), 2, "期初虚拟资金"))
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    return request.app.state.paper.fund(client, account, currency, initial)


@router.post("/fills")
async def fill(request: Request, account: str):
    client = local_client(request, account, "模拟盘")
    body = await body_for(request, "模拟成交设置")
    try:
        return request.app.state.paper.fill(client, account, body, request.app.state.market)
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc


@router.delete("/account")
async def remove_account(request: Request, account: str):
    client = local_client(request, account, "账户")
    await body_for(request, "账户设置")
    db = request.app.state.paper.db
    with db:
        db.execute("DELETE FROM tracking_tasks WHERE client=? AND account=?", (client, account))
        db.execute("DELETE FROM paper_wallets WHERE client=? AND account=?", (client, account))
        request.app.state.station_history.delete_account(client, account)
    return {"ok": True}
