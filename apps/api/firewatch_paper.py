"""Account-scoped cash and fills for the local paper trading ledger."""

from datetime import datetime, time, timedelta, timezone
from decimal import Decimal, ROUND_HALF_UP
import re
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request

from firewatch_paper_liquidity import crosses_limit, opposite_level
from firewatch_schemas import (PaperChainStateResponse, PaperClosuresPageResponse, PaperFillResponse,
                               PaperFillsPageResponse, PaperSnapshotResponse, PaperTransfersPageResponse,
                               PaperWalletSnapshotResponse, OkResponse)
from firewatch_sources import INDEX_SYMBOLS, MARKETS, MARKET_TIMEZONES, market_currency, normalize
from firewatch_http import body_for
from firewatch_accounts import brokerage_fee_rule_for_user, delete_brokerage_account, user_account_count
from firewatch_tracking import delete_tracking_tasks, local_client
from starlette.concurrency import run_in_threadpool

router = APIRouter(prefix="/api/paper")


def fill_exists(db, client, account, request):
    return db.execute("SELECT id FROM paper_fills WHERE client=? AND account=? AND request=?",
                      (client, account, request)).fetchone()


def held_cny_symbols(db, client, account):
    return {row[0] for row in db.execute(
        "SELECT symbol FROM paper_positions WHERE client=? AND account=? AND currency='CNY'", (client, account))}


def cny_fills_since(db, client, account, min_id):
    return db.execute("""SELECT id,request,anchor,symbol,side,quantity,price,amount,fee,realized,filled_at
        FROM paper_fills WHERE client=? AND account=? AND currency='CNY' AND id>=? ORDER BY id""",
                       (client, account, min_id))
CURRENCY_TIMEZONES = {currency: MARKET_TIMEZONES[market] for market, (_, currency) in MARKETS.items()}
CURRENCIES = tuple(CURRENCY_TIMEZONES)
PAGE = 30
FILL_COLUMNS = "id, currency, symbol, side, quantity, price, fee, amount, realized, filled_at, note, anchor, quote_as_of"
TICKER_ORDER = """CASE WHEN symbol GLOB 'sh[0-9][0-9][0-9][0-9][0-9][0-9]'
    OR symbol GLOB 'sz[0-9][0-9][0-9][0-9][0-9][0-9]'
    OR symbol GLOB 'bj[0-9][0-9][0-9][0-9][0-9][0-9]'
    THEN substr(symbol, 3) || '.' || upper(substr(symbol, 1, 2)) ELSE symbol END COLLATE NOCASE"""
FILL_SORT = {
    "time": "julianday(filled_at)", "symbol": TICKER_ORDER, "side": "side",
    "quantity": "quantity", "price": "CAST(price AS REAL)", "amount": "amount",
    "fee": "fee", "realized": "realized",
}
CLOSURE_SORT = {
    "symbol": TICKER_ORDER, "opened": "julianday(opened_at)", "closed": "julianday(closed_at)",
    "quantity": "quantity", "cost": "cost", "proceeds": "proceeds", "fees": "fees", "profit": "profit",
}
TRANSFER_SORT = {
    "time": "julianday(created_at)", "delta": "delta", "balance": "balance",
    "kind": """CASE WHEN kind='income' AND delta > 0 THEN '股息／利息'
                    WHEN kind='income' THEN '红利税' WHEN delta > 0 THEN '转入' ELSE '转出' END""",
}


def money(value, places, label, *, allow_zero=False):
    if not isinstance(value, str) or not re.fullmatch(rf"[0-9]{{1,10}}(?:\.[0-9]{{1,{places}}})?", value):
        raise ValueError(f"请填写有效的{label}，最多 {places} 位小数")
    amount = Decimal(value)
    if not allow_zero and not amount:
        raise ValueError(f"{label}须大于零")
    return amount


def cents(value):
    return int((value * 100).to_integral_value(rounding=ROUND_HALF_UP))


def sold_basis(basis, quantity, held):
    return (2 * basis * quantity + held) // (2 * held)


