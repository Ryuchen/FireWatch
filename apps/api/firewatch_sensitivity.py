"""Single-factor experiments and exact stock attribution on frozen portfolio replays."""

from decimal import Decimal, ROUND_HALF_UP
from math import isfinite

from firewatch_paper import cents
from firewatch_plan import parse_plan
from firewatch_strategy_definitions import INTEGER_LIMITS, execution_rules


VERSION = 1
# One changed factor per replay. The first row always uses the source strategy unchanged.
FACTORS = {
    "hold_sessions": (*INTEGER_LIMITS["hold_sessions"], "最长持有日数"),
    "position_pct": (*INTEGER_LIMITS["position_pct"], "单笔仓位"),
    "min_rvol": (0, 10000, "最低量比"),
    "commission_multiple": (0, 10, "佣金倍数"),
    "slippage_bps": (0, 9999, "单边滑点"),
}
COSTS = ("commission", "transfer", "tax", "slippage")


def original_levels(spec):
    rules = spec["rules"]
    return {"hold_sessions": rules["hold_sessions"], "position_pct": rules["position_pct"],
            "min_rvol": spec["plan"]["criteria"].get("min_rvol"), "commission_multiple": 1,
            "slippage_bps": rules["slippage_bps"]}


def experiment_config(body, spec, has_validation):
    if not isinstance(body, dict) or body.keys() - {"variant", "period", "levels", "compare_coverage"}:
        raise ValueError("检验设置含有未知字段")
    period = body.get("period", "full")
    if period not in ("full", "validation") or (period == "validation" and not has_validation):
        raise ValueError("原回测没有所选验证区间")
    coverage = body.get("compare_coverage", False)
    if type(coverage) is not bool or coverage and spec["variant"] != "top":
        raise ValueError("仅同日第一名规则支持对照行情完整性")
    requested = body.get("levels", {})
    if not isinstance(requested, dict) or requested.keys() - FACTORS.keys():
        raise ValueError("请选择有效的检验参数")
    base = original_levels(spec)
    levels = {}
    for key, (low, high, label) in FACTORS.items():
        if key not in requested:
            continue
        values = requested[key]
        if not isinstance(values, list) or not 1 <= len(values) <= 6:
            raise ValueError(f"{label}每次可填 1 至 6 个取值")
        distinct = set()
        for value in values:
            if (type(value) not in (int, float) or not low <= value <= high or not isfinite(value)
                    or (key in INTEGER_LIMITS and int(value) != value)):
                raise ValueError(f"{label}须在 {low} 至 {high} 之间" + ("且为整数" if key in INTEGER_LIMITS else ""))
            if value != base[key]:
                distinct.add(int(value) if int(value) == value else value)
        if distinct:
            levels[key] = sorted(distinct)
    count = sum(map(len, levels.values())) + int(coverage)
    if not 1 <= count <= 20:
        raise ValueError("请设置 1 至 20 个与原参数不同的取值")
    config = {"variant": spec["variant"], "period": period, "levels": levels}
    if coverage:
        config["compare_coverage"] = True
    return config


def scenarios(config, *, complete_ranking):
    rows = [{}] + [{key: value} for key in FACTORS for value in config["levels"].get(key, [])]
    if config.get("compare_coverage"):
        rows.append({"complete_ranking": not complete_ranking})
    return rows


def scenario_rules(spec, change):
    rules, plan = spec["rules"], spec["plan"]
    if not change or "complete_ranking" in change:
        return rules, plan
    key, value = next(iter(change.items()))
    if key == "min_rvol":
        return rules, parse_plan({**plan, "criteria": {**plan["criteria"], key: value}})
    if key == "commission_multiple":
        multiple = Decimal(str(value))
        rates = {side: float(Decimal(str(rules[side])) * multiple) for side in ("buy_bps", "sell_bps")}
        minimum = (rules["minimum_commission"] * multiple).quantize(Decimal(1), rounding=ROUND_HALF_UP)
        return execution_rules({**rules, **rates, "minimum_commission": int(minimum)}), plan
    return execution_rules({**rules, key: value}), plan


def attribute(arm, raw, capital):
    stocks = {}
    total_costs = dict.fromkeys(COSTS, 0)
    final = arm["daily"][-1]
    for fill in arm["fills"]:
        symbol = fill["symbol"]
        row = stocks.setdefault(symbol, {"symbol": symbol, "buys": 0, "sells": 0, "bought": 0, "sold": 0,
                                         "quantity": 0, "realized": 0, "fees": 0, "mark_date": None, "mark": None,
                                         "market_value": 0})
        if fill["side"] == "buy":
            row["buys"] += 1
            row["bought"] += fill["amount"]
            row["quantity"] += fill["quantity"]
        else:
            row["sells"] += 1
            row["sold"] += fill["amount"]
            row["quantity"] -= fill["quantity"]
            row["realized"] += fill["realized"]
        row["fees"] += fill["fees"]
        for key in COSTS:
            total_costs[key] += fill["costs"][key]
    for symbol, row in stocks.items():
        if row["quantity"]:
            day = max(stamp for stamp in raw[symbol] if stamp <= final["date"])
            row["mark_date"] = day
            row["mark"] = raw[symbol][day]["close"]
            row["market_value"] = cents(Decimal(str(row["mark"])) * row["quantity"])
        row["net"] = row["sold"] + row["market_value"] - row["bought"] - row["fees"]
        row["unrealized"] = row["net"] - row["realized"]
        row["contribution_pp"] = round(row["net"] / capital * 100, 8)
    rows = sorted(stocks.values(), key=lambda row: (-abs(row["net"]), row["symbol"]))
    if (sum(row["net"] for row in rows) != arm["stats"]["pnl"]
            or sum(row["market_value"] for row in rows) != final["market_value"]
            or sum(total_costs.values()) != arm["stats"]["fees"]):
        raise ValueError("逐笔归因与组合账本不一致")
    absolute = sum(abs(row["net"]) for row in rows)
    peak, drawdown = capital, 0
    for day in arm["daily"]:
        peak = max(peak, day["equity"])
        drawdown = max(drawdown, peak - day["equity"])
    return {"stocks": rows, "costs": total_costs, "drawdown": drawdown, "absolute_pnl": absolute,
            "largest_share_pct": round(abs(rows[0]["net"]) / absolute * 100, 8) if absolute else None}
