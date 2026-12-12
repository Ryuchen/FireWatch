"""Low-frequency discipline and EOD risk audit for multi-brokerage portfolios."""

import asyncio
import json
import math
from datetime import datetime, timedelta, timezone
from decimal import Decimal

import httpx

from fastapi import APIRouter, Request
from firewatch_accounts import require_user
from firewatch_chat import closing_time
from firewatch_ledger import is_etf
from firewatch_paper import cents
from firewatch_paper_orders import reviewed_orders
from firewatch_sources import CN, cnkey, exchange_timezone
from firewatch_warehouse import last_completed_session

router = APIRouter(prefix="/api/eod-audit")
TIER_BANDS = {"core_etf": (50, 60), "satellite_core_equity": (30, 40), "cash_mmf": (5, 15)}
PER_NAME_CAPS = {"etf": 25, "stock": 15}
COUNT_CAPS = {"satellite_core_equity": (3, 4), "total": (5, 7)}
SMALL_POSITION_THRESHOLD_CNY = 10_000


def classify_position(symbol):
    """Classify a position into its tier band based on symbol prefix rules."""
    sym = symbol.lower() if isinstance(symbol, str) else ""
    if is_etf(sym):
        return "core_etf"
    return "satellite_core_equity" if cnkey(sym) else "other"


def validate_tier_allocation(positions_by_currency, tier_bands=TIER_BANDS, cash=None):
    """Use net cash and marked holdings in each currency, never gross deposits."""
    results = []
    for currency, positions in positions_by_currency.items():
        balance = (cash or {}).get(currency, 0)
        total = sum(pos["value_cents"] for pos in positions) + balance
        if total <= 0:
            continue
        for tier, (low, high) in tier_bands.items():
            value = balance if tier == "cash_mmf" else sum(
                pos["value_cents"] for pos in positions if classify_position(pos["symbol"]) == tier)
            pct = round(value * 100 / total, 2)
            results.append({"currency": currency, "tier": tier, "pct": pct,
                            "band": f"{low}-{high}", "within_band": low <= pct <= high})
    return results


def check_per_name_caps(positions_by_currency, per_name_caps=PER_NAME_CAPS, cash=None):
    flags = []
    for currency, positions in positions_by_currency.items():
        total = sum(pos["value_cents"] for pos in positions) + (cash or {}).get(currency, 0)
        if total <= 0:
            continue
        for pos in positions:
            weight = round(pos["value_cents"] * 100 / total, 2)
            cap = per_name_caps["etf" if is_etf(pos["symbol"]) else "stock"]
            if weight > cap:
                flags.append({"symbol": pos["symbol"], "weight_pct": weight, "cap_pct": cap, "exceeded": True})
    return flags


def count_positions(positions_by_currency, count_caps=COUNT_CAPS):
    """Check that satellite core equity names stay within 3-4 and total holdings stay within 5-7."""
    checks = []
    for currency, positions in positions_by_currency.items():
        satellites = [pos for pos in positions if classify_position(pos.get("symbol", "")) == "satellite_core_equity"]
        sat_count = len(satellites)
        min_sat, max_sat = count_caps["satellite_core_equity"]
        if not (min_sat <= sat_count <= max_sat):
            checks.append({"currency": currency, "tier": "satellite_core_equity",
                          "count": sat_count, "bounds": f"{min_sat}-{max_sat}", "ok": False})
        total_count = len(positions)
        min_total, max_total = count_caps["total"]
        if not (min_total <= total_count <= max_total):
            checks.append({"currency": currency, "tier": "total",
                          "count": total_count, "bounds": f"{min_total}-{max_total}", "ok": False})
    return checks


def small_positions(positions_by_currency, threshold_cny=SMALL_POSITION_THRESHOLD_CNY):
    """Apply the CNY threshold only to CNY positions."""
    flags = []
    for currency, positions in positions_by_currency.items():
        for pos in positions:
            value_in_cents = pos.get("value_cents", 0)
            threshold_cents = threshold_cny * 100
            if currency == "CNY" and value_in_cents < threshold_cents:
                flags.append({"symbol": pos["symbol"], "value_cents": value_in_cents,
                             "threshold_cents": threshold_cents, "under_threshold": True})
    return flags


