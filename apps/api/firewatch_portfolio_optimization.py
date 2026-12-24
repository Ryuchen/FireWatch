"""Portfolio optimization, rebalancing, risk metrics and stress testing for multi-asset allocation."""
from typing import Any

from collections import OrderedDict
from datetime import datetime, timedelta
import math

from fastapi import APIRouter, HTTPException, Request
import numpy as np

from firewatch_http import body_for
from firewatch_sources import CN, INDEX_SYMBOLS, normalize
from firewatch_symbol_names import ETF_NAMES, names_for_symbols, resolve_tokens
from starlette.concurrency import run_in_threadpool

router = APIRouter(prefix="/api/research/portfolio-optimization")

MAX_ASSETS = 40
MIN_SAMPLES = 20
MAX_LOOKBACK_DAYS = 1500

MODEL_CATALOG = {
    "min_variance": {
        "title": "最小方差",
        "subtitle": "在追求较低组合波动的前提下分配权重",
        "needs": [],
    },
    "max_sharpe": {
        "title": "最大夏普",
        "subtitle": "给定预期收益与协方差，寻找风险调整后收益最优的权重",
        "needs": [],
    },
    "risk_parity": {
        "title": "风险平价",
        "subtitle": "让每个资产对组合总风险贡献相等",
        "needs": [],
    },
    "black_litterman": {
        "title": "Black-Litterman",
        "subtitle": "以市场均衡收益为先验，融合主观观点得到后验收益",
        "needs": ["market_weights", "views"],
    },
    "kelly": {
        "title": "Kelly 长期增长",
        "subtitle": "在无约束近似后投影到非负满仓空间，追求长期对数增长最大化",
        "needs": [],
    },
}

ASSET_CLASS_PRESETS = [
    {"name": "沪深300ETF", "symbols": ["sh510300"], "class": "equity_cn"},
    {"name": "中证500ETF", "symbols": ["sh510500"], "class": "equity_cn"},
    {"name": "创业板ETF", "symbols": ["sz159915"], "class": "equity_cn"},
    {"name": "国债ETF", "symbols": ["sh511010"], "class": "bond"},
    {"name": "黄金ETF", "symbols": ["sh518880"], "class": "commodity"},
    {"name": "标普500ETF", "symbols": ["sh513500"], "class": "equity_us"},
    {"name": "纳指ETF", "symbols": ["sh513100"], "class": "equity_us"},
    {"name": "港股红利ETF", "symbols": ["sh513690"], "class": "equity_hk"},
    {"name": "货币基金/现金", "symbols": ["sh511880"], "class": "cash"},
]


def _valid_weight_map(raw, symbols, label):
    if raw is None:
        return None
    if not isinstance(raw, dict):
        raise ValueError(f"{label}须为对象")
    out = {}
    for key, value in raw.items():
        symbol = normalize(key)
        if symbol not in symbols:
            raise ValueError(f"{label}包含未在样本中的标的 {symbol}")
        if not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
            raise ValueError(f"{label}.{symbol}须为非负有限数")
        out[symbol] = float(value)
    return out


def normalize_symbols(raw):
    if not isinstance(raw, list) or not 2 <= len(raw) <= MAX_ASSETS:
        raise ValueError(f"每次优化需要 2 至 {MAX_ASSETS} 个标的")
    result = []
    seen = set()
    for value in raw:
        if not isinstance(value, str):
            raise ValueError("标的代码须为字符串")
        try:
            symbol = normalize(value)
        except ValueError as exc:
            raise ValueError(f"不支持的标的代码 · {value}") from exc
        if symbol in INDEX_SYMBOLS:
            raise ValueError(f"指数代码不可直接作为配置标的 · {symbol}")
        if symbol.startswith("FRED:"):
            raise ValueError(f"宏观序列不可作为配置标的 · {symbol}")
        if symbol not in seen:
            seen.add(symbol)
            result.append(symbol)
    if len(result) < 2:
        raise ValueError("至少需要两个不重复的标的")
    return result


