"""Shared technical indicators, factor snapshots and declarative strategy templates."""

from copy import deepcopy
from math import isfinite, sqrt


FACTOR_CATALOG = (
    {"key": "ma5", "label": "MA5", "group": "趋势", "unit": "价格", "description": "5 日简单移动平均"},
    {"key": "ma10", "label": "MA10", "group": "趋势", "unit": "价格", "description": "10 日简单移动平均"},
    {"key": "ma20", "label": "MA20", "group": "趋势", "unit": "价格", "description": "20 日简单移动平均"},
    {"key": "ma_bullish", "label": "均线多头", "group": "趋势", "unit": "布尔", "description": "收盘价 > MA5 > MA10 > MA20"},
    {"key": "ema12", "label": "EMA12", "group": "趋势", "unit": "价格", "description": "12 日指数移动平均"},
    {"key": "ema26", "label": "EMA26", "group": "趋势", "unit": "价格", "description": "26 日指数移动平均"},
    {"key": "macd_dif", "label": "MACD DIF", "group": "趋势", "unit": "价格", "description": "EMA12 减 EMA26"},
    {"key": "macd_dea", "label": "MACD DEA", "group": "趋势", "unit": "价格", "description": "DIF 的 9 日指数移动平均"},
    {"key": "macd_hist", "label": "MACD 柱", "group": "趋势", "unit": "价格", "description": "2 × (DIF − DEA)"},
    {"key": "adx14", "label": "ADX14", "group": "趋势", "unit": "点", "description": "14 日平均趋向指数"},
    {"key": "roc5", "label": "ROC5", "group": "动量", "unit": "%", "description": "5 日价格变动率"},
    {"key": "roc20", "label": "ROC20", "group": "动量", "unit": "%", "description": "20 日价格变动率"},
    {"key": "rsi14", "label": "RSI14", "group": "动量", "unit": "点", "description": "Wilder 14 日相对强弱指标"},
    {"key": "kdj_k", "label": "KDJ K", "group": "动量", "unit": "点", "description": "9 日随机指标 K 值"},
    {"key": "kdj_d", "label": "KDJ D", "group": "动量", "unit": "点", "description": "K 值的 3 日平滑"},
    {"key": "kdj_j", "label": "KDJ J", "group": "动量", "unit": "点", "description": "3K − 2D"},
    {"key": "wr14", "label": "W%R14", "group": "动量", "unit": "%", "description": "14 日威廉指标"},
    {"key": "cci14", "label": "CCI14", "group": "动量", "unit": "点", "description": "14 日顺势指标"},
    {"key": "boll_middle", "label": "BOLL 中轨", "group": "波动", "unit": "价格", "description": "20 日简单移动平均"},
    {"key": "boll_upper", "label": "BOLL 上轨", "group": "波动", "unit": "价格", "description": "中轨加 2 倍总体标准差"},
    {"key": "boll_lower", "label": "BOLL 下轨", "group": "波动", "unit": "价格", "description": "中轨减 2 倍总体标准差"},
    {"key": "boll_width_pct", "label": "BOLL 带宽", "group": "波动", "unit": "%", "description": "上下轨差占中轨比例"},
    {"key": "atr14", "label": "ATR14", "group": "波动", "unit": "价格", "description": "Wilder 14 日真实波幅"},
    {"key": "atr14_pct", "label": "ATR14 占比", "group": "波动", "unit": "%", "description": "ATR14 占收盘价比例"},
    {"key": "rvol20", "label": "量比 20", "group": "量能", "unit": "倍", "description": "当日量除以前 20 日均量，不含当日"},
    {"key": "obv", "label": "OBV", "group": "量能", "unit": "股", "description": "按收盘涨跌方向累计成交量"},
    {"key": "obv_delta5", "label": "OBV 5 日变化", "group": "量能", "unit": "股", "description": "当前 OBV 与 5 日前差值"},
)

