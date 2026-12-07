"""Reconcile a paper strategy's execution receipts and mark its positions at the A-share close."""

import json
from collections import defaultdict
from datetime import date, datetime, timedelta
from decimal import Decimal

from firewatch_paper import cents, sold_basis
from firewatch_paper_liquidity import BOOK_IOC
from firewatch_portfolio import checked_prices, first_adjustment_change
from firewatch_sources import CN
from firewatch_station_history import CLOSE


def strategy_receipts(db, strategy, cutoff):
    orders, later = {}, set()
    cancelled = defaultdict(set)
    for row in db.execute("""SELECT e.plan,e.order_id FROM paper_strategy_order_events e JOIN paper_strategy_plans p
            ON p.id=e.plan WHERE p.strategy=? AND p.execution_day<=? AND e.state='cancelled'""", (strategy["id"], cutoff)):
        cancelled[row["plan"]].add(row["order_id"])
    counts = {"filled": 0, "blocked": 0, "cancelled": sum(map(len, cancelled.values())),
              "unconfirmed": 0, "awaiting_close": 0, "fees": 0}
    plans = db.execute("SELECT id,signal_day,execution_day,payload,outcome FROM paper_strategy_plans "
                       "WHERE strategy=? ORDER BY execution_day", (strategy["id"],))
    for plan in plans:
        day = plan["execution_day"]
        if plan["outcome"] is None:
            if day <= cutoff:
                counts["unconfirmed"] += sum(order["id"] not in cancelled[plan["id"]]
                                             for order in json.loads(plan["payload"])["orders"])
            continue
        for order in json.loads(plan["outcome"]):
            if order["state"] in ("filled", "partial"):
                if day > cutoff:
                    later.add(order["fill_id"])
                else:
                    orders[order["fill_id"]] = (order, plan["id"], plan["signal_day"], day)
            elif day <= cutoff and order["state"] in ("blocked", "unfilled"):
                counts[order["state"]] = counts.get(order["state"], 0) + 1
    counts["awaiting_close"] = len(later)
    return orders, later, counts


def apply_sale(position, fill, order, day, plan):
    if not position or position["buy_id"] != order["buy_id"] or not 0 < fill["quantity"] <= position["remaining_quantity"]:
        return False
    if order.get("requested_quantity", fill["quantity"]) != position["remaining_quantity"]:
        return False
    quantity = fill["quantity"]
    removed = sold_basis(position["remaining_cost"], quantity, position["remaining_quantity"])
    if fill["realized"] != fill["amount"] - fill["fee"] - removed:
        return False
    position["remaining_cost"] -= removed
    position["remaining_quantity"] -= quantity
    position["realized"] = position.get("realized", 0) + fill["realized"]
    position["sales"].append({"date": day, "fill_id": fill["id"], "plan": plan, "quantity": quantity,
                              "price": fill["price"], "amount": fill["amount"], "fee": fill["fee"],
                              "basis": removed, "realized": fill["realized"]})
    if not position["remaining_quantity"]:
        position.update(state="closed", ended=day, sell_id=fill["id"], sell_plan=plan, sell_price=fill["price"],
                        sell_fee=sum(row["fee"] for row in position["sales"]))
    return True


def reconcile(db, strategy, calendar, cutoff):
    orders, later, counts = strategy_receipts(db, strategy, cutoff)
    holdings, rounds, issues = {}, [], []
    if not orders:
        return rounds, counts, issues
    ledger = db.execute("""SELECT id,request,anchor,symbol,side,quantity,price,amount,fee,realized,filled_at
        FROM paper_fills WHERE client=? AND account=? AND currency='CNY' AND id>=? ORDER BY id""",
                        (strategy["client"], strategy["account"], min(orders)))
    for fill in ledger:
        fill_id, symbol = fill["id"], fill["symbol"]
        if fill_id in later:
            continue
        receipt = orders.pop(fill_id, None)
        if receipt:
            order, plan, signal_day, day = receipt
            matches = (fill["request"] == order["id"] and fill["anchor"] == f"strategy:{strategy['id']}:{plan}"
                       and all(fill[key] == order[key] for key in ("symbol", "side", "price", "quantity", "fee")))
            if order.get("matching") == BOOK_IOC:
                remaining = order.get("remaining_quantity")
                matches = (matches and type(remaining) is int and remaining >= 0
                           and order.get("requested_quantity") == fill["quantity"] + remaining
                           and (order["state"] == "partial") == (remaining > 0))
            elif order["state"] == "partial":
                matches = False
            if not matches:
                issues.append({"day": day, "plan": plan, "symbol": order["symbol"], "reason": "成交回执与账户台账不符"})
                receipt = None
        position = holdings.get(symbol)
        if receipt:
            counts["filled"] += 1
            if order["state"] == "partial":
                counts["partial"] = counts.get("partial", 0) + 1
            counts["fees"] += fill["fee"]
            if fill["side"] == "sell":
                if apply_sale(position, fill, order, day, plan):
                    if position["state"] == "closed":
                        del holdings[symbol]
                    continue
                issues.append({"day": day, "plan": plan, "symbol": symbol, "reason": "卖出成本或数量无法对应策略买入"})
        if position:
            # Any intervening account fill ends exclusive ownership of the original lot.
            if receipt:
                handoff = day
            else:
                stamp = datetime.fromisoformat(fill["filled_at"]).astimezone(CN)
                if stamp > datetime.combine(date.fromisoformat(cutoff), CLOSE, CN):
                    continue
                next_close = calendar.upcoming(stamp, CLOSE, inclusive=True)
                handoff = str(next_close.date()) if next_close else position["opened"]
            position.update(state="intervened", ended=max(handoff, position["opened"]), other_fill=fill_id)
            del holdings[symbol]
        if receipt and fill["side"] == "buy":
            position = {"symbol": symbol, "state": "open", "buy_id": fill_id, "buy_plan": plan, "opened": day,
                        "signal_day": signal_day, "quantity": fill["quantity"], "buy_price": fill["price"],
                        "buy_fee": fill["fee"], "cost": fill["amount"] + fill["fee"], "reference": order["reference"],
                        "remaining_quantity": fill["quantity"], "remaining_cost": fill["amount"] + fill["fee"], "sales": []}
            holdings[symbol] = position
            rounds.append(position)
    for order, plan, _, day in orders.values():
        issues.append({"day": day, "plan": plan, "symbol": order["symbol"], "reason": "账户台账缺少策略成交回执"})
    return rounds, counts, issues