def _closes_map(rows):
    out = {}
    for row in rows:
        if not isinstance(row, dict):
            continue
        time_value = row.get("date") or row.get("time")
        if not time_value:
            continue
        day = str(time_value)[:10]
        try:
            close = float(row["close"])
        except (KeyError, TypeError, ValueError):
            continue
        if math.isfinite(close) and close > 0:
            out[day] = close
    return out


def returns_table(series, symbols):
    """Align closes by common trading dates and compute simple daily returns."""
    closes = {symbol: _closes_map(series.get(symbol, [])) for symbol in symbols}
    common = None
    for symbol in symbols:
        days = set(closes[symbol])
        common = days if common is None else common & days
    if not common or len(common) < MIN_SAMPLES + 1:
        raise ValueError(f"共同交易日不足 {MIN_SAMPLES + 1} 天，无法计算协方差")
    days = sorted(common)
    returns_by_date = OrderedDict()
    for index in range(1, len(days)):
        prev_day, day = days[index - 1], days[index]
        row = {}
        for symbol in symbols:
            prev_close = closes[symbol][prev_day]
            close = closes[symbol][day]
            row[symbol] = close / prev_close - 1 if prev_close > 0 else 0.0
        returns_by_date[day] = row
    dates = list(returns_by_date)
    matrix = np.array([[returns_by_date[d][s] for s in symbols] for d in dates], dtype=float)
    return dates, matrix


def sample_moments(returns):
    if len(returns) < MIN_SAMPLES:
        raise ValueError(f"至少需要 {MIN_SAMPLES} 个交易日收益")
    mean_daily = np.mean(returns, axis=0)
    cov_daily = np.cov(returns, rowvar=False, ddof=1)
    cov = cov_daily * 252 + np.eye(cov_daily.shape[0]) * 1e-10
    mu = mean_daily * 252
    return mu, cov


def project_simplex(values):
    values = np.asarray(values, dtype=float)
    n = len(values)
    u = np.sort(values)[::-1]
    cssv = np.cumsum(u)
    ind = np.arange(1, n + 1)
    cond = u - (cssv - 1) / ind > 0
    rho = ind[cond][-1]
    theta = (cssv[cond][-1] - 1) / rho
    return np.maximum(values - theta, 0.0)


def _safe_inverse(matrix):
    try:
        return np.linalg.inv(matrix)
    except np.linalg.LinAlgError:
        return np.linalg.pinv(matrix)


def min_variance_weights(cov):
    n = cov.shape[0]
    ones = np.ones(n)
    raw = _safe_inverse(cov) @ ones
    raw = np.maximum(raw, 0.0)
    if raw.sum() <= 1e-12:
        raw = np.ones(n)
    return project_simplex(raw)


def _sharpe_of(w, mu, cov, rf):
    ret = float(mu @ w)
    vol = float(np.sqrt(max(w @ cov @ w, 1e-16)))
    return (ret - rf) / vol


def max_sharpe_weights(cov, mu, rf=0.0, iterations=800):
    w = project_simplex(mu)
    for _ in range(iterations):
        excess = mu - rf
        port_ret = float(excess @ w)
        port_var = float(w @ cov @ w)
        port_vol = math.sqrt(max(port_var, 1e-16))
        sharpe = port_ret / port_vol
        grad = (excess - sharpe * (cov @ w) / port_vol) / port_vol
        candidate = project_simplex(w + 0.15 * grad)
        if _sharpe_of(candidate, mu, cov, rf) >= sharpe - 1e-9:
            w = candidate
        else:
            w = project_simplex(w - 0.05 * grad)
    return w


def kelly_weights(cov, mu, rf=0.0):
    ones = np.ones(len(mu))
    raw = _safe_inverse(cov) @ (mu - rf * ones)
    raw = np.maximum(raw, 0.0)
    if raw.sum() <= 1e-12:
        return risk_parity_weights(cov)
    return project_simplex(raw)