def stock_stop_loss_check(positions_by_currency, thresholds=(-8,)):
    """Check stock positions against hard stop loss rule (-8% or other configured thresholds)."""
    flags = []
    for currency, positions in positions_by_currency.items():
        for pos in positions:
            symbol_type = classify_position(pos.get("symbol", ""))
            if symbol_type != "satellite_core_equity":
                continue
            return_pct = pos.get("return_pct", None)
            if return_pct is not None and round(float(return_pct), 2) <= thresholds[0]:
                flags.append({"symbol": pos["symbol"], "return_pct": round(float(return_pct), 2),
                             "triggered": True, "rule": f"stock_hard_stop_loss({thresholds[0]})"})
    return flags


def etf_drawdown_check(positions_by_currency, thresholds=(-10,)):
    """Check ETF positions against drawdown rule (-10% from recent highs)."""
    flags = []
    for currency, positions in positions_by_currency.items():
        for pos in positions:
            symbol_type = classify_position(pos.get("symbol", ""))
            if symbol_type != "core_etf":
                continue
            return_pct = pos.get("drawdown_pct")
            if return_pct is not None and round(float(return_pct), 2) <= thresholds[0]:
                flags.append({"symbol": pos["symbol"], "return_pct": round(float(return_pct), 2),
                             "triggered": True, "rule": f"etf_drawdown({thresholds[0]})"})
    return flags


def partial_profit_trigger(positions_by_currency, threshold_pct=15):
    """Flag any position that has reached +15% unrealized profit for partial profit-taking review."""
    flags = []
    for currency, positions in positions_by_currency.items():
        for pos in positions:
            return_pct = pos.get("return_pct", None)
            if return_pct is not None and round(float(return_pct), 2) >= threshold_pct:
                flags.append({"symbol": pos["symbol"], "return_pct": round(float(return_pct), 2),
                             "threshold_pct": threshold_pct, "triggered": True})
    return flags


def losing_position_add_warning(positions_by_currency, thresholds=(-8,)):
    """Warn against adding to positions already down below -8% (or other configured thresholds)."""
    warnings = []
    for currency, positions in positions_by_currency.items():
        for pos in positions:
            symbol_type = classify_position(pos.get("symbol", ""))
            if symbol_type != "satellite_core_equity":
                continue
            return_pct = pos.get("return_pct", None)
            if return_pct is not None and round(float(return_pct), 2) <= thresholds[0]:
                warnings.append({"symbol": pos["symbol"], "return_pct": round(float(return_pct), 2),
                                "threshold": thresholds[0], "warn_against_add": True})
    return warnings


def monthly_turnover_check(cash_flows, starting_cash_cents, turnover_cap_pct=50):
    total_buy_amounts = sum(f.get("amount_cents", 0) for f in cash_flows if f.get("side") == "buy")
    turnover_pct = round(100 * total_buy_amounts / starting_cash_cents, 2) if starting_cash_cents > 0 else 0.0
    exceeded = turnover_pct > turnover_cap_pct
    return {"available": starting_cash_cents > 0, "turnover_pct": turnover_pct, "cap_pct": turnover_cap_pct, "exceeded": exceeded,
            "numerator_cents": total_buy_amounts, "denominator_cents": starting_cash_cents}


def intraday_vs_plan_comparison(intraday_buys, saved_post_close_plan):
    """Compare intraday buys against pre-trade saved post-close plan, distinguishing unplanned vs out-of-plan."""
    planned_symbols = set(saved_post_close_plan.get("planned_buys", []))
    unplanned_count = sum(1 for b in intraday_buys if b["symbol"] not in planned_symbols)
    out_of_plan_flags = []
    for buy in intraday_buys:
        expected_price = saved_post_close_plan.get(buy["symbol"], {}).get("price", None)
        actual_price = buy.get("actual_price", None)
        deviation = abs(actual_price - expected_price) / expected_price * 100 if expected_price and actual_price else None
        if deviation and deviation > 5:
            out_of_plan_flags.append({"symbol": buy["symbol"], "expected_price": str(expected_price),
                                     "actual_price": str(actual_price), "deviation_pct": round(deviation, 2)})
    return {"unplanned_count": unplanned_count, "out_of_plan_flags": out_of_plan_flags}


