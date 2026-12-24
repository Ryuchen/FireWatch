"""Account-wide controls for paper strategies, stored alongside their order journal."""

import hashlib
import json
from uuid import UUID

from fastapi import HTTPException

import firewatch_paper_orders as journal


PAGE = 20
EVENT_FIELDS = "seq,action,at,reason,orders,plans"


def initialize(db):
    db.executescript("""
        CREATE TABLE IF NOT EXISTS paper_strategy_control_events (
            seq INTEGER PRIMARY KEY AUTOINCREMENT, client TEXT NOT NULL, account TEXT NOT NULL,
            request TEXT NOT NULL, action TEXT NOT NULL, at TEXT NOT NULL, reason TEXT NOT NULL,
            orders INTEGER NOT NULL, plans INTEGER NOT NULL, UNIQUE(client,account,request)
        );
        CREATE INDEX IF NOT EXISTS paper_control_history ON paper_strategy_control_events(client,account,seq);
    """)


def paused_by(db, client, account):
    row = db.execute("""SELECT seq,action FROM paper_strategy_control_events WHERE client=? AND account=?
        AND action IN ('pause','resume') ORDER BY seq DESC LIMIT 1""", (client, account)).fetchone()
    return row["seq"] if row and row["action"] == "pause" else None


def delete_control_events(db, client, account):
    return db.execute("DELETE FROM paper_strategy_control_events WHERE client=? AND account=?", (client, account))


def pending_plans(db, client, account, at):
    from firewatch_paper_plans import pending_plans_for_account
    plans = []
    rows = pending_plans_for_account(db, client, account, str(at.date()))
    for row in rows:
        if at >= journal.deadline(row["execution_day"]):
            continue
        payload = json.loads(row["payload"])
        pending, _ = journal.reviewed_orders(db, row["id"], payload["orders"])
        if pending:
            plans.append((row["id"], payload, pending))
    return plans


def pending_key(plans):
    # Confirm exactly the orders and plan revisions shown to the operator.
    snapshot = [(plan, payload.get("revision", 0), [order["id"] for order in orders])
                for plan, payload, orders in plans]
    return hashlib.sha256(json.dumps(snapshot, separators=(",", ":")).encode()).hexdigest()


def last_revision(db, client, account):
    return db.execute("SELECT COALESCE(MAX(seq),0) FROM paper_strategy_control_events WHERE client=? AND account=?",
                      (client, account)).fetchone()[0]


def status(db, client, account, at, before=None):
    if before is not None and not 0 < before <= 2**63 - 1:
        raise HTTPException(422, "操作记录游标无效")
    with db:
        db.execute("BEGIN")
        plans = pending_plans(db, client, account, at)
        rows = db.execute(f"""SELECT {EVENT_FIELDS} FROM paper_strategy_control_events WHERE client=? AND account=?
            AND (? IS NULL OR seq<?) ORDER BY seq DESC LIMIT ?""", (client, account, before, before, PAGE + 1)).fetchall()
        return {"paused_by": paused_by(db, client, account), "revision": last_revision(db, client, account),
                "pending_key": pending_key(plans), "plans": len(plans), "orders": sum(len(orders) for _, _, orders in plans),
                "events": [dict(row) for row in rows[:PAGE]], "next_before": rows[PAGE - 1]["seq"] if len(rows) > PAGE else None}


def apply_control(db, client, account, body, clock):
    action, request, reason = body.get("action"), body.get("request_id"), body.get("reason", "")
    try:
        if not isinstance(request, str) or str(UUID(request, version=4)) != request:
            raise ValueError()
    except ValueError:
        raise HTTPException(422, "账户操作标识无效") from None
    if action not in ("pause", "resume", "cancel_pending") or type(body.get("revision")) is not int:
        raise HTTPException(422, "请选择账户操作并核对当前状态")
    if not isinstance(reason, str) or len(reason.strip()) > 160:
        raise HTTPException(422, "操作备注最多 160 个字符")
    reason = reason.strip()
    with db:
        db.execute("BEGIN IMMEDIATE")
        existing = db.execute(f"SELECT {EVENT_FIELDS} FROM paper_strategy_control_events WHERE client=? AND account=? AND request=?",
                              (client, account, request)).fetchone()
        if existing:
            if (existing["action"], existing["reason"]) != (action, reason):
                raise HTTPException(409, "操作标识已用于其他指令")
            return dict(existing)
        if body["revision"] != last_revision(db, client, account):
            raise HTTPException(409, "账户风控已更新，请重新核对")
        at = clock()
        plans = pending_plans(db, client, account, at)
        if action == "cancel_pending":
            if not plans or body.get("pending_key") != pending_key(plans):
                raise HTTPException(409, "待执行委托已变化，请重新核对后撤单")
            order_count = sum(len(orders) for _, _, orders in plans)
        else:
            if bool(paused_by(db, client, account)) == (action == "pause"):
                raise HTTPException(409, "开仓状态已变更，请刷新")
            # A preview approved under a different entry policy cannot silently execute.
            plans = [(plan, payload, orders) for plan, payload, orders in plans if any(o["side"] == "buy" for o in orders)]
            order_count = sum(o["side"] == "buy" for _, _, orders in plans for o in orders)
        stamp = at.isoformat()
        seq = db.execute("""INSERT INTO paper_strategy_control_events(client,account,request,action,at,reason,orders,plans)
            VALUES(?,?,?,?,?,?,?,?)""", (client, account, request, action, stamp, reason, order_count, len(plans))).lastrowid
        for plan, payload, orders in plans:
            if action == "cancel_pending":
                for order in orders:
                    journal.cancel_instruction(db, plan, order, stamp, reason or "账户批量撤单", control_id=seq)
            journal.revise_plan(db, plan, payload)
        return {"seq": seq, "action": action, "at": stamp, "reason": reason, "orders": order_count, "plans": len(plans)}
