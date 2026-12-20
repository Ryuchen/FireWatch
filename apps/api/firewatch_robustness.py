"""Strategy robustness lab: two-factor grids, minimum-trade thresholds, and truncated-replay lookahead checks."""

from gzip import compress, decompress
import json
from math import isfinite

from fastapi import APIRouter, HTTPException, Request

from firewatch_http import body_for
from firewatch_performance import ANNUALIZATION_SESSIONS
from firewatch_plan import DEFAULT_PLAN
from firewatch_sensitivity import FACTORS, attribute, scenario_rules
from firewatch_tracking import local_client


router = APIRouter(prefix="/api/research/portfolio-backtests")


VERSION = 1
OBJECTIVES = ("pnl", "return_pct", "sharpe", "max_drawdown_pct", "profit_factor", "win_rate")


def _safe_sharpe(daily):
    if len(daily) < 2:
        return None
    returns = []
    for previous, current in zip(daily, daily[1:]):
        if previous["equity"] > 0:
            returns.append(current["equity"] / previous["equity"] - 1)
    if len(returns) < 2:
        return None
    mean_r = sum(returns) / len(returns)
    variance = sum((r - mean_r) ** 2 for r in returns) / (len(returns) - 1)
    if variance <= 0:
        return None
    return mean_r / (variance ** 0.5) * (ANNUALIZATION_SESSIONS ** 0.5)


def _safe_profit_factor(arm):
    realized = [fill["realized"] for fill in arm["fills"] if fill["side"] == "sell" and fill["realized"]]
    gains = sum(r for r in realized if r > 0)
    losses = sum(-r for r in realized if r < 0)
    if not gains or not losses:
        return None
    return gains / losses


def _safe_win_rate(arm):
    realized = [fill["realized"] for fill in arm["fills"] if fill["side"] == "sell" and fill["realized"]]
    if not realized:
        return None
    wins = sum(1 for r in realized if r > 0)
    return wins / len(realized) * 100


def scenario_score(arm, objective):
    stats = arm["stats"]
    if objective == "pnl":
        return stats["pnl"]
    if objective == "return_pct":
        return stats["return_pct"]
    if objective == "sharpe":
        return _safe_sharpe(arm["daily"]) or float("-inf")
    if objective == "max_drawdown_pct":
        return -stats["drawdown_pct"]
    if objective == "profit_factor":
        return _safe_profit_factor(arm) or float("-inf")
    if objective == "win_rate":
        return _safe_win_rate(arm) or float("-inf")
    return stats["pnl"]


def robustness_config(body, spec, has_validation):
    if not isinstance(body, dict) or body.keys() - {"variant", "training_sessions", "test_sessions", "grid",
                                                      "objective", "min_trades", "truncated_tail_sessions"}:
        raise ValueError("稳健性实验设置含有未知字段")
    variant = body.get("variant", spec["variant"])
    if variant not in ("all", "top"):
        raise ValueError("请选择有效的排名规则")
    training = body.get("training_sessions")
    testing = body.get("test_sessions")
    if type(training) is not int or type(testing) is not int or training < 20 or testing < 5:
        raise ValueError("训练窗至少 20 个交易日，验证窗至少 5 个交易日")
    if not has_validation:
        raise ValueError("稳健性实验需要原回测包含滚动验证区间")
    objective = body.get("objective", "sharpe")
    if objective not in OBJECTIVES:
        raise ValueError(f"选择目标须为 {OBJECTIVES}")
    min_trades = body.get("min_trades", 5)
    if type(min_trades) is not int or not 0 <= min_trades <= 1000:
        raise ValueError("最少交易数须为 0 至 1000 的整数")
    truncated = body.get("truncated_tail_sessions")
    if truncated is not None and (type(truncated) is not int or not 1 <= truncated <= 60):
        raise ValueError("截断尾期须为 1 至 60 个交易日")
    grid = body.get("grid", {})
    if not isinstance(grid, dict) or not grid or len(grid) > 2:
        raise ValueError("稳健性实验须指定 1 至 2 个网格参数")
    if set(grid) - FACTORS.keys():
        raise ValueError("网格参数不在可扫描范围内")
    levels = {}
    per_param_limit = 7 if len(grid) == 2 else 6
    for key, values in grid.items():
        if not isinstance(values, list) or not 2 <= len(values) <= per_param_limit:
            raise ValueError(f"每个网格参数须包含 2 至 {per_param_limit} 个取值")
        low, high, label = FACTORS[key]
        seen = set()
        for value in values:
            if (type(value) not in (int, float) or not low <= value <= high or not isfinite(value)
                    or (key in ("hold_sessions", "position_pct") and int(value) != value)):
                raise ValueError(f"{label}取值超出范围或类型错误")
            seen.add(int(value) if int(value) == value else value)
        levels[key] = sorted(seen)
    if len(levels) == 2:
        a, b = levels.values()
        if len(a) * len(b) > 36:
            raise ValueError("双因素网格组合数不得超过 36")
    return {"variant": variant, "training_sessions": training, "test_sessions": testing,
            "grid": levels, "objective": objective, "min_trades": min_trades,
            "truncated_tail_sessions": truncated}