def risk_parity_weights(cov, iterations=500, tol=1e-10):
    n = cov.shape[0]
    b = np.ones(n) / n
    w = np.ones(n) / n
    for _ in range(iterations):
        w_prev = w.copy()
        for i in range(n):
            cov_ii = float(cov[i, i])
            if cov_ii <= 1e-16:
                w[i] = 1.0 / n
                continue
            c_i = sum(float(cov[i, j]) * w[j] for j in range(n) if j != i)
            disc = max(c_i * c_i + 4 * cov_ii * b[i], 0.0)
            w[i] = (-c_i + math.sqrt(disc)) / (2 * cov_ii)
        w = w / w.sum()
        if np.max(np.abs(w - w_prev)) < tol:
            break
    return w


def _view_matrices(views, symbols, cov, tau):
    n = len(symbols)
    p_rows, q_values, confidences = [], [], []
    for view in views:
        if not isinstance(view, dict):
            raise ValueError("每条观点须为对象")
        view_symbols = view.get("symbols") or []
        view_weights = view.get("weights") or []
        expected = view.get("expected_return")
        confidence = view.get("confidence", 0.5)
        if len(view_symbols) != len(view_weights) or not view_symbols:
            raise ValueError("观点的 symbols 与 weights 长度须一致且非空")
        if not isinstance(expected, (int, float)) or not math.isfinite(expected):
            raise ValueError("观点 expected_return 须为有限数")
        if not isinstance(confidence, (int, float)) or not 0 < confidence <= 1:
            raise ValueError("观点 confidence 须在 (0, 1] 之间")
        p = np.zeros(n)
        for sym, weight in zip(view_symbols, view_weights):
            symbol = normalize(sym)
            if symbol not in symbols:
                raise ValueError(f"观点涉及未知标的 {symbol}")
            if not isinstance(weight, (int, float)) or not math.isfinite(weight):
                raise ValueError("观点 weights 须为有限数")
            p[symbols.index(symbol)] = float(weight)
        p_rows.append(p)
        q_values.append(float(expected))
        confidences.append(float(confidence))
    if not p_rows:
        return None, None, None
    P = np.array(p_rows)
    Q = np.array(q_values)
    tau_cov = tau * cov
    base_omega = np.diag(np.diag(P @ tau_cov @ P.T))
    omega = np.zeros((len(p_rows), len(p_rows)))
    for i, conf in enumerate(confidences):
        base = max(float(base_omega[i, i]), 1e-10)
        omega[i, i] = base * (1 - conf) / conf
    return P, Q, omega


def black_litterman_weights(cov, symbols, market_weights, views, tau=0.05, risk_aversion=2.5):
    symbols = [normalize(s) for s in symbols]
    if tau <= 0 or risk_aversion <= 0:
        raise ValueError("tau 与 risk_aversion 必须为正数")
    mkt = np.array([market_weights.get(s, 0.0) if market_weights else 0.0 for s in symbols])
    if mkt.sum() <= 0:
        mkt = np.ones(len(symbols)) / len(symbols)
    else:
        mkt = mkt / mkt.sum()
    pi = risk_aversion * (cov @ mkt)
    P, Q, omega = _view_matrices(views, symbols, cov, tau) if views else (None, None, None)
    if P is None:
        posterior = pi
    else:
        tau_inv = _safe_inverse(tau * cov)
        omega_inv = _safe_inverse(omega)
        posterior = _safe_inverse(tau_inv + P.T @ omega_inv @ P) @ (tau_inv @ pi + P.T @ omega_inv @ Q)
    return posterior


def portfolio_metrics(w, mu, cov, rf=0.0):
    w = np.asarray(w, dtype=float)
    ret = float(mu @ w)
    var = float(w @ cov @ w)
    vol = math.sqrt(max(var, 0.0))
    sharpe = (ret - rf) / vol if vol > 1e-12 else None
    marginal = cov @ w
    rc = w * marginal
    total_risk = sum(rc)
    rc_pct = [float(v / total_risk) if total_risk > 1e-16 else 1.0 / len(w) for v in rc]
    sigma = np.sqrt(np.diag(cov))
    div_ratio = float((w @ sigma) / vol) if vol > 1e-12 else None
    hhi = float(np.sum(w ** 2))
    enb = 1.0 / hhi if hhi > 1e-16 else len(w)
    return {
        "expected_return": ret,
        "volatility": vol,
        "sharpe": sharpe,
        "diversification_ratio": div_ratio,
        "concentration_hhi": hhi,
        "effective_bets": enb,
        "max_weight": float(max(w)),
        "min_weight": float(min(w)),
        "risk_contributions": rc_pct,
    }


