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
        used, latest = db.execute("""SELECT COALESCE(SUM(CASE WHEN json_extract(e.data,'$.book.snapshot_at')=?
                THEN json_extract(e.data,'$.quantity') ELSE 0 END),0), MAX(json_extract(e.data,'$.book.snapshot_at'))
            FROM paper_strategies s JOIN paper_strategy_plans p ON p.strategy=s.id
            JOIN paper_strategy_order_events e ON e.plan=p.id
            WHERE s.client=? AND s.account=? AND p.execution_day=? AND e.symbol=? AND e.side=?
            AND e.state IN ('partial','filled','unfilled') AND json_extract(e.data,'$.book.snapshot_at') IS NOT NULL""",
                                  (stamp, client, account, day, symbol, side)).fetchone()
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