def turnover_by_currency(snapshot, at):
    """Month-to-date purchases over opening cash plus deposits, per ledger currency."""
    first = at.astimezone(CN).replace(day=1, hour=0, minute=0, second=0, microsecond=0)
    results = {}
    for currency in snapshot["totals"]:
        baseline = sum(row["delta"] for row in snapshot["cash_flows"] if row["currency"] == currency
                       and (datetime.fromisoformat(row["created_at"]) < first or row["kind"] == "deposit"))
        buys = []
        for fill in snapshot["fills"]:
            if fill["currency"] != currency:
                continue
            if datetime.fromisoformat(fill["filled_at"]) < first:
                baseline += (-fill["amount"] if fill["side"] == "buy" else fill["amount"]) - fill["fee"]
            elif fill["side"] == "buy":
                buys.append({"side": "buy", "amount_cents": fill["amount"]})
        results[currency] = monthly_turnover_check(buys, baseline)
    return results


def compare_orders(db, user, account, day, fills):
    rows = db.execute("""SELECT p.id,p.payload FROM paper_strategy_plans p
        JOIN paper_strategies s ON s.id=p.strategy WHERE s.client=? AND s.account=? AND p.execution_day=?
        AND p.signal_day < p.execution_day ORDER BY p.id""", ("user:" + user, account, day))
    plan = {"planned_buys": []}
    found = False
    for row in rows:
        payload = json.loads(row["payload"])
        if payload.get("pending_data"):
            continue
        found = True
        orders, _ = reviewed_orders(db, row["id"], payload["orders"])
        for order in orders:
            if order["side"] == "buy":
                plan["planned_buys"].append(order["symbol"])
                plan[order["symbol"]] = {"price": order.get("reference")}
    if not found:
        return {"plan_available": False, "unplanned_count": None, "out_of_plan_flags": []}
    buys = [{"symbol": f["symbol"], "actual_price": float(f["price"])} for f in fills
            if f["side"] == "buy" and datetime.fromisoformat(f["filled_at"]).astimezone(CN).date().isoformat() == day]
    return {"plan_available": True, **intraday_vs_plan_comparison(buys, plan)}


def session_day(state, symbol, at):
    day = last_completed_session(at.astimezone(exchange_timezone(symbol)), closing_time(symbol))
    calendar = state.station_history.calendar
    if cnkey(symbol):
        while day.year in calendar.years and not calendar.is_open(day):
            day -= timedelta(days=1)
    return day


async def closing_bars(state, symbol, at, deadline):
    """Use only the last completed session's raw close and up to 20 daily highs."""
    day = session_day(state, symbol, at)
    stamp = day.isoformat()
    rows = state.warehouse.rows(symbol, "raw", day - timedelta(days=60), day) if state.warehouse else []
    remaining = deadline - asyncio.get_running_loop().time()
    if remaining > 0 and (not rows or rows[-1]["time"] != stamp or (is_etf(symbol) and len(rows) < 20)):
        try:
            async with asyncio.timeout(min(6, remaining)):
                remote, basis, _, _ = await state.market_research.series(symbol, "day", "raw", at)
            if basis == "raw":
                by_day = {row["time"]: row for row in rows}
                by_day.update({row["time"]: row for row in remote if row["time"] <= stamp})
                rows = [by_day[key] for key in sorted(by_day)]
        except (httpx.HTTPError, TimeoutError, ValueError, KeyError, TypeError):
            pass
    if not rows or rows[-1]["time"] != stamp:
        return []
    return rows[-20:]