def historical_var_cvar(returns, w, confidence=0.95):
    if not 0.5 < confidence < 0.999:
        raise ValueError("置信度须在 (0.5, 0.999) 之间")
    w = np.asarray(w, dtype=float)
    port_returns = returns @ w
    if len(port_returns) < MIN_SAMPLES:
        return None
    alpha = 1 - confidence
    threshold = float(np.percentile(port_returns, alpha * 100))
    tail = port_returns[port_returns <= threshold]
    var_daily = -threshold
    cvar_daily = -float(np.mean(tail)) if len(tail) else var_daily
    scale = math.sqrt(252)
    return {
        "confidence": confidence,
        "var_daily": max(var_daily, 0.0),
        "cvar_daily": max(cvar_daily, 0.0),
        "var_annualized": max(var_daily, 0.0) * scale,
        "cvar_annualized": max(cvar_daily, 0.0) * scale,
    }


def efficient_frontier(mu, cov, rf=0.0, points=12):
    min_w = min_variance_weights(cov)
    max_w = max_sharpe_weights(cov, mu, rf)
    frontier = []
    for i in range(points):
        t = i / max(points - 1, 1)
        w = project_simplex((1 - t) * min_w + t * max_w)
        ret = float(mu @ w)
        vol = math.sqrt(max(float(w @ cov @ w), 0.0))
        frontier.append({"expected_return": ret, "volatility": vol})
    return sorted(frontier, key=lambda item: item["volatility"])


def rebalance_plan(current_weights, target_weights, prices, portfolio_value=None,
                   holdings=None, cash=0.0, commission_rate=0.0003, min_fee=5.0, min_trade_value=1000.0):
    prices = {normalize(k): float(v) for k, v in prices.items()}
    target_weights = {normalize(k): float(v) for k, v in target_weights.items()}
    if holdings is not None:
        holdings = {normalize(k): float(v) for k, v in holdings.items()}
        symbols = sorted(set(list(holdings) + list(target_weights) + list(prices)))
    else:
        current_weights = {normalize(k): float(v) for k, v in (current_weights or {}).items()}
        symbols = sorted(set(list(current_weights) + list(target_weights) + list(prices)))
    if not symbols:
        raise ValueError("再平衡标的不能为空")

    total_weight = sum(target_weights.values())
    if total_weight <= 0:
        raise ValueError("目标权重之和必须为正")
    target_weights = {k: v / total_weight for k, v in target_weights.items()}

    if holdings is not None:
        current_values = {s: holdings.get(s, 0.0) * prices.get(s, 0.0) for s in symbols}
        computed_value = sum(current_values.values()) + float(cash or 0)
        if portfolio_value is None:
            portfolio_value = computed_value
    else:
        if portfolio_value is None:
            raise ValueError("未提供持仓数量时必须提供组合总市值 portfolio_value")
        current_values = {s: current_weights.get(s, 0.0) * portfolio_value for s in symbols}

    rows = []
    total_trade_value = 0.0
    total_fee = 0.0
    for s in symbols:
        price = prices.get(s)
        if price is None or price <= 0:
            raise ValueError(f"缺少标的 {s} 的有效价格")
        current_value = current_values.get(s, 0.0)
        target_value = portfolio_value * target_weights.get(s, 0.0)
        diff = target_value - current_value
        current_weight = current_value / portfolio_value if portfolio_value else 0.0
        target_weight = target_weights.get(s, 0.0)
        if abs(diff) < min_trade_value:
            rows.append({
                "symbol": s, "current_weight": current_weight, "target_weight": target_weight,
                "current_value": round(current_value, 2), "target_value": round(target_value, 2),
                "trade_value": 0.0, "trade_shares": 0.0, "estimated_fee": 0.0,
                "direction": "hold",
            })
            continue
        direction = "buy" if diff > 0 else "sell"
        trade_value = abs(diff)
        fee = max(min_fee, trade_value * commission_rate)
        total_trade_value += trade_value
        total_fee += fee
        rows.append({
            "symbol": s, "current_weight": current_weight, "target_weight": target_weight,
            "current_value": round(current_value, 2), "target_value": round(target_value, 2),
            "trade_value": round(diff, 2), "trade_shares": round(diff / price, 2),
            "estimated_fee": round(fee, 2), "direction": direction,
        })
    return {
        "portfolio_value": round(portfolio_value, 2),
        "total_trade_value": round(total_trade_value, 2),
        "estimated_total_fee": round(total_fee, 2),
        "orders": rows,
    }