def trade_fields(body, market, *, opening_quote=None, book_ioc=False):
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
    if book_ioc and (opening_quote is None or not source):
        raise ValueError("对手一档撮合需要带时间戳的开盘快照")
    if source is not None:
        quote = opening_quote if opening_quote is not None else market.quote_at(symbol, source)
        quoted = quote.get("open" if opening_quote is not None else "price") if quote else None
        if book_ioc and quote:
            quoted, size = opposite_level(quote, side)
            if qty > size or not crosses_limit(quoted, Decimal(str(quote["open"])), side):
                raise ValueError("模拟成交超出开盘限价或对手一档股数")
        if (not quote or quote.get("quote_currency", quote.get("currency", currency)) != currency
                or quoted is None or Decimal(str(quoted)) != price
                or opening_quote is not None and (quote["symbol"] != symbol or quote["as_of"] != source)):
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
            CREATE TABLE IF NOT EXISTS paper_transfers (
                id INTEGER PRIMARY KEY, client TEXT NOT NULL, account TEXT NOT NULL, currency TEXT NOT NULL,
                request TEXT NOT NULL, delta INTEGER NOT NULL, balance INTEGER NOT NULL, created_at TEXT NOT NULL,
                UNIQUE(client,account,request),
                FOREIGN KEY(client,account,currency) REFERENCES paper_wallets ON DELETE CASCADE
            );
            CREATE INDEX IF NOT EXISTS transfer_history ON paper_transfers(client,account,currency,id DESC);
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
            -- The wallet is one level above the brokerage account: money enters here from outside,
            -- then moves wallet -> account before an order can be filled.
            CREATE TABLE IF NOT EXISTS cash_wallets (
                client TEXT NOT NULL, currency TEXT NOT NULL, balance INTEGER NOT NULL,
                contributed INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(client, currency)
            );
            CREATE TABLE IF NOT EXISTS wallet_transfers (
                id INTEGER PRIMARY KEY AUTOINCREMENT, client TEXT NOT NULL, currency TEXT NOT NULL,
                request TEXT NOT NULL UNIQUE, route TEXT NOT NULL, delta INTEGER NOT NULL,
                balance INTEGER NOT NULL, created_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS wallet_history ON wallet_transfers(client, currency, id DESC);
        """)

    def _ledger_page(self, source, params, item_key, id_key, table, client, account, before, sort):
        if sort is None:
            rows = self.db.execute(
                f"SELECT * FROM ({source}) WHERE (? IS NULL OR {id_key} < ?) ORDER BY {id_key} DESC LIMIT ?",
                (*params, before, before, PAGE + 1),
            ).fetchall()
            return {item_key: [dict(row) for row in rows[:PAGE]],
                    "next": rows[PAGE - 1][id_key] if len(rows) > PAGE else None}

        order, direction, through, offset = sort
        # The immutable journal is fixed to the first page's high-water ID. New
        # entries cannot shift later pages, even if they sort ahead of the cursor.
        if through is None:
            through = self.db.execute(
                f"SELECT coalesce(max(id),0) FROM {table} WHERE client=? AND account=?", (client, account),
            ).fetchone()[0]
        rows = self.db.execute(
            f"SELECT * FROM ({source}) WHERE {id_key} <= ? "
            f"ORDER BY {order} {direction} NULLS LAST, {id_key} DESC LIMIT ? OFFSET ?",
            (*params, through, PAGE + 1, offset),
        ).fetchall()
        return {item_key: [dict(row) for row in rows[:PAGE]],
                "next": offset + PAGE if len(rows) > PAGE else None, "through": through}

    def history(self, client, account, before=None, currency=None, symbol=None, side=None, first=None, last=None,
                *, sort=None):
        source = f"""SELECT {FILL_COLUMNS} FROM paper_fills
            WHERE client=? AND account=?
            AND (? IS NULL OR currency=?) AND (? IS NULL OR symbol=?) AND (? IS NULL OR side=?)
            AND (? IS NULL OR id>=?) AND (? IS NULL OR id<=?)"""
        return self._ledger_page(source, (client, account, currency, currency, symbol, symbol, side, side,
                                          first, first, last, last), "fills", "id", "paper_fills",
                                 client, account, before, sort)


    def closures(self, client, account, currency, symbol, before, *, sort=None):
        # A completed cycle starts at a flat position and ends at the next flat position.
        # Read the immutable fills so existing ledgers and retried orders use the same history.
        source = """
            WITH balances AS (
                SELECT *, sum(CASE side WHEN 'buy' THEN quantity ELSE -quantity END)
                    OVER (PARTITION BY symbol ORDER BY id ROWS UNBOUNDED PRECEDING) AS remaining
                FROM paper_fills WHERE client=? AND account=? AND currency=? AND (? IS NULL OR symbol=?)
            ), cycles AS (
                SELECT *, sum(CASE WHEN side='buy' AND remaining=quantity THEN 1 ELSE 0 END)
                    OVER (PARTITION BY symbol ORDER BY id ROWS UNBOUNDED PRECEDING) AS cycle
                FROM balances
            )
            SELECT symbol, currency, min(id) AS first_id, max(id) AS last_id,
                min(filled_at) AS opened_at,
                max(CASE WHEN remaining=0 THEN filled_at END) AS closed_at,
                sum(CASE WHEN side='buy' THEN quantity ELSE 0 END) AS quantity,
                sum(CASE WHEN side='buy' THEN amount+fee ELSE 0 END) AS cost,
                sum(CASE WHEN side='sell' THEN amount-fee ELSE 0 END) AS proceeds,
                sum(fee) AS fees, sum(realized) AS profit
            FROM cycles GROUP BY symbol, currency, cycle
            HAVING min(remaining)=0
            """
        return self._ledger_page(source, (client, account, currency, symbol, symbol), "closures", "last_id",
                                 "paper_fills", client, account, before, sort)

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
        wallets = self.db.execute("""SELECT currency, initial, cash, realized, initial + COALESCE(
            (SELECT sum(delta) FROM paper_transfers t WHERE t.client=w.client AND t.account=w.account AND t.currency=w.currency
            AND t.request NOT LIKE 'broker-import:%:income:%'),0)
            AS net_contributions FROM paper_wallets w WHERE client=? AND account=?""",
                                  (client, account)).fetchall()
        positions = self.db.execute("""SELECT symbol, currency, quantity, basis FROM paper_positions
            WHERE client=? AND account=? ORDER BY currency, symbol""", (client, account)).fetchall()
        at = datetime.now(timezone.utc)
        daily = {row["currency"]: self._daily_activity(client, account, row["currency"], at) for row in wallets}
        return {"wallets": [dict(row) for row in wallets], "positions": [dict(row) for row in positions],
                "daily": daily, **self.history(client, account)}

    def _daily_activity(self, client, account, currency, at):
        zone = CURRENCY_TIMEZONES[currency]
        date = at.astimezone(zone).date()
        start = datetime.combine(date, time.min, tzinfo=zone).isoformat()
        end = datetime.combine(date + timedelta(days=1), time.min, tzinfo=zone).isoformat()
        params = (client, account, currency, date.isoformat(), start, end)
        # Parse timestamps with offsets, and treat date-only imports as market-local dates.
        fills = self.db.execute("""SELECT symbol,
                sum(CASE side WHEN 'buy' THEN quantity ELSE -quantity END) AS shares,
                sum(CASE side WHEN 'buy' THEN -amount-fee ELSE amount-fee END) AS cash
            FROM paper_fills WHERE client=? AND account=? AND currency=?
            AND (filled_at=? OR (length(filled_at)>10 AND julianday(filled_at)>=julianday(?) AND julianday(filled_at)<julianday(?)))
            GROUP BY symbol ORDER BY symbol""", params).fetchall()
        income = self.db.execute("""SELECT coalesce(sum(delta),0) FROM paper_transfers
            WHERE client=? AND account=? AND currency=? AND request LIKE 'broker-import:%:income:%'
            AND (created_at=? OR (length(created_at)>10 AND julianday(created_at)>=julianday(?) AND julianday(created_at)<julianday(?)))""",
                                 params).fetchone()[0]
        return {"day": date.isoformat(), "trades": [dict(row) for row in fills], "income": income}

    def transfers(self, client, account, currency, before, *, sort=None):
        source = """SELECT id,delta,balance,created_at,
                CASE WHEN request LIKE 'broker-import:%:income:%' THEN 'income' ELSE 'transfer' END AS kind,
                CASE WHEN request LIKE 'broker-import:gw:%' THEN '长城证券'
                     WHEN request LIKE 'broker-import:citic:%' THEN '中信建投' END AS broker
            FROM paper_transfers WHERE client=? AND account=? AND currency=?"""
        return self._ledger_page(source, (client, account, currency), "items", "id", "paper_transfers",
                                 client, account, before, sort)

    def transfer(self, client, account, body):
        currency, direction = body.get("currency"), body.get("direction")
        route = body.get("route", "external")
        if currency not in CURRENCIES or direction not in ("deposit", "withdraw"):
            raise ValueError("请选择币种及资金方向")
        if route not in ("external", "wallet"):
            raise ValueError("请选择资金划转的来源")
        amount = cents(money(body.get("amount"), 2, "金额"))
        delta = amount if direction == "deposit" else -amount
        key = body.get("request_id")
        if not isinstance(key, str) or str(UUID(key, version=4)) != key:
            raise ValueError("无效的资金流水标识")
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            prior = self.db.execute(
                "SELECT currency,delta FROM paper_transfers WHERE client=? AND account=? AND request=?",
                (client, account, key),
            ).fetchone()
            if prior:
                if tuple(prior) != (currency, delta):
                    raise HTTPException(409, "此流水号已用于其他操作")
                return self.snapshot(client, account)
            self.db.execute(
                "INSERT OR IGNORE INTO paper_wallets(client,account,currency,initial,cash) VALUES(?,?,?,0,0)",
                (client, account, currency),
            )
            if route == "wallet":
                wallet = self.db.execute(
                    "SELECT balance FROM cash_wallets WHERE client=? AND currency=?", (client, currency)
                ).fetchone()
                if wallet is None or (direction == "deposit" and wallet["balance"] < amount):
                    raise HTTPException(409, f"钱包里没有足够的 {currency}")
                moved = self.db.execute(
                    """UPDATE cash_wallets SET balance=balance-? WHERE client=? AND currency=?
                    AND balance-? BETWEEN 0 AND 9000000000000000""",
                    (delta, client, currency, delta),
                )
                if not moved.rowcount:
                    raise HTTPException(409, "钱包余额超出上限")
                self.db.execute(
                    """INSERT INTO wallet_transfers(client,currency,request,route,delta,balance,created_at)
                    VALUES(?,?,?,?,?,?,?)""",
                    (client, currency, key, "to_account" if direction == "deposit" else "from_account", -delta,
                     self.db.execute("SELECT balance FROM cash_wallets WHERE client=? AND currency=?",
                                     (client, currency)).fetchone()["balance"],
                     datetime.now(timezone.utc).isoformat()),
                )
            updated = self.db.execute(
                """UPDATE paper_wallets SET cash=cash+? WHERE client=? AND account=? AND currency=?
                AND cash+? BETWEEN 0 AND 9000000000000000""",
                (delta, client, account, currency, delta),
            )
            if not updated.rowcount:
                raise HTTPException(409, "可用现金不足或余额超出上限")
            self.db.execute(
                """INSERT INTO paper_transfers(client,account,currency,request,delta,balance,created_at)
                SELECT client,account,currency,?,?,cash,? FROM paper_wallets WHERE client=? AND account=? AND currency=?""",
                (key, delta, datetime.now(timezone.utc).isoformat(), client, account, currency),
            )
        return self.snapshot(client,account)

    def wallet_snapshot(self, client, before=None):
        wallets = self.db.execute(
            "SELECT currency, balance, contributed FROM cash_wallets WHERE client=? ORDER BY currency", (client,)
        ).fetchall()
        rows = self.db.execute(
            """SELECT id,currency,route,delta,balance,created_at FROM wallet_transfers
            WHERE client=? AND (? IS NULL OR id<?) ORDER BY id DESC LIMIT ?""",
            (client, before, before, PAGE + 1),
        ).fetchall()
        return {"wallets": [dict(row) for row in wallets],
                "items": [dict(row) for row in rows[:PAGE]],
                "next": rows[PAGE - 1]["id"] if len(rows) > PAGE else None}

    def wallet_transfer(self, client, body):
        currency, direction = body.get("currency"), body.get("direction")
        if currency not in CURRENCIES or direction not in ("topup", "withdraw"):
            raise ValueError("请选择币种及钱包方向")
        amount = cents(money(body.get("amount"), 2, "金额"))
        delta = amount if direction == "topup" else -amount
        key = body.get("request_id")
        if not isinstance(key, str) or str(UUID(key, version=4)) != key:
            raise ValueError("无效的资金流水标识")
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            prior = self.db.execute(
                "SELECT currency,delta,route FROM wallet_transfers WHERE client=? AND request=?", (client, key)
            ).fetchone()
            if prior:
                if tuple(prior) != (currency, delta, direction):
                    raise HTTPException(409, "此流水号已用于其他操作")
                return self.wallet_snapshot(client)
            self.db.execute("INSERT OR IGNORE INTO cash_wallets(client,currency,balance) VALUES(?,?,0)",
                            (client, currency))
            updated = self.db.execute(
                """UPDATE cash_wallets SET balance=balance+?, contributed=contributed+?
                WHERE client=? AND currency=? AND balance+? BETWEEN 0 AND 9000000000000000""",
                (delta, amount if direction == "topup" else 0, client, currency, delta),
            )
            if not updated.rowcount:
                raise HTTPException(409, "钱包余额不足或超出上限")
            self.db.execute(
                """INSERT INTO wallet_transfers(client,currency,request,route,delta,balance,created_at)
                SELECT client,currency,?,?,?,balance,? FROM cash_wallets WHERE client=? AND currency=?""",
                (key, direction, delta, datetime.now(timezone.utc).isoformat(), client, currency),
            )
        return self.wallet_snapshot(client)

    def fund(self, client, account, currency, initial):
        with self.db:
            self.db.execute("INSERT OR IGNORE INTO paper_wallets(client, account, currency, initial, cash) VALUES (?,?,?,?,?)",
                            (client, account, currency, initial, initial))
            row = self.db.execute("SELECT initial FROM paper_wallets WHERE client=? AND account=? AND currency=?",
                                  (client, account, currency)).fetchone()
            if row["initial"] != initial:
                raise HTTPException(409, "该币种的模拟资金已初始化")
        return self.snapshot(client, account)

    def trade_fee(self, client, account, side, amount, guest_fee, *, check_amount=True):
        if not client.startswith("user:"):
            return guest_fee
        rule = brokerage_fee_rule_for_user(self.db, account, client[5:])
        if not rule:
            raise HTTPException(404, "找不到该证券账户")
        rate = Decimal(str(rule[side + "_bps"]))
        commission = (amount * rate / 10000).to_integral_value(rounding=ROUND_HALF_UP)
        fee = max(rule["minimum"], int(commission))
        if check_amount and fee > amount:
            raise ValueError("最低费用超过成交金额，请检查账户费率或成交数量")
        return fee

    def record_fill(self, client, account, body, market=None, *, opening_quote=None, book_ioc=False, allow_existing=True):
        """Record one simulated fill within a transaction owned by the caller."""
        key = body.get("request_id")
        exists = self.db.execute("SELECT id FROM paper_fills WHERE client=? AND account=? AND request=?",
                                 (client, account, key if isinstance(key, str) else None)).fetchone()
        if exists:
            if not allow_existing:
                raise ValueError("委托标识已对应其他成交，请核对台账")
            return exists["id"]
        if client.startswith("user:"):
            body = {**body, "fee": "0"}
        request, symbol, currency, side, qty, price, fee, amount, note, anchor, source = trade_fields(
            body, market, opening_quote=opening_quote, book_ioc=book_ioc)
        fee = self.trade_fee(client, account, side, amount, fee)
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
            removed = sold_basis(basis, qty, prior_quantity)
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
        cursor = self.db.execute("""INSERT INTO paper_fills(request,client,account,currency,symbol,side,quantity,price,fee,
            amount,realized,filled_at,note,anchor,quote_as_of) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
                        (request, client, account, currency, symbol, side, qty, price, fee, amount, realized,
                         datetime.now(timezone.utc).isoformat(), note, anchor, source))
        return cursor.lastrowid

    def fill(self, client, account, body, market):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            self.record_fill(client, account, body, market)
        return self.snapshot(client, account)