_STRATEGIES = {
    "breakout": {"label": "放量突破", "description": "收盘突破前高并由量能确认，跌回突破位或到期退出。", "parameters": {}},
    "ma_cross": {"label": "EMA 趋势交叉", "description": "DIF 新上穿零轴入场，跌破零轴或到期退出。",
                 "parameters": {"fast": {"label": "快速 EMA", "default": 12, "min": 2, "max": 100, "integer": True},
                                "slow": {"label": "慢速 EMA", "default": 26, "min": 3, "max": 200, "integer": True}}},
    "rsi_reversion": {"label": "RSI 均值回归", "description": "RSI 进入超卖区观察，回到中性区或到期退出。",
                      "parameters": {"period": {"label": "RSI 周期", "default": 14, "min": 2, "max": 50, "integer": True},
                                     "oversold": {"label": "超卖阈值", "default": 30, "min": 1, "max": 49},
                                     "exit_rsi": {"label": "回归阈值", "default": 50, "min": 50, "max": 99}}},
    "boll_reversion": {"label": "BOLL 均值回归", "description": "收盘跌破下轨观察，回到中轨或到期退出。",
                       "parameters": {"period": {"label": "BOLL 周期", "default": 20, "min": 5, "max": 100, "integer": True},
                                      "multiple": {"label": "标准差倍数", "default": 2, "min": .5, "max": 4}}},
}


def _numbers(values, period):
    if type(period) is not int or period < 1:
        raise ValueError("指标周期须为正整数")
    return values


def sma(values, period):
    _numbers(values, period)
    return [sum(values[index + 1 - period:index + 1]) / period if index + 1 >= period else None
            for index in range(len(values))]


def _smooth(values, period, alpha):
    count, seed, current = 0, 0, None
    result = []
    for value in values:
        if value is None:
            count, seed, current = 0, 0, None
            result.append(None)
            continue
        if count < period:
            seed += value
            count += 1
            if count < period:
                result.append(None)
                continue
            current = seed / period
        else:
            current += (value - current) * alpha
        result.append(current)
    return result


def ema(values, period):
    _numbers(values, period)
    return _smooth(values, period, 2 / (period + 1))


def _wilder(values, period):
    return _smooth(values, period, 1 / period)


def rsi(values, period=14):
    changes = [value - values[index - 1] if index else None for index, value in enumerate(values)]
    gains = _wilder([max(value, 0) if value is not None else None for value in changes], period)
    losses = _wilder([max(-value, 0) if value is not None else None for value in changes], period)
    return [None if gain is None else 50 if gain + losses[index] == 0 else gain / (gain + losses[index]) * 100
            for index, gain in enumerate(gains)]


def bollinger(values, period=20, multiple=2):
    middle = sma(values, period)
    upper, lower = [], []
    for index, center in enumerate(middle):
        if center is None:
            upper.append(None)
            lower.append(None)
            continue
        deviation = sqrt(sum((value - center) ** 2 for value in values[index + 1 - period:index + 1]) / period)
        upper.append(center + multiple * deviation)
        lower.append(center - multiple * deviation)
    return middle, upper, lower


def macd(values, fast=12, slow=26, signal=9):
    short, long = ema(values, fast), ema(values, slow)
    dif = [None if value is None or long[index] is None else value - long[index] for index, value in enumerate(short)]
    dea = ema(dif, signal)
    histogram = [None if value is None or dea[index] is None else 2 * (value - dea[index]) for index, value in enumerate(dif)]
    return dif, dea, histogram


def _movement(rows):
    result = []
    for index, row in enumerate(rows):
        if not index:
            result.append({"range": None, "positive": None, "negative": None})
            continue
        prior = rows[index - 1]
        up, down = row["high"] - prior["high"], prior["low"] - row["low"]
        result.append({"range": max(row["high"] - row["low"], abs(row["high"] - prior["close"]),
                                    abs(row["low"] - prior["close"])),
                       "positive": up if up > down and up > 0 else 0,
                       "negative": down if down > up and down > 0 else 0})
    return result


def atr(rows, period=14):
    return _wilder([row["range"] for row in _movement(rows)], period)


def _stochastic(rows, period):
    result = []
    for index, row in enumerate(rows):
        if index + 1 < period:
            result.append(None)
            continue
        sample = rows[index + 1 - period:index + 1]
        high, low = max(bar["high"] for bar in sample), min(bar["low"] for bar in sample)
        result.append(50 if high == low else (row["close"] - low) / (high - low) * 100)
    return result