def stress_test(weights, scenarios):
    weights = {normalize(k): float(v) for k, v in weights.items()}
    if not scenarios:
        return []
    out = []
    for scenario in scenarios:
        if not isinstance(scenario, dict):
            raise ValueError("压力情景须为对象")
        name = scenario.get("name") or "未命名情景"
        shocks = scenario.get("shocks") or {}
        total_return = 0.0
        contributions = {}
        for sym, shock in shocks.items():
            symbol = normalize(sym)
            if not isinstance(shock, (int, float)) or not math.isfinite(shock):
                raise ValueError(f"情景 {name} 的冲击值须为有限数")
            contribution = weights.get(symbol, 0.0) * float(shock)
            contributions[symbol] = contribution
            total_return += contribution
        out.append({
            "name": name,
            "portfolio_return": total_return,
            "contributions": contributions,
        })
    return out


async def _load_series_from_market(request, symbols, lookback_days):
    research = getattr(request.app.state, "market_research", None)
    if research is None:
        raise ValueError("行情研究服务尚未就绪")
    cutoff = datetime.now(CN)
    series = {}
    for symbol in symbols:
        rows, _, _, _ = await research.series(symbol, "day", "qfq", cutoff)
        cutoff_day = (cutoff - timedelta(days=lookback_days * 2)).date().isoformat()
        series[symbol] = [
            {"date": str(row["time"])[:10], "close": row["close"]}
            for row in rows if str(row.get("time", ""))[:10] >= cutoff_day and row.get("close")
        ]
    return series


def _weights_for_method(method, mu, cov, symbols, body):
    rf = float(body.get("risk_free_rate", 0.0) or 0.0)
    if method == "min_variance":
        return min_variance_weights(cov)
    if method == "max_sharpe":
        return max_sharpe_weights(cov, mu, rf)
    if method == "risk_parity":
        return risk_parity_weights(cov)
    if method == "kelly":
        return kelly_weights(cov, mu, rf)
    if method == "black_litterman":
        market_weights = _valid_weight_map(body.get("market_weights"), symbols, "market_weights") or {}
        views = body.get("views") or []
        posterior = black_litterman_weights(
            cov, symbols, market_weights, views, tau=float(body.get("tau", 0.05) or 0.05),
            risk_aversion=float(body.get("risk_aversion", 2.5) or 2.5),
        )
        return max_sharpe_weights(cov, posterior, rf)
    raise ValueError(f"不支持的优化方法 · {method}")


@router.get("/models", response_model=dict[str, Any])
async def list_models():
    def _fw_sync_route_body():
        return {"models": MODEL_CATALOG, "presets": ASSET_CLASS_PRESETS}
    return await run_in_threadpool(_fw_sync_route_body)