def grid_scenarios(config):
    keys = list(config["grid"])
    if len(keys) == 1:
        return [{keys[0]: value} for value in config["grid"][keys[0]]]
    first, second = keys
    scenarios = []
    for a in config["grid"][first]:
        for b in config["grid"][second]:
            scenarios.append({first: a, second: b})
    return scenarios


def _replay_with_change(history, raw, signals, change, variant, engine):
    rules, plan = scenario_rules(_base_spec(history, saved), change)
    scenario = history
    if plan != _base_spec(history, saved).get("plan"):
        scenario = dict(history)
    ranked = signals if scenario is history else None
    # Import locally to avoid a module-level cycle with firewatch_portfolio.
    from firewatch_portfolio import build_signals, replay
    if ranked is None:
        ranked = build_signals(scenario, raw, plan=plan)
    return replay(scenario, ranked, raw, top_only=variant == "top", engine=engine, rules=rules, plan=plan)


def _split_sessions(sessions, training, testing):
    if training + testing > len(sessions):
        raise ValueError(f"训练窗 {training} + 验证窗 {testing} 超过总交易日 {len(sessions)}")
    return sessions[:training], sessions[training:training + testing]


def _base_spec(history, saved):
    spec = history.get("definition", {}).get("spec", {})
    if spec:
        return spec
    from firewatch_strategy_definitions import RULES
    variant = saved["variants"][0]["id"] if saved.get("variants") else "top"
    return {"variant": variant, "require_complete_ranking": bool(history.get("ranking_policy")),
            "entry_day": "daily", "plan": DEFAULT_PLAN, "rules": saved.get("rules", RULES)}