def _roc(values, period):
    return [(value / values[index - period] - 1) * 100 if index >= period and values[index - period] > 0 else None
            for index, value in enumerate(values)]


def factor_snapshot(rows, *, fast=12, slow=26, rsi_period=14, boll_period=20, boll_multiple=2):
    """Calculate a point-in-time factor row using only the supplied completed bars."""
    closes = [row["close"] for row in rows]
    dif, dea, histogram = macd(closes, fast, slow)
    ma5, ma10, ma20 = sma(closes, 5), sma(closes, 10), sma(closes, 20)
    middle, upper, lower = bollinger(closes, boll_period, boll_multiple)
    atr_values = atr(rows)
    rsi_values = rsi(closes, rsi_period)
    raw_stochastic = _stochastic(rows, 9)
    k, d, kdj = 50, 50, []
    for value in raw_stochastic:
        if value is None:
            kdj.append({"k": None, "d": None, "j": None})
            continue
        k, d = (2 * k + value) / 3, (2 * d + k) / 3
        kdj.append({"k": k, "d": d, "j": 3 * k - 2 * d})
    obv, obv_values = 0, []
    for index, row in enumerate(rows):
        direction = 0 if not index else 1 if row["close"] > closes[index - 1] else -1 if row["close"] < closes[index - 1] else 0
        obv += (1 if not index else direction) * row["volume"]
        obv_values.append(obv)
    moves = _movement(rows)
    average_range = atr_values
    directional = {}
    for key in ("positive", "negative"):
        directional[key] = [None if value is None else 0 if average_range[index] == 0 else value / average_range[index] * 100
                            for index, value in enumerate(_wilder([move[key] for move in moves], 14))]
    dx = [None if value is None else 0 if value + directional["negative"][index] == 0
          else abs(value - directional["negative"][index]) / (value + directional["negative"][index]) * 100
          for index, value in enumerate(directional["positive"])]
    adx = _wilder(dx, 14)
    typical = [(row["high"] + row["low"] + row["close"]) / 3 for row in rows]
    cci = []
    for index, value in enumerate(typical):
        if index < 13:
            cci.append(None)
            continue
        sample = typical[index - 13:index + 1]
        center = sum(sample) / 14
        deviation = sum(abs(number - center) for number in sample) / 14
        cci.append(0 if deviation == 0 else (value - center) / (.015 * deviation))
    current = len(rows) - 1
    volumes = [row["volume"] for row in rows]
    prior_volume = volumes[-21:-1]
    close = closes[-1]
    return {"date": rows[-1]["date"], "close": close,
            "ma5": ma5[-1], "ma10": ma10[-1], "ma20": ma20[-1],
            "ma_bullish": all(value is not None for value in (ma5[-1], ma10[-1], ma20[-1]))
            and close > ma5[-1] > ma10[-1] > ma20[-1],
            "ema12": ema(closes, 12)[-1], "ema26": ema(closes, 26)[-1],
            "macd_dif": dif[-1], "macd_dea": dea[-1], "macd_hist": histogram[-1],
            "previous_macd_dif": dif[-2] if len(dif) > 1 else None,
            "strategy_macd_dif": dif[-1], "previous_strategy_macd_dif": dif[-2] if len(dif) > 1 else None,
            "roc5": _roc(closes, 5)[-1], "roc20": _roc(closes, 20)[-1], "rsi14": rsi(closes, 14)[-1],
            "strategy_rsi": rsi_values[-1], "kdj_k": kdj[-1]["k"], "kdj_d": kdj[-1]["d"], "kdj_j": kdj[-1]["j"],
            "wr14": None if _stochastic(rows, 14)[-1] is None else _stochastic(rows, 14)[-1] - 100,
            "cci14": cci[-1], "boll_middle": middle[-1], "boll_upper": upper[-1], "boll_lower": lower[-1],
            "strategy_boll_middle": middle[-1], "strategy_boll_lower": lower[-1],
            "boll_width_pct": (upper[-1] - lower[-1]) / middle[-1] * 100 if middle[-1] else None,
            "atr14": atr_values[-1], "atr14_pct": atr_values[-1] / close * 100 if atr_values[-1] is not None and close > 0 else None,
            "adx14": adx[-1],
            "rvol20": volumes[-1] / (sum(prior_volume) / 20)
            if len(prior_volume) == 20 and sum(prior_volume) > 0 else None,
            "obv": obv, "obv_delta5": obv_values[-1] - obv_values[-6] if len(obv_values) > 5 else None,
            "current_index": current}


