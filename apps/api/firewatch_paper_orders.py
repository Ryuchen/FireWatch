"""Account-scoped history of strategy orders. Each plan change and receipt is recorded in its owner's transaction."""

import json
from datetime import datetime, time, timedelta

from fastapi import HTTPException

from firewatch_sources import CN, normalize


EXECUTION_END = time(9, 45)
PAGE = 30
STATES = ("pending", "withdrawn", "cancelled", "filled", "partial", "unfilled", "blocked", "expired")
SORT = {"day": "execution_day", "symbol": "substr(symbol,3) COLLATE NOCASE", "side": "side", "state": "display_state"}
RECEIPT_FIELDS = ("quantity", "price", "fee", "fill_id", "blocked_reason", "quote_as_of", "matching", "limit_price",
                  "book", "requested_quantity", "remaining_quantity", "remainder_reason", "control_id")


def append_event(db, plan, order, state, at):
    db.execute("""INSERT INTO paper_strategy_order_events(plan,order_id,symbol,side,state,at,data)
                  VALUES(?,?,?,?,?,?,?)""",
               (plan, order["id"], order["symbol"], order["side"], state, at, json.dumps(order, ensure_ascii=False)))


def cancel_instruction(db, plan, order, stamp, reason, *, control_id=None):
    cancelled = {**order, "state": "cancelled", "cancelled_at": stamp, "cancel_reason": reason}
    if control_id is not None:
        cancelled["control_id"] = control_id
    append_event(db, plan, cancelled, "cancelled", stamp)


def revise_plan(db, plan, payload):
    from firewatch_paper_plans import update_plan_payload
    payload["revision"] = payload.get("revision", 0) + 1
    update_plan_payload(db, plan, json.dumps(payload, ensure_ascii=False))


def latest_event(db, plan_id, order_id):
    return db.execute("""SELECT state,data FROM paper_strategy_order_events
        WHERE plan=? AND order_id=? ORDER BY seq DESC LIMIT 1""", (plan_id, order_id)).fetchone()




def cancelled_order_ids(db, plan_ids):
    if not plan_ids:
        return []
    placeholders = ",".join("?" for _ in plan_ids)
    return db.execute(f"SELECT plan,order_id FROM paper_strategy_order_events WHERE plan IN ({placeholders}) "
                      "AND state='cancelled'", tuple(plan_ids))




def record_receipts(db, plan, outcomes, at):
    for row in outcomes:
        if row["state"] in ("filled", "partial", "unfilled", "blocked"):
            data = {key: row[key] for key in ("id", "symbol", "side", *RECEIPT_FIELDS) if key in row}
            append_event(db, plan, data, row["state"], at)


def initialize(db):
    db.executescript("""
        CREATE TABLE IF NOT EXISTS paper_strategy_order_events (
            seq INTEGER PRIMARY KEY, plan TEXT NOT NULL REFERENCES paper_strategy_plans ON DELETE CASCADE,
            order_id TEXT NOT NULL, symbol TEXT NOT NULL, side TEXT NOT NULL, state TEXT NOT NULL, at TEXT, data TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS paper_order_timeline ON paper_strategy_order_events(plan,order_id,seq);
        CREATE UNIQUE INDEX IF NOT EXISTS paper_order_cancel_once ON paper_strategy_order_events(plan,order_id)
            WHERE state='cancelled';
    """)
    # Older plans have original instructions and final receipts, but no timestamp for their creation.
    from firewatch_paper_plans import legacy_plans_with_orders
    with db:
        db.execute("BEGIN IMMEDIATE")
        legacy = legacy_plans_with_orders(db)
        for row in legacy:
            if db.execute("SELECT 1 FROM paper_strategy_order_events WHERE plan=? LIMIT 1", (row["id"],)).fetchone():
                continue
            for order in json.loads(row["payload"])["orders"]:
                append_event(db, row["id"], order, "pending", None)
            if row["outcome"] is not None:
                record_receipts(db, row["id"], json.loads(row["outcome"]), row["executed_at"])


def latest_by_stock(db, plan):
    rows = db.execute("""SELECT * FROM paper_strategy_order_events e WHERE e.plan=?
        AND NOT EXISTS (SELECT 1 FROM paper_strategy_order_events n
            WHERE n.plan=e.plan AND n.order_id=e.order_id AND n.seq>e.seq)""", (plan,))
    return {(r["side"], r["symbol"]): r for r in rows}