@router.get("", response_model=PaperSnapshotResponse)
def snapshot(request: Request, account: str):
    return request.app.state.paper.snapshot(local_client(request, account, "模拟盘"), account)


@router.get("/wallet", response_model=PaperWalletSnapshotResponse)
def wallet_snapshot(request: Request, account: str, before: int | None = None):
    client = local_client(request, account, "钱包")
    return request.app.state.paper.wallet_snapshot(client, before)


@router.post("/wallet", response_model=PaperWalletSnapshotResponse)
async def wallet_transfer(request: Request, account: str):
    body = await body_for(request, "钱包划转")
    def _fw_db_work():
        client = local_client(request, account, "钱包")
        try:
            return request.app.state.paper.wallet_transfer(client, body)
        except ValueError as exc:
            raise HTTPException(422, str(exc)) from exc
    return await run_in_threadpool(_fw_db_work)


@router.get("/chain", response_model=PaperChainStateResponse)
def chain(request: Request, account: str):
    """One read for the whole simulated chain: binding, wallet, broker rules, cash, positions, fills."""
    client = local_client(request, account, "资金链路")
    identity = request.app.state.identity
    broker = None
    if client.startswith("user:"):
        row = identity.owned(client[5:], account)
        broker = {key: row[key] for key in ("id", "name", "broker", "buy_bps", "sell_bps", "minimum")}
    return {"bound": client.startswith("user:"), "broker": broker,
            "wallet": request.app.state.paper.wallet_snapshot(client),
            "account": request.app.state.paper.snapshot(client, account)}