def strategy_catalog():
    return deepcopy(_STRATEGIES)


def strategy_definition(raw):
    if raw is None:
        return {"template": "breakout", "parameters": {}}
    if not isinstance(raw, dict) or raw.keys() - {"template", "parameters"}:
        raise ValueError("策略模板结构无效")
    template = raw.get("template", "breakout")
    if template not in _STRATEGIES:
        raise ValueError("请选择有效的策略模板")
    values = raw.get("parameters", {})
    schema = _STRATEGIES[template]["parameters"]
    if not isinstance(values, dict) or values.keys() - schema.keys():
        raise ValueError("策略模板包含未知参数")
    parameters = {}
    for key, rule in schema.items():
        value = values.get(key, rule["default"])
        if type(value) not in (int, float) or not isfinite(value) or not rule["min"] <= value <= rule["max"]:
            raise ValueError(f"{rule['label']}须在 {rule['min']:g} 至 {rule['max']:g} 之间")
        if rule.get("integer") and type(value) is not int:
            raise ValueError(f"{rule['label']}须为整数")
        parameters[key] = value
    if template == "ma_cross" and parameters["fast"] >= parameters["slow"]:
        raise ValueError("快速 EMA 周期须小于慢速 EMA")
    if template == "rsi_reversion" and parameters["oversold"] >= parameters["exit_rsi"]:
        raise ValueError("超卖阈值须小于回归阈值")
    return {"template": template, "parameters": parameters}


def entry_signal(factors, strategy):
    template, parameters = strategy["template"], strategy["parameters"]
    if template == "ma_cross":
        dif = factors.get("strategy_macd_dif", factors.get("macd_dif"))
        previous = factors.get("previous_strategy_macd_dif", factors.get("previous_macd_dif"))
        if dif is None or previous is None:
            return False, "MACD 资料不足"
        reason = f"DIF 上穿零轴 · EMA{parameters['fast']}/EMA{parameters['slow']}"
        return (dif > 0 and previous <= 0, reason if dif > 0 and previous <= 0 else "未发生新的 DIF 上穿")
    if template == "rsi_reversion":
        value = factors.get("strategy_rsi", factors.get("rsi14"))
        period, threshold = parameters["period"], parameters["oversold"]
        if value is None:
            return False, f"RSI{period} 资料不足"
        return (value <= threshold, f"RSI{period} ≤ {threshold:g} · 超卖观察" if value <= threshold else f"RSI{period} 未进入超卖区")
    if template == "boll_reversion":
        close, lower = factors.get("close"), factors.get("strategy_boll_lower", factors.get("boll_lower"))
        if close is None or lower is None:
            return False, "BOLL 资料不足"
        return (close < lower, "收盘跌破 BOLL 下轨 · 均值回归观察" if close < lower else "收盘未跌破 BOLL 下轨")
    return False, "请使用放量突破入场规则"


def exit_signal(factors, strategy):
    template, parameters = strategy["template"], strategy["parameters"]
    if template == "ma_cross":
        dif = factors.get("strategy_macd_dif", factors.get("macd_dif"))
        return "DIF 跌破零轴" if dif is not None and dif < 0 else None
    if template == "rsi_reversion":
        value = factors.get("strategy_rsi", factors.get("rsi14"))
        return (f"RSI{parameters['period']} 回到 {parameters['exit_rsi']:g}"
                if value is not None and value >= parameters["exit_rsi"] else None)
    if template == "boll_reversion":
        close, middle = factors.get("close"), factors.get("strategy_boll_middle", factors.get("boll_middle"))
        return "收盘回到 BOLL 中轨" if close is not None and middle is not None and close >= middle else None
    return None