def daily_prices(warehouse, rounds, cutoff):
    spans = {}
    for position in rounds:
        symbol = position["symbol"]
        first, last = position["signal_day"], position.get("ended", cutoff)
        if symbol in spans:
            start, end = spans[symbol]
            first, last = min(first, start), max(last, end)
        spans[symbol] = first, last
    prices = {}
    for symbol, (first, last) in spans.items():
        series = {}
        for basis in ("raw", "qfq"):
            bars = warehouse.rows(symbol, basis, first, last, provider="tencent") if warehouse else []
            series[basis] = {}
            for bar in bars:
                try:
                    checked_prices(bar, bar["time"], raw=basis == "raw")
                except ValueError:
                    continue
                series[basis][bar["time"]] = Decimal(str(bar["close"]))
        prices[symbol] = series
    return prices


def closing_value(position, series, day, quantity):
    raw, adjusted = series["raw"], series["qfq"]
    signal_day = position["signal_day"]
    if day not in raw:
        return None, "缺当日收盘价"
    if signal_day not in raw or signal_day not in adjusted or day not in adjusted:
        return None, "缺复权核对数据"
    if abs(raw[signal_day] - Decimal(str(position["reference"]))) >= Decimal("0.011"):
        return None, "信号日收盘价待核对"
    if position.get("adjustment_change_day") and day >= position["adjustment_change_day"]:
        return None, "公司行动待核对"
    return cents(raw[day] * quantity), None


def performance_report(db, strategy, warehouse, calendar, last_session):
    cutoff = str(last_session)
    rounds, counts, issues = reconcile(db, strategy, calendar, cutoff)
    prices = daily_prices(warehouse, rounds, cutoff)
    entries, sales, handoffs = defaultdict(list), defaultdict(list), defaultdict(list)
    for position in rounds:
        series = prices[position["symbol"]]
        changed = first_adjustment_change(series["raw"], series["qfq"], position["signal_day"],
                                          position["opened"], position.get("ended", cutoff))
        if changed:
            position["adjustment_change_day"] = changed
        entries[position["opened"]].append(position)
        for sale in position["sales"]:
            sales[sale["date"]].append((position["buy_id"], sale))
        if position["state"] == "intervened":
            handoffs[position["ended"]].append(position)

    daily, active = [], {}
    realized = peak = max_drop = complete = 0
    peak_day = trough = drawdown_start = None
    unresolved_since = min((item["day"] for item in issues), default=None)
    first = min([cutoff, *entries, *(item["day"] for item in issues)])
    day = date.fromisoformat(first)
    intervened = False
    missing_years = set()
    while (rounds or issues) and day <= last_session:
        if day.year not in calendar.years:
            missing_years.add(day.year)
        stamp = str(day)
        for position in entries[stamp]:
            active[position["buy_id"]] = position, position["quantity"], position["cost"]
        for buy_id, sale in sales[stamp]:
            position, quantity, basis = active[buy_id]
            remaining = quantity - sale["quantity"]
            if remaining:
                active[buy_id] = position, remaining, basis - sale["basis"]
            else:
                del active[buy_id]
            realized += sale["realized"]
        for position in handoffs[stamp]:
            active.pop(position["buy_id"], None)
            intervened = True
        if calendar.is_open(day):
            floating = marked = 0
            for position, quantity, basis in active.values():
                value, reason = closing_value(position, prices[position["symbol"]], stamp, quantity)
                if value is not None:
                    marked += 1
                    floating += value - basis
                if stamp == cutoff:
                    position.update(market_value=value, mark_reason=reason,
                                    unrealized=value - basis if value is not None else None)
            unrealized = floating if marked == len(active) else None
            pnl = realized + floating if unrealized is not None and not intervened and not (
                unresolved_since and stamp >= unresolved_since) else None
            if pnl is not None:
                complete += 1
                if pnl >= peak:
                    peak, peak_day = pnl, stamp
                if peak - pnl > max_drop:
                    max_drop, drawdown_start, trough = peak - pnl, peak_day, stamp
            daily.append({"date": stamp, "realized": realized, "unrealized": unrealized, "pnl": pnl,
                          "open": len(active), "marked": marked})
        day += timedelta(days=1)
    last = daily[-1] if daily else {"realized": 0, "unrealized": 0, "pnl": None, "open": 0, "marked": 0}
    valid_curve = bool(daily) and complete == len(daily) and not missing_years
    return {"as_of": cutoff, "counts": counts, "rounds": list(reversed(rounds)), "daily": daily,
            "summary": {**last, "closed": sum(p["state"] == "closed" for p in rounds),
                        "intervened": sum(p["state"] == "intervened" for p in rounds),
                        "complete_days": complete, "drawdown": max_drop if valid_curve else None,
                        "peak_day": drawdown_start if valid_curve else None, "trough_day": trough if valid_curve else None},
            "issues": issues, "missing_calendar_years": sorted(missing_years)}
