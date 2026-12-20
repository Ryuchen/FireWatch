"""Deterministic performance read models derived from frozen portfolio results."""

import math
from collections import defaultdict
from statistics import mean


VERSION = 1
ANNUALIZATION_SESSIONS = 252
VAR_CONFIDENCE = .95
MIN_TAIL_SAMPLES = 20


def _sample_variance(values, average=None):
    if len(values) < 2:
        return None
    center = mean(values) if average is None else average
    return sum((value - center) ** 2 for value in values) / (len(values) - 1)


def _ratio(numerator, denominator):
    if denominator in (None, 0):
        return None
    value = numerator / denominator
    return value if math.isfinite(value) else None


def _benchmark_returns(rows, sessions):
    closes = {row["date"]: row["close"] for row in rows}
    days = sorted(closes)
    first = sessions[0]
    prior = [day for day in days if day < first]
    if not prior:
        return [None] * len(sessions), None
    opening = closes[prior[-1]]
    if opening <= 0:
        return [None] * len(sessions), None
    result = []
    for day in sessions:
        close = closes.get(day)
        previous = closes.get(days[days.index(day) - 1]) if day in closes and days.index(day) else None
        if close is None or previous is None or close <= 0 or previous <= 0:
            result.append(None)
        else:
            result.append(close / previous - 1)
    return result, opening


def _drawdowns(daily, capital):
    peak, peak_index, peak_day = capital, -1, None
    active = None
    episodes = []
    for index, row in enumerate(daily):
        equity = row["equity"]
        if active is None and equity < peak:
            active = {"peak_day": peak_day, "peak_index": peak_index, "peak": peak,
                      "trough_day": row["date"], "trough_index": index, "trough": equity}
        if active is not None:
            if equity < active["trough"]:
                active.update(trough=equity, trough_day=row["date"], trough_index=index)
            if equity >= active["peak"]:
                episodes.append({**active, "recovery_day": row["date"], "recovery_index": index})
                active = None
        if active is None and equity >= peak:
            peak, peak_index, peak_day = equity, index, row["date"]
    if active is not None:
        episodes.append({**active, "recovery_day": None, "recovery_index": None})
    rows = []
    for episode in episodes:
        peak_index = episode.pop("peak_index")
        trough_index = episode.pop("trough_index")
        recovery_index = episode.pop("recovery_index")
        peak, trough = episode.pop("peak"), episode.pop("trough")
        end = recovery_index if recovery_index is not None else len(daily) - 1
        duration = end - peak_index if recovery_index is not None else end - peak_index + 1
        rows.append({"peak_day": episode["peak_day"], "trough_day": episode["trough_day"],
                     "recovery_day": episode["recovery_day"], "depth_pct": (peak - trough) / peak * 100 if peak > 0 else None,
                     "duration_sessions": duration,
                     "recovery_sessions": recovery_index - trough_index if recovery_index is not None else None})
    return sorted(rows, key=lambda row: (-(row["depth_pct"] or 0), -row["duration_sessions"], row["trough_day"]))[:5]


def _trade_statistics(fills, sessions, open_positions, returns):
    lots = defaultdict(list)
    closed = []
    for row in fills:
        if row["side"] == "buy":
            lots[row["symbol"]].append({"date": row["date"], "realized": 0})
        elif lots[row["symbol"]]:
            lot = lots[row["symbol"]].pop(0)
            lot["realized"] += row.get("realized", 0)
            lot["end"] = row["date"]
            closed.append(lot)
    winners = [row for row in closed if row["realized"] > 0]
    losers = [row for row in closed if row["realized"] < 0]
    gains, losses = sum(row["realized"] for row in winners), sum(row["realized"] for row in losers)
    average_win = gains / len(winners) if winners else None
    average_loss = losses / len(losers) if losers else None
    indexes = {day: index for index, day in enumerate(sessions)}
    holding = [indexes[row["end"]] - indexes[row["date"]] for row in closed
               if row["date"] in indexes and row["end"] in indexes]
    return {"closed": len(closed), "open": open_positions,
            "win_rate_pct": len(winners) / len(closed) * 100 if closed else None,
            "payoff_ratio": _ratio(average_win, abs(average_loss)) if average_win is not None and average_loss is not None else None,
            "profit_factor": _ratio(gains, abs(losses)),
            "expectancy_cents": sum(row["realized"] for row in closed) / len(closed) if closed else None,
            "average_win_cents": average_win, "average_loss_cents": average_loss,
            "average_holding_sessions": mean(holding) if holding else None,
            "positive_day_pct": sum(value > 0 for value in returns) / len(returns) * 100 if returns else None}