def filter_symbol(symbol):
    try:
        return normalize(symbol) if symbol else None
    except ValueError as exc:
        raise HTTPException(422, "请输入有效的股票代码") from exc


def ledger_sort(columns, order, before, direction, through, offset):
    if order is None and direction is None and through is None and offset == 0:
        return None
    if (order not in columns or direction not in ("asc", "desc") or before is not None
            or not 0 <= offset < 2 ** 63 or (offset and through is None)
            or (through is not None and not 0 <= through < 2 ** 63)):
        raise HTTPException(422, "请选择有效的排序和分页参数")
    return columns[order], direction.upper(), through, offset


@router.get("/fills", response_model=PaperFillsPageResponse)
def history(request: Request, account: str, before: int | None = None, currency: str | None = None,
                  symbol: str | None = None, side: str | None = None, first: int | None = None, last: int | None = None,
                  order: str | None = None, direction: str | None = None, through: int | None = None, offset: int = 0):
    client = local_client(request, account, "模拟盘")
    if (currency and currency not in CURRENCIES) or side not in (None, "buy", "sell"):
        raise HTTPException(422, "请选择有效的市场或成交方向")
    sort = ledger_sort(FILL_SORT, order, before, direction, through, offset)
    return request.app.state.paper.history(client, account, before, currency, filter_symbol(symbol), side, first, last, sort=sort)


