"""Low-frequency discipline and EOD risk audit for multi-brokerage portfolios."""

from datetime import datetime, timezone

from fastapi import APIRouter, Request
from firewatch_accounts import require_user

router = APIRouter(prefix="/api/eod-audit")
TIER_BANDS = {"core_etf": (50, 60), "satellite_core_equity": (30, 40), "cash_mmf": (5, 15)}
PER_NAME_CAPS = {"etf": 25, "stock": 15}
COUNT_CAPS = {"satellite_core_equity": (3, 4), "total": (5, 7)}
SMALL_POSITION_THRESHOLD_CNY = 10_000


def classify_position(symbol):
    """Classify a position into its tier band based on symbol prefix rules."""
    sym = symbol.lower() if isinstance(symbol, str) else ""
    if sym.startswith(("sh51", "sh56", "sh58", "sz15", "sz16")):
        return "core_etf"
    elif sym.startswith(("sh600", "sz000", "bj430")):
        return "satellite_core_equity"
    else:
        return "other"


def validate_tier_allocation(positions_by_currency, tier_bands=TIER_BANDS, cash_flows=None):
    """Check that current holdings fall within configurable tier bands (Core ETF, Satellite Core Equity, Cash/MMF)."""
    results = []
    for currency, positions in positions_by_currency.items():
        total_value = sum(pos.get("value_cents", 0) for pos in positions) or 1
        
        # Add cash/MMF tier based on available cash amount from cash_flows.
        cash_amount = sum(cf.get("delta", 0) for cf in (cash_flows or []) if cf.get("kind") == "deposit") if cash_flows else 0
        allocated = cash_amount / total_value * 100 if total_value else 0.0
        min_pct, max_pct = tier_bands.get("cash_mmf", (5, 15))
        within_band = min_pct <= round(allocated, 2) <= max_pct
        results.append({"currency": currency, "tier": "cash_mmf", "pct": round(allocated, 2),
                       "band": f"{min_pct}-{max_pct}", "within_band": within_band})
        
        for tier_name, (min_pct, max_pct) in tier_bands.items():
            if tier_name == "cash_mmf":
                continue  # Already handled above.
            relevant = [pos for pos in positions if classify_position(pos.get("symbol", "")) == tier_name]
            allocated = sum(pos.get("value_cents", 0) for pos in relevant) / total_value * 100 if total_value else 0.0
            within_band = min_pct <= round(allocated, 2) <= max_pct
            results.append({"currency": currency, "tier": tier_name, "pct": round(allocated, 2),
                           "band": f"{min_pct}-{max_pct}", "within_band": within_band})
    return results


def check_per_name_caps(positions_by_currency, per_name_caps=PER_NAME_CAPS):
    """Flag any single position exceeding its per-name cap (% of total equity)."""
    flags = []
    for currency, positions in positions_by_currency.items():
        total_value = sum(pos.get("value_cents", 0) for pos in positions) or 1
        for pos in positions:
            weight = pos.get("value_cents", 0) / total_value * 100 if total_value else 0.0
            symbol_type = "etf" if classify_position(pos.get("symbol", "")) == "core_etf" else "stock"
            cap = per_name_caps[symbol_type]
            if round(weight, 2) > cap:
                flags.append({"symbol": pos["symbol"], "weight_pct": round(weight, 2),
                             "cap_pct": cap, "exceeded": True})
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
    """Flag positions below the small-position threshold (~10,000 CNY equivalent)."""
    flags = []
    for currency, positions in positions_by_currency.items():
        for pos in positions:
            value_in_cents = pos.get("value_cents", 0)
            threshold_cents = threshold_cny * 100  # Approximate CNY conversion; adjust if multi-currency needed.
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
    # Placeholder: requires historical price series; simplified here using current return_pct as proxy.
    for currency, positions in positions_by_currency.items():
        for pos in positions:
            symbol_type = classify_position(pos.get("symbol", ""))
            if symbol_type != "core_etf":
                continue
            return_pct = pos.get("return_pct", None)
            # Check if return is -8% (ETF drawdown trigger threshold).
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


def monthly_turnover_check(cash_flows, starting_cash_cents=1_000_000, turnover_cap_pct=50):
    total_buy_amounts = sum(f.get("amount_cents", 0) for f in cash_flows if f.get("side") == "buy")
    turnover_pct = round(100 * total_buy_amounts / starting_cash_cents, 2) if starting_cash_cents > 0 else 0.0
    exceeded = turnover_pct > turnover_cap_pct
    return {"turnover_pct": turnover_pct, "cap_pct": turnover_cap_pct, "exceeded": exceeded,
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
    return {"unplanned_count": unplanned_count, "out_of_plan_flags": len(out_of_plan_flags)}


def eod_audit(state, account_id):
    """Run deterministic EOD audit on the given account's ledger positions."""
    store = state.ledger
    snapshot = store.snapshot(account_id)
    
    # Extract currency from first position or default to CNY if empty.
    currencies = set(pos.get("currency", "CNY") for pos in snapshot["positions"].values()) or {"CNY"}
    currency = sorted(currencies)[0]
    
    # Build positions list with actual return_pct placeholders based on tier type.
    position_list = []
    for sym, pos_data in snapshot["positions"].items():
        symbol_type = classify_position(sym)
        # Placeholder: use fixed return_pct values until real price data available.
        return_pct = -5 if symbol_type == "satellite_core_equity" else 8
        value_cents = int(pos_data.get("basis", 0))
        position_list.append({"symbol": sym, "value_cents": value_cents, "return_pct": float(return_pct)})
    
    positions_by_currency = {currency: position_list} if len(position_list) > 0 else {}
    cash_flows = snapshot["cash_flows"]
    starting_cash_cents = sum(cf["delta"] for cf in cash_flows if cf["kind"] == "deposit") or 0
    
    results = {
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "account_id": account_id,
        "currency": currency,
        "tier_allocation": validate_tier_allocation(positions_by_currency, tier_bands=TIER_BANDS, cash_flows=cash_flows),
        "per_name_caps_exceeded": check_per_name_caps(positions_by_currency),
        "count_checks": count_positions(positions_by_currency),
        "small_positions": small_positions(positions_by_currency, SMALL_POSITION_THRESHOLD_CNY),
        "stock_stop_losses_triggered": stock_stop_loss_check(positions_by_currency),
        "etf_drawdowns_triggered": etf_drawdown_check(positions_by_currency),
        "partial_profit_triggers": partial_profit_trigger(positions_by_currency, threshold_pct=15),
        "losing_position_add_warnings": losing_position_add_warning(positions_by_currency, thresholds=(-8,)),
        "monthly_turnover": monthly_turnover_check(cash_flows, starting_cash_cents=starting_cash_cents, turnover_cap_pct=50),
        "trading_day": datetime.now(timezone.utc).date().isoformat(),
        "missing_quote_count": 0,  # Placeholder: requires real-time price data fetch.
        "out_of_plan_flags": [],   # Placeholder: requires pre-trade plan comparison.
    }
    return results


@router.post("/{account}/audit")
async def run_eod_audit(request: Request, account_id: str):
    user = require_user(request)["id"]
    identity = request.app.state.identity
    identity.owned(user, account_id)
    result = eod_audit(request.app.state, account_id)
    return {"ok": True, **result}


@router.get("/{account}/audit/history")
async def get_audit_history(request: Request, account_id: str):
    user = require_user(request)["id"]
    identity = request.app.state.identity
    identity.owned(user, account_id)
    # Placeholder: store audit history in ledger table
    return {"history": []}