@router.post("/optimize", response_model=dict[str, Any])
async def optimize_portfolio(request: Request):
    body = await body_for(request, "组合优化请求", max_bytes=2 * 1024 * 1024)
    try:
        db = getattr(getattr(request.app.state, "identity", None), "db", None)
        resolved_names = {}
        if db is not None and isinstance(body.get("symbols"), list) and body["symbols"]:
            raw_codes, resolved_names = resolve_tokens(db, body["symbols"])
            symbols = normalize_symbols(raw_codes)
        else:
            symbols = normalize_symbols(body.get("symbols"))
            resolved_names = {s: ETF_NAMES.get(s, s) for s in symbols}
        names_map = names_for_symbols(db, symbols) if db is not None else resolved_names
        names_map = {s: resolved_names.get(s) or names_map.get(s, s) for s in symbols}
        method = body.get("method", "max_sharpe")
        if method not in MODEL_CATALOG:
            raise ValueError(f"不支持的优化方法 · {method}")
        lookback_days = int(body.get("lookback_days", 252) or 252)
        if not 20 <= lookback_days <= MAX_LOOKBACK_DAYS:
            raise ValueError(f"回看天数须在 20 至 {MAX_LOOKBACK_DAYS} 之间")
        series = body.get("series")
        if not series:
            series = await _load_series_from_market(request, symbols, lookback_days)
        dates, returns = returns_table(series, symbols)
        mu, cov = sample_moments(returns)
        rf = float(body.get("risk_free_rate", 0.0) or 0.0)
        w = _weights_for_method(method, mu, cov, symbols, body)
        weights_map = {s: float(w[i]) for i, s in enumerate(symbols)}
        metrics = portfolio_metrics(w, mu, cov, rf)
        metrics["var_cvar"] = historical_var_cvar(returns, w)

        rebalance = None
        if body.get("target_weights") is not None:
            target_weights = _valid_weight_map(body["target_weights"], symbols, "target_weights") or weights_map
        else:
            target_weights = weights_map
        current_weights = _valid_weight_map(body.get("current_weights"), symbols, "current_weights")
        prices = body.get("prices")
        if (current_weights is not None or body.get("holdings") is not None) and prices:
            rebalance = rebalance_plan(
                current_weights, target_weights, prices,
                portfolio_value=body.get("portfolio_value"),
                holdings=body.get("holdings"), cash=body.get("cash", 0.0),
                commission_rate=float(body.get("commission_rate", 0.0003) or 0.0003),
                min_fee=float(body.get("min_fee", 5.0) or 5.0),
                min_trade_value=float(body.get("min_trade_value", 1000.0) or 1000.0),
            )

        stress = None
        if body.get("scenarios"):
            stress = stress_test(weights_map, body["scenarios"])

        return {
            "method": method,
            "method_title": MODEL_CATALOG[method]["title"],
            "symbols": symbols,
            "names": names_map,
            "weights": weights_map,
            "sample_start": dates[0] if dates else None,
            "sample_end": dates[-1] if dates else None,
            "sample_sessions": len(dates),
            "expected_annual_returns": {s: float(mu[i]) for i, s in enumerate(symbols)},
            "covariance_matrix": cov.tolist(),
            "metrics": metrics,
            "frontier": efficient_frontier(mu, cov, rf),
            "rebalance": rebalance,
            "stress": stress,
        }
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    except Exception as exc:  # noqa: BLE001
        raise HTTPException(status_code=502, detail=f"组合优化计算失败：{exc}") from exc


@router.post("/rebalance", response_model=dict[str, Any])
async def rebalance_endpoint(request: Request):
    body = await body_for(request, "组合再平衡请求")
    def _fw_db_work():
        try:
            target_weights = body.get("target_weights") or {}
            current_weights = body.get("current_weights") or {}
            prices = body.get("prices") or {}
            if not target_weights or not prices:
                raise ValueError("必须提供 target_weights 和 prices")
            result = rebalance_plan(
                current_weights, target_weights, prices,
                portfolio_value=body.get("portfolio_value"),
                holdings=body.get("holdings"), cash=body.get("cash", 0.0),
                commission_rate=float(body.get("commission_rate", 0.0003) or 0.0003),
                min_fee=float(body.get("min_fee", 5.0) or 5.0),
                min_trade_value=float(body.get("min_trade_value", 1000.0) or 1000.0),
            )
            return result
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
    return await run_in_threadpool(_fw_db_work)


@router.post("/stress", response_model=dict[str, Any])
async def stress_endpoint(request: Request):
    body = await body_for(request, "组合压力测试请求")
    def _fw_db_work():
        try:
            weights = body.get("weights") or {}
            scenarios = body.get("scenarios") or []
            return {"results": stress_test(weights, scenarios)}
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
    return await run_in_threadpool(_fw_db_work)