@router.get("/closures", response_model=PaperClosuresPageResponse)
def closures(request: Request, account: str, currency: str, symbol: str | None = None, before: int | None = None,
                   order: str | None = None, direction: str | None = None, through: int | None = None, offset: int = 0):
    client = local_client(request, account, "模拟盘")
    if currency not in CURRENCIES:
        raise HTTPException(422, "请选择有效的市场")
    sort = ledger_sort(CLOSURE_SORT, order, before, direction, through, offset)
    return request.app.state.paper.closures(client, account, currency, filter_symbol(symbol), before, sort=sort)


@router.get("/fills/{fill_id}", response_model=PaperFillResponse)
def fill_record(request: Request, account: str, fill_id: int):
    client = local_client(request, account, "模拟盘")
    if not 0 < fill_id < 2 ** 63:
        raise HTTPException(404, "当前账户找不到这笔模拟成交")
    row = request.app.state.paper.fill_record(client, account, fill_id)
    if row is None:
        raise HTTPException(404, "当前账户找不到这笔模拟成交")
    return row


@router.post("/fund", response_model=PaperSnapshotResponse)
async def fund(request: Request, account: str):
    body = await body_for(request, "模拟资金设置")
    def _fw_db_work():
        client = local_client(request, account, "模拟盘")
        currency = body.get("currency")
        try:
            if currency not in CURRENCIES:
                raise ValueError("请选择支持的模拟资金币种")
            initial = cents(money(body.get("initial"), 2, "期初虚拟资金"))
        except ValueError as exc:
            raise HTTPException(422, str(exc)) from exc
        return request.app.state.paper.fund(client, account, currency, initial)
    return await run_in_threadpool(_fw_db_work)