def run_grid(history, saved, config, *, replay_module=None, attribute_fn=None, trace_index=None):
    if replay_module is None:
        from firewatch_portfolio import build_signals, replay
        replay_module = {"build_signals": build_signals, "replay": replay}
    if attribute_fn is None:
        attribute_fn = attribute
    build_signals = replay_module["build_signals"]
    replay = replay_module["replay"]
    engine = saved["engine"]
    full_sessions = history["sessions"]
    train_days, test_days = _split_sessions(full_sessions, config["training_sessions"], config["test_sessions"])
    raw = {symbol: {row["date"]: row for row in record["raw"]}
           for symbol, record in history["instruments"].items()}
    full_signals = build_signals(history, raw)

    def evaluate(days):
        local_history = {**history, "sessions": days}
        local_signals = {day: full_signals[day] for day in days if day in full_signals}
        return local_history, local_signals

    train_history, train_signals = evaluate(train_days)
    scenarios = grid_scenarios(config)
    results = []
    for index, change in enumerate(scenarios):
        if trace_index is not None and index not in (0, trace_index):
            continue
        rules, plan = scenario_rules(_base_spec(history, saved), change)
        scenario_history = train_history
        ranked = train_signals
        if plan != _base_spec(history, saved).get("plan"):
            scenario_history = {**train_history}
            ranked = build_signals(scenario_history, raw, plan=plan)
        arm = replay(scenario_history, ranked, raw, top_only=config["variant"] == "top", engine=engine,
                     rules=rules, plan=plan)
        attr = attribute_fn(arm, raw, history["capital"])
        closed = len([fill for fill in arm["fills"] if fill["side"] == "sell"])
        results.append({"index": index, "change": change,
                        "stats": arm["stats"], "closed": closed, "score": scenario_score(arm, config["objective"])})
    min_trades = config["min_trades"]
    eligible = [row for row in results if row["closed"] >= min_trades and row["score"] != float("-inf")]
    if not eligible:
        raise ValueError(f"没有参数组合满足最少 {min_trades} 笔已平仓交易")
    best = max(eligible, key=lambda row: (row["score"], -row["closed"]))
    best_change = scenarios[best["index"]]

    test_history, test_signals = evaluate(test_days)
    rules, plan = scenario_rules(_base_spec(history, saved), best_change)
    test_scenario = test_history
    if plan != _base_spec(history, saved).get("plan"):
        test_scenario = {**test_history}
        test_signals = build_signals(test_scenario, raw, plan=plan)
    test_arm = replay(test_scenario, test_signals, raw, top_only=config["variant"] == "top", engine=engine,
                      rules=rules, plan=plan)

    truncated = None
    if config.get("truncated_tail_sessions"):
        tail = config["truncated_tail_sessions"]
        if tail < len(test_days):
            truncated_days = test_days[:-tail]
            truncated_history, truncated_signals = evaluate(truncated_days)
            t_rules, t_plan = scenario_rules(_base_spec(history, saved), best_change)
            t_scenario = truncated_history
            if t_plan != _base_spec(history, saved).get("plan"):
                t_scenario = {**truncated_history}
                truncated_signals = build_signals(t_scenario, raw, plan=t_plan)
            t_arm = replay(t_scenario, truncated_signals, raw, top_only=config["variant"] == "top", engine=engine,
                           rules=t_rules, plan=t_plan)
            truncated = {"tail_sessions": tail, "test_return_pct": test_arm["stats"]["return_pct"],
                         "truncated_return_pct": t_arm["stats"]["return_pct"],
                         "return_delta_pct": round(test_arm["stats"]["return_pct"] - t_arm["stats"]["return_pct"], 8)}

    return {
        "version": VERSION,
        "run": saved["id"],
        "input_hash": saved["input_hash"],
        "config": config,
        "objective": config["objective"],
        "training": {"start": train_days[0], "end": train_days[-1], "sessions": len(train_days)},
        "testing": {"start": test_days[0], "end": test_days[-1], "sessions": len(test_days)},
        "grid": results,
        "selected": {"index": best["index"], "change": best_change, "score": best["score"],
                     "training_stats": best["stats"]},
        "test_stats": test_arm["stats"],
        "truncated_check": truncated,
    }


def _account_runs(request, account):
    return request.app.state.portfolio_runs, local_client(request, account, "组合回测")


def _load_run(store, client, account, run_id):
    row = store.get(client, account, run_id)
    history = json.loads(decompress(row["input"]))
    saved = json.loads(decompress(row["result"]))
    if saved["id"] != run_id:
        raise HTTPException(409, "回测归档与所选记录不一致")
    return history, saved


@router.post("/{run_id}/robustness")
async def create_robustness_study(request: Request, account: str, run_id: str):
    store, client = _account_runs(request, account)
    body = await body_for(request, "稳健性实验设置")
    history, saved = _load_run(store, client, account, run_id)
    if "walk_forward" not in history:
        raise HTTPException(422, "原回测未包含滚动验证区间")
    try:
        from firewatch_portfolio import strategy_engine
        spec = _base_spec(history, saved)
        config = robustness_config(body, spec, has_validation=True)
        report = run_grid(history, saved, config)
    except (ValueError, OverflowError) as exc:
        raise HTTPException(422, str(exc)) from exc
    local_client(request, account, "组合回测")
    store.require_run(client, account, run_id)
    return report