def performance_report(arm, benchmark, capital, sessions):
    """Calculate period and closed-trade analytics without changing the source arm."""
    daily = arm["daily"]
    returns = [row["equity"] / (daily[index - 1]["equity"] if index else capital) - 1
               if index and daily[index - 1]["equity"] > 0 or not index and capital > 0 else None
               for index, row in enumerate(daily)]
    valid_returns = [value for value in returns if value is not None]
    benchmark_values, benchmark_open = _benchmark_returns(benchmark, sessions)
    complete_benchmark = len(valid_returns) == len(daily) and all(value is not None for value in benchmark_values)
    series, peak = [], capital
    for index, row in enumerate(daily):
        peak = max(peak, row["equity"])
        benchmark_return = benchmark_values[index] if index < len(benchmark_values) else None
        benchmark_close = next((item["close"] for item in benchmark if item["date"] == row["date"]), None)
        series.append({"date": row["date"], "equity": row["equity"], "return_pct": returns[index] * 100
                       if returns[index] is not None else None,
                       "strategy_index": row["equity"] / capital * 100 if capital > 0 else None,
                       "drawdown_pct": (peak - row["equity"]) / peak * 100 if peak > 0 else None,
                       "exposure_pct": row["market_value"] / row["equity"] * 100 if row["equity"] > 0 else None,
                       "benchmark_return_pct": benchmark_return * 100 if benchmark_return is not None else None,
                       "benchmark_index": benchmark_close / benchmark_open * 100
                       if benchmark_close is not None and benchmark_open is not None else None})

    average = mean(valid_returns) if valid_returns else None
    variance = _sample_variance(valid_returns, average)
    volatility = math.sqrt(variance) * math.sqrt(ANNUALIZATION_SESSIONS) if variance is not None else None
    downside = math.sqrt(mean([min(value, 0) ** 2 for value in valid_returns])) if valid_returns else None
    total = daily[-1]["equity"] / capital - 1 if daily and capital > 0 else None
    annualized = ((1 + total) ** (ANNUALIZATION_SESSIONS / len(valid_returns)) - 1
                  if total is not None and total > -1 and valid_returns else None)
    episodes = _drawdowns(daily, capital)
    max_drawdown = max((row["depth_pct"] for row in episodes), default=0)
    sharpe = _ratio(average, math.sqrt(variance)) * math.sqrt(ANNUALIZATION_SESSIONS) if variance not in (None, 0) else None
    sortino = _ratio(average, downside) * math.sqrt(ANNUALIZATION_SESSIONS) if downside not in (None, 0) else None
    average_equity = mean([row["equity"] for row in daily]) if daily else None
    amounts = sum(row["amount"] for row in arm["fills"])
    beta = alpha = tracking_error = information_ratio = None
    if complete_benchmark and len(valid_returns) >= 2:
        benchmark_mean = mean(benchmark_values)
        benchmark_variance = _sample_variance(benchmark_values, benchmark_mean)
        covariance = sum((a - average) * (b - benchmark_mean)
                         for a, b in zip(valid_returns, benchmark_values)) / (len(valid_returns) - 1)
        if benchmark_variance not in (None, 0):
            beta = covariance / benchmark_variance
            alpha = (average - beta * benchmark_mean) * ANNUALIZATION_SESSIONS
        active = [a - b for a, b in zip(valid_returns, benchmark_values)]
        active_mean = mean(active)
        active_variance = _sample_variance(active, active_mean)
        if active_variance is not None:
            tracking_error = math.sqrt(active_variance) * math.sqrt(ANNUALIZATION_SESSIONS)
            if active_variance:
                information_ratio = active_mean / math.sqrt(active_variance) * math.sqrt(ANNUALIZATION_SESSIONS)
    var = cvar = None
    if len(valid_returns) >= MIN_TAIL_SAMPLES:
        ordered = sorted(valid_returns)
        tail = max(0, math.ceil((1 - VAR_CONFIDENCE) * len(ordered)) - 1)
        var = max(0, -ordered[tail])
        cvar = max(0, -mean(ordered[:tail + 1]))
    trades = _trade_statistics(arm["fills"], sessions, arm["stats"].get("open_positions", 0), valid_returns)
    summary = {"total_return_pct": total * 100 if total is not None else None,
               "annualized_return_pct": annualized * 100 if annualized is not None else None,
               "annualized_volatility_pct": volatility * 100 if volatility is not None else None,
               "sharpe": sharpe, "sortino": sortino,
               "calmar": _ratio(annualized * 100, max_drawdown) if annualized is not None else None,
               "max_drawdown_pct": max_drawdown,
               "max_drawdown_duration_sessions": max((row["duration_sessions"] for row in episodes), default=0),
               "positive_day_pct": trades.pop("positive_day_pct"),
               "average_exposure_pct": mean([row["exposure_pct"] for row in series if row["exposure_pct"] is not None])
               if any(row["exposure_pct"] is not None for row in series) else None,
               "one_sided_turnover_pct": amounts / 2 / average_equity * 100 if average_equity else None,
               "alpha_annualized_pct": alpha * 100 if alpha is not None else None, "beta": beta,
               "tracking_error_pct": tracking_error * 100 if tracking_error is not None else None,
               "information_ratio": information_ratio, "var_95_pct": var * 100 if var is not None else None,
               "cvar_95_pct": cvar * 100 if cvar is not None else None,
               "benchmark_total_return_pct": (series[-1]["benchmark_index"] - 100)
               if series and series[-1]["benchmark_index"] is not None else None}
    monthly = []
    for month in dict.fromkeys(row["date"][:7] for row in daily):
        values = [value for value, row in zip(returns, daily) if row["date"].startswith(month) and value is not None]
        monthly.append({"month": month, "return_pct": round((math.prod(1 + value for value in values) - 1) * 100, 8)})
    unavailable = {}
    for key in ("sharpe", "sortino"):
        if summary[key] is None:
            unavailable[key] = "收益序列没有可计算的非零离散度"
    if summary["calmar"] is None:
        unavailable["calmar"] = "最大回撤为零或年化收益不可用"
    if len(valid_returns) < MIN_TAIL_SAMPLES:
        unavailable["var_95_pct"] = unavailable["cvar_95_pct"] = f"至少需要 {MIN_TAIL_SAMPLES} 个日收益样本"
    for key in ("beta", "alpha_annualized_pct"):
        if summary[key] is None:
            unavailable[key] = "基准日期不完整或基准收益方差为零"
    if information_ratio is None:
        unavailable["information_ratio"] = "基准日期不完整或超额收益离散度为零"
    for key in ("win_rate_pct", "payoff_ratio", "profit_factor", "expectancy_cents", "average_holding_sessions"):
        if trades[key] is None:
            unavailable[key] = "没有足够的已平仓盈利与亏损回合"
    return {"version": VERSION, "summary": summary, "trades": trades, "series": series,
            "monthly": monthly, "drawdowns": episodes, "unavailable": unavailable}


def attach_performance(history, result):
    """Add derived analytics while leaving archived inputs and replay hashes untouched."""
    performance = {"version": VERSION,
                   "assumptions": {"annualization_sessions": ANNUALIZATION_SESSIONS,
                                   "risk_free_rate": 0, "var_confidence": VAR_CONFIDENCE},
                   "variants": {arm["id"]: performance_report(arm, history["benchmark"], history["capital"], history["sessions"])
                                for arm in result["variants"]}}
    if "walk_forward" in result:
        walk = result["walk_forward"]
        sessions = history["sessions"][history["walk_forward"]["training_sessions"]:]
        performance["walk_forward"] = {arm["id"]: performance_report(arm, history["benchmark"], history["capital"], sessions)
                                       for arm in [walk["selected"], *walk["alternatives"]]}
    return {**result, "performance": performance}
