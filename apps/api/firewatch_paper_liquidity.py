"""Immediate-or-cancel matching against one observed Tencent top-of-book quote."""

from datetime import datetime, timezone
from decimal import Decimal
from math import isfinite

BOOK_IOC = "book_ioc"


def matching_mode(value):
    if value not in ("open", BOOK_IOC):
        raise ValueError("请选择有效的模拟撮合方式")
    return value


def opposite_level(quote, side):
    key = "ask" if side == "buy" else "bid"
    levels = quote.get(key)
    level = levels[0] if isinstance(levels, list) and levels else None
    label = "卖一" if side == "buy" else "买一"
    if not isinstance(level, dict):
        raise ValueError(label + "缺少可核对的盘口价量")
    price, size = level.get("price"), level.get("size")
    if (type(price) not in (int, float) or not 0 < price <= 10**12 or not isfinite(price)
            or type(size) not in (int, float) or not 0 <= size <= 10**14 or int(size) != size):
        raise ValueError(label + "价格或挂单股数无效")
    return Decimal(str(price)), int(size)


def crosses_limit(price, limit, side):
    return price <= limit if side == "buy" else price >= limit


def match_book(db, client, account, day, order, quote, target, lot, booked):
    side, symbol = order["side"], order["symbol"]
    price, shares = opposite_level(quote, side)
    limit = Decimal(str(quote["open"]))
    stamp = datetime.fromisoformat(quote["as_of"]).astimezone(timezone.utc).isoformat()
    key = symbol, side, stamp
    if key not in booked:
        # Two strategies using one paper wallet cannot reuse the same observed side and timestamp.
        from firewatch_paper_orders import order_events_for_plans
        from firewatch_paper_plans import plan_ids_for_account_day
        plan_ids = plan_ids_for_account_day(db, client, account, day)
        events = list(order_events_for_plans(db, plan_ids, day, symbol, side))
        matching = [e for e in events if e["snapshot_at"] == stamp]
        used = sum(int(e["quantity"] or 0) for e in matching)
        latest = max((e["snapshot_at"] for e in events), default=None)
        if latest and stamp < latest:
            raise ValueError("盘口快照早于该账户已确认的报价")
        booked[key] = used
    available = max(0, shares - booked[key])
    quantity = min(available, target)
    if side == "buy" or quantity < target:
        quantity = quantity // lot * lot
    reason = None
    if not crosses_limit(price, limit, side):
        quantity, reason = 0, "对手一档报价超出开盘限价"
    elif quantity < target:
        reason = "对手一档剩余数量不足"
    book = {"side": "ask" if side == "buy" else "bid", "snapshot_at": stamp, "price": format(price, "f"),
            "shares": shares, "used_shares": booked[key], "available_shares": available}
    evidence = {"matching": BOOK_IOC, "limit_price": format(limit, "f"), "book": book,
                "requested_quantity": target, "remaining_quantity": target - quantity}
    if reason:
        evidence["remainder_reason"] = reason
    return price, quantity, evidence, key