@router.get("/transfers", response_model=PaperTransfersPageResponse)
def transfers(request: Request, account: str, currency: str, before: int | None = None,
                    order: str | None = None, direction: str | None = None, through: int | None = None, offset: int = 0):
    client = local_client(request, account, "资金流水")
    sort = ledger_sort(TRANSFER_SORT, order, before, direction, through, offset)
    return request.app.state.paper.transfers(client, account, currency, before, sort=sort)


@router.post("/transfers", response_model=PaperSnapshotResponse)
async def transfer(request: Request, account: str):
    body = await body_for(request, "资金划转")
    def _fw_db_work():
        client = local_client(request, account, "资金划转")
        try:
            return request.app.state.paper.transfer(client, account, body)
        except ValueError as exc:
            raise HTTPException(422, str(exc)) from exc
    return await run_in_threadpool(_fw_db_work)


@router.post("/fills", response_model=PaperSnapshotResponse)
async def fill(request: Request, account: str):
    body = await body_for(request, "模拟成交设置")
    def _fw_db_work():
        client = local_client(request, account, "模拟盘")
        try:
            return request.app.state.paper.fill(client, account, body, request.app.state.market)
        except ValueError as exc:
            raise HTTPException(422, str(exc)) from exc
    return await run_in_threadpool(_fw_db_work)


@router.delete("/account", response_model=OkResponse)
async def remove_account(request: Request, account: str):
    await body_for(request, "账户设置")
    def _fw_db_work():
        client = local_client(request, account, "账户")
        db = request.app.state.paper.db
        with db:
            db.execute("BEGIN IMMEDIATE")
            if client.startswith("user:"):
                if user_account_count(db, client[5:]) <= 1:
                    raise HTTPException(409, "请至少保留一个证券账户")
                delete_brokerage_account(db, account, client[5:])
            delete_tracking_tasks(db, client, account)
            db.execute("DELETE FROM paper_wallets WHERE client=? AND account=?", (client, account))
            request.app.state.station_history.delete_account(client, account)
            request.app.state.portfolio_runs.delete_account(client, account)
            request.app.state.paper_strategies.delete_account(client, account)
        return {"ok": True}
    return await run_in_threadpool(_fw_db_work)