async def eod_audit(state, account, user):
    at = datetime.now(timezone.utc)
    snapshot = state.ledger.snapshot(account)
    positions = snapshot["positions"]
    cash = {currency: total["cash"] for currency, total in snapshot["totals"].items()}
    grouped = {currency: [] for currency in cash}
    priced = {currency: [] for currency in cash}
    missing, missing_highs, marks = [], [], {}
    # Leave headroom for persistence and the client's 12-second request timeout.
    deadline = asyncio.get_running_loop().time() + 9
    symbols = list(positions)
    for start in range(0, len(symbols), 6):
        batch = symbols[start:start + 6]
        histories = await asyncio.gather(*(closing_bars(state, symbol, at, deadline) for symbol in batch))
        for symbol, rows in zip(batch, histories):
            pos = positions[symbol]
            currency = pos["currency"]
            row = {"symbol": symbol}
            grouped[currency].append(row)
            price = rows[-1].get("close") if rows else None
            if not price or not math.isfinite(price) or price <= 0:
                missing.append(symbol)
                continue
            value = cents(Decimal(str(price)) * pos["quantity"])
            marks[symbol] = {"close": price, "day": rows[-1]["time"], "value_cents": value}
            row["value_cents"] = value
            if pos["basis"] > 0:
                row["return_pct"] = (value - pos["basis"]) * 100 / pos["basis"]
            if is_etf(symbol):
                highs = [r["high"] for r in rows if r.get("high") and math.isfinite(r["high"]) and r["high"] > 0]
                if len(highs) == 20:
                    row["drawdown_pct"] = 100 * (price / max(highs) - 1)
                else:
                    missing_highs.append(symbol)
            priced[currency].append(row)
    complete = {c: rows for c, rows in priced.items() if len(rows) == len(grouped[c])}
    no_equity = [c for c, rows in complete.items() if cash[c] + sum(p["value_cents"] for p in rows) <= 0]
    turnover = turnover_by_currency(snapshot, at)
    primary = "CNY" if "CNY" in cash else next(iter(sorted(cash)), "CNY")
    day = session_day(state, "sh600000", at).isoformat()
    return {
        "generated_at": at.isoformat(timespec="seconds"), "account_id": account, "currency": primary,
        "trading_day": day, "marks": marks, "missing_quote_count": len(missing), "missing_quotes": missing,
        "missing_drawdown_history": missing_highs, "nonpositive_equity": no_equity,
        "tier_allocation": validate_tier_allocation(complete, cash=cash),
        "per_name_caps_exceeded": check_per_name_caps(complete, cash=cash),
        "count_checks": count_positions(grouped), "small_positions": small_positions(priced),
        "stock_stop_losses_triggered": stock_stop_loss_check(priced), "etf_drawdowns_triggered": etf_drawdown_check(priced),
        "partial_profit_triggers": partial_profit_trigger(priced), "losing_position_add_warnings": losing_position_add_warning(priced),
        "monthly_turnover": turnover.get(primary, monthly_turnover_check([], 0)), "turnover_by_currency": turnover,
        **compare_orders(state.ledger.db, user, account, day, snapshot["fills"]),
    }


@router.post("/{account}/audit")
async def run_eod_audit(request: Request, account: str):
    user = require_user(request)["id"]
    state = request.app.state
    state.identity.owned(user, account)
    result = await eod_audit(state, account, user)
    db = state.ledger.db
    with db:
        db.execute("INSERT INTO ledger_audits(account,result) VALUES(?,?)", (account, json.dumps(result, allow_nan=False)))
    return {"ok": True, **result}


@router.get("/{account}/audit/history")
async def get_audit_history(request: Request, account: str, limit: int = 30):
    user = require_user(request)["id"]
    state = request.app.state
    state.identity.owned(user, account)
    rows = state.ledger.db.execute("SELECT result FROM ledger_audits WHERE account=? ORDER BY id DESC LIMIT ?",
                                   (account, max(1, min(limit, 100))))
    return {"history": [json.loads(row["result"]) for row in rows]}