def record_instructions(db, plan, orders, at, previous):
    present = {row["id"] for row in orders}
    for order in orders:
        prior = previous.get((order["side"], order["symbol"]))
        if prior is None or prior["state"] == "withdrawn" or (
                prior["state"] == "pending" and json.loads(prior["data"]) != order):
            append_event(db, plan, order, "pending", at)
    for row in previous.values():
        if row["state"] == "pending" and row["order_id"] not in present:
            append_event(db, plan, json.loads(row["data"]), "withdrawn", at)


def reviewed_orders(db, plan, instructions):
    rows = db.execute("SELECT data FROM paper_strategy_order_events WHERE plan=? AND state='cancelled' ORDER BY seq", (plan,))
    cancelled = [json.loads(row["data"]) for row in rows]
    ids = {row["id"] for row in cancelled}
    return [order for order in instructions if order["id"] not in ids], cancelled


def deadline(day):
    return datetime.combine(datetime.fromisoformat(day).date(), EXECUTION_END, CN)


def trail(db, plan, order_id, at):
    events = [{"state": row["state"], "at": row["at"], "order": json.loads(row["data"])} for row in db.execute(
        "SELECT state,at,data FROM paper_strategy_order_events WHERE plan=? AND order_id=? ORDER BY seq", (plan["id"], order_id))]
    if not events:
        raise HTTPException(404, "找不到该计划的委托")
    end = deadline(plan["execution_day"])
    if events[-1]["state"] == "pending" and at >= end:
        events.append({"state": "expired", "at": end.isoformat(), "order": events[-1]["order"]})
    return {"id": order_id, "plan": plan["id"], "signal_day": plan["signal_day"], "execution_day": plan["execution_day"],
            "symbol": events[0]["order"]["symbol"], "side": events[0]["order"]["side"], "events": events}


def order_page(db, strategy, at, state, ticker, offset, sort, direction, through, as_of):
    if (state and state not in STATES or sort not in SORT or direction not in ("asc", "desc")
            or not 0 <= offset < 2**63 or (through is None) != (as_of is None)
            or through is not None and not 0 <= through < 2**63):
        raise HTTPException(422, "委托筛选或排序条件无效")
    try:
        symbol = normalize(ticker) if ticker else None
        clock = datetime.fromisoformat(as_of) if as_of else at
        if clock.tzinfo is None or clock > at:
            raise ValueError()
        clock = clock.astimezone(CN)
        last_expired = clock.date() if clock.time() >= EXECUTION_END else clock.date() - timedelta(days=1)
    except (ValueError, OverflowError):
        raise HTTPException(422, "股票代码或列表快照时间无效") from None
    with db:
        db.execute("BEGIN")
        if through is None:
            through = db.execute("""SELECT COALESCE(MAX(e.seq),0) FROM paper_strategy_plans p
                JOIN paper_strategy_order_events e ON e.plan=p.id WHERE p.strategy=?""", (strategy,)).fetchone()[0]
        # Pin both the event cursor and the expiry clock for stable page boundaries.
        filters = ["p.strategy=?", "e.seq<=?", """NOT EXISTS (SELECT 1 FROM paper_strategy_order_events n
            WHERE n.plan=e.plan AND n.order_id=e.order_id AND n.seq>e.seq AND n.seq<=?)"""]
        args = [str(last_expired), strategy, through, through]
        if symbol:
            filters.append("e.symbol=?")
            args.append(symbol)
        query = """SELECT e.*,p.execution_day,p.signal_day,CASE WHEN e.state='pending' AND p.execution_day<=?
            THEN 'expired' ELSE e.state END AS display_state FROM paper_strategy_order_events e
            JOIN paper_strategy_plans p ON p.id=e.plan WHERE """ + " AND ".join(filters)
        query = "SELECT * FROM (" + query + ")"
        if state:
            query += " WHERE display_state=?"
            args.append(state)
        query += f" ORDER BY {SORT[sort]} {direction}, execution_day DESC, seq DESC LIMIT ? OFFSET ?"
        rows = db.execute(query, (*args, PAGE + 1, offset)).fetchall()
    items = []
    for row in rows[:PAGE]:
        data = json.loads(row["data"])
        items.append({"id": row["order_id"], "plan": row["plan"], "day": row["execution_day"], "symbol": row["symbol"],
                      "side": row["side"], "state": row["display_state"], "fill_id": data.get("fill_id"),
                      "reason": data.get("blocked_reason") or data.get("cancel_reason") or data.get("remainder_reason")})
    return {"items": items, "more": len(rows) > PAGE, "offset": offset, "page_size": PAGE,
            "through": through, "as_of": clock.isoformat()}
