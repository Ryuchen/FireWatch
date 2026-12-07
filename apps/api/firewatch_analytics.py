"""Deterministic, read-only China A-share indicators. Standard library only."""

from datetime import date, datetime, time, timedelta, timezone
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
from statistics import mean, median
from math import isfinite

CN = timezone(timedelta(hours=8), "Asia/Shanghai")
MA_PERIODS = (5, 10, 20, 30)
SESSION = ((time(9, 30), time(11, 30)), (time(13), time(15)))
FLOW_KEYS = ("super_large", "large", "medium", "small")


def _ts(value):
    dt = datetime.fromisoformat(value) if isinstance(value, str) else value
    if not isinstance(dt, datetime):
        raise ValueError("time must be an ISO datetime")
    return dt.astimezone(CN) if dt.tzinfo is not None else dt.replace(tzinfo=CN)


def _num(value, field):
    if isinstance(value, bool):
        raise ValueError(f"{field} must be numeric")
    try:
        v = float(value)
    except (ValueError, TypeError, OverflowError) as exc:
        raise ValueError(f"{field} must be numeric") from exc
    if not isfinite(v):
        raise ValueError(f"{field} must be finite")
    return v


def _unique_times(rows, as_of, source_minutes):
    cutoff = _ts(as_of) if as_of is not None else datetime.now(CN)
    values = {}
    for row in rows:
        dt = _ts(row["time"])
        if dt > cutoff:
            continue
        if dt.second or dt.microsecond:
            raise ValueError("bar timestamp must be aligned to a minute")
        if not any((offset := (dt - datetime.combine(dt.date(), start, CN)).total_seconds()) > 0
                   and dt.timetz().replace(tzinfo=None) <= end and offset % (60 * source_minutes) == 0
                   for start, end in SESSION):
            continue   # Opening auction, lunch, and after-hours are not regular bars.
        if dt in values and values[dt] != row:
            if {k:v for k,v in values[dt].items() if k != "time"} != {k:v for k,v in row.items() if k != "time"}:
                raise ValueError(f"conflicting duplicate at {dt.isoformat()}")
        values[dt] = row
    return values, cutoff


def _bar(row):
    a = {k: _num(row[k], k) for k in ("open", "high", "low", "close", "volume")}
    if a["low"] <= 0 or a["volume"] < 0 or not a["low"] <= min(a["open"], a["close"]) <= max(a["open"], a["close"]) <= a["high"]:
        raise ValueError("invalid OHLCV bar")
    return a


def _windows(d, count, step, cutoff):
    for start, end in SESSION:
        a, b = datetime.combine(d, start, CN), datetime.combine(d, end, CN)
        for i in range(count, int((b-a).total_seconds())//(60*step)+1, count):
            t = a + timedelta(minutes=i*step)
            if t <= cutoff:
                yield ([a+timedelta(minutes=step*j) for j in range(i-count+1,i+1)],
                       a + timedelta(minutes=(i-count)*step))


def _intraday_history(input_bars, days, first_timestamp, period, cutoff):
    history = []
    for day in days:
        for slots, start in _windows(day, period // 15, 15, cutoff):
            if slots[-1] < first_timestamp:
                continue
            if any(stamp not in input_bars for stamp in slots):
                history.append((slots[-1], None))
                continue
            bars = [input_bars[stamp] for stamp in slots]
            history.append((slots[-1], {
                "time": slots[-1].isoformat(), "start": start.isoformat(),
                "open": bars[0]["open"], "high": max(bar["high"] for bar in bars),
                "low": min(bar["low"] for bar in bars), "close": bars[-1]["close"],
                "volume": sum(bar["volume"] for bar in bars),
            }))
    return history


def _same_clock_volume(input_bars, days, cutoff):
    if not time(9, 30) <= cutoff.time() < time(15):
        return None
    today = cutoff.date()
    clock = [slots[-1].time() for slots, _ in _windows(today, 1, 15, cutoff)]
    if not clock:
        return None

    def complete(day):
        bars = [input_bars.get(datetime.combine(day, hm, CN)) for hm in clock]
        return bars if all(bar is not None for bar in bars) else []

    current = complete(today)
    if not current:
        return None
    previous = [sum(bar["volume"] for bar in bars)
                for day in [day for day in days if day < today][-20:]
                if (bars := complete(day))]
    amount = sum(bar["volume"] for bar in current)
    average = mean(previous) if previous else None
    return {"time": datetime.combine(today, clock[-1], CN).isoformat(),
            "volume": amount, "previous_mean_volume": average, "sample_count": len(previous),
            "relative_volume": amount / average if average else None,
            "observed_high": max(bar["high"] for bar in current)}


def _alignment(closes):
    averages = {period: mean(closes[-period:]) for period in MA_PERIODS}
    stack = [closes[-1], *averages.values()]
    return all(left > right for left, right in zip(stack, stack[1:])), averages


def _crossover_study(history, days):
    window = days[-15:]
    pairs = [(a, b) for i, a in enumerate(MA_PERIODS) for b in MA_PERIODS[i + 1:]]
    crosses = {f"MA{a}/MA{b}": 0 for a, b in pairs}
    episodes, censored = [], []
    closes, previous, active = [], None, None
    coverage = 0
    for stamp, bar in history:
        in_window = stamp.date() in window
        if bar is None:
            closes.clear()
            previous = None
            if active is not None:
                censored.append({"start": active["start"], "reason": "gap"})
                active = None
            continue
        closes.append(bar["close"])
        if len(closes) < 30:
            continue
        strict, ma = _alignment(closes)
        if in_window and previous is not None:
            coverage += 1
            for a, b in pairs:
                if previous[1][a] <= previous[1][b] and ma[a] > ma[b]:
                    crosses[f"MA{a}/MA{b}"] += 1
        if active is not None:
            item = active
            item["bars"] += 1
            item["days"].add(stamp.date())
            item["high"] = max(item["high"], bar["high"])
            item["low"] = min(item["low"], bar["low"])
            if not strict:
                entry = item["entry"]
                episodes.append({
                    "start": item["start"], "end": stamp.isoformat(), "bars": item["bars"],
                    "sessions": len(item["days"]), "close_return": bar["close"] / entry - 1,
                    "mfe": item["high"] / entry - 1, "mae": item["low"] / entry - 1,
                })
                active = None
        if in_window and strict and previous is not None and not previous[0]:
            active = {"start": stamp.isoformat(), "entry": bar["close"], "bars": 0,
                      "days": {stamp.date()}, "high": bar["close"], "low": bar["close"]}
        previous = strict, ma
    if active is not None:
        censored.append({"start": active["start"], "reason": "open"})
    return {"dates": [day.isoformat() for day in window], "comparable_bars": coverage,
            "crosses": crosses, "episodes": episodes, "censored": censored}


def analyze_intraday(rows, as_of=None, *, study=False, trading_dates=None):
    """Analyze strict close > MA5 > MA10 > MA20 > MA30 without spanning lunch.

    Input rows are completed 15m bars keyed by end time (09:45 ... 11:30,
    13:15 ... 15:00). Output preserves the last complete bar and separately
    identifies a candidate interval for which history is missing. Moving means
    are withheld if a known gap exists in the needed trailing bar window.
    """
    raw, cutoff = _unique_times(rows, as_of, 15)
    input_bars = {t:_bar(row) for t,row in raw.items()}
    supplied = {date.fromisoformat(day) for day in trading_dates} if trading_dates is not None else None
    days = sorted({stamp.date() for stamp in raw})
    if days and supplied is not None:
        days = sorted(set(days) | {day for day in supplied if days[0] <= day <= cutoff.date()})
    first_timestamp = min(raw) if raw else None
    result = {}
    for period in (15,30,60):
        history = _intraday_history(input_bars, days, first_timestamp, period, cutoff)
        latest = history[-1] if history else (None,None)
        last_bar = next((v for _,v in reversed(history) if v), None)
        out = {"last_bar": last_bar, "candidate_end": latest[0].isoformat() if latest[0] else None,
               "complete_bars": sum(v is not None for _,v in history),
               "ma": {}, "strict_multihead": None, "golden_crosses": None,
               "status": "insufficient_history"}
        if latest[0] is not None and latest[1] is None:
            out["status"] = "missing_latest_interval"
        elif latest[1] is not None:
            for n in MA_PERIODS:
                trailing = history[-n:]
                if len(trailing)==n and all(v is not None for _,v in trailing):
                    out["ma"][f"MA{n}"] = mean(v["close"] for _,v in trailing)
            if len(out["ma"]) == len(MA_PERIODS):
                v = [latest[1]["close"], *(out["ma"][f"MA{n}"] for n in MA_PERIODS)]
                out.update(status="ready", strict_multihead=all(a > b for a, b in zip(v, v[1:])))
                if len(history) >= max(MA_PERIODS)+1 and all(b is not None for _,b in history[-31:]):
                    prev = {n:mean(b["close"] for _,b in history[-n-1:-1]) for n in MA_PERIODS}
                    out["golden_crosses"] = [
                        f"MA{a}/MA{b}"
                        for i,a in enumerate(MA_PERIODS) for b in MA_PERIODS[i+1:]
                        if prev[a] <= prev[b] and out["ma"][f"MA{a}"] > out["ma"][f"MA{b}"]
                    ]
        if study:
            out["crossover_study"] = _crossover_study(history, days)
        result[str(period)] = out
    states = [v["strict_multihead"] for v in result.values()]
    dates = {v["last_bar"]["time"][:10] for v in result.values() if v["last_bar"]}
    return {"as_of": cutoff.isoformat(), "intervals": result,
            "consensus": None if len(dates) != 1 or any(v is None for v in states) else all(states),
            "same_clock": _same_clock_volume(input_bars, days, cutoff),
            "calendar_supplied": trading_dates is not None}


def _days(rows):
    out = {}
    for raw in rows:
        d = date.fromisoformat(raw["date"]).isoformat()
        if d in out and out[d] != raw:
            raise ValueError(f"conflicting duplicate on {d}")
        out[d] = raw
    return list(sorted(out.items()))


def _tick(value):
    _num(value, "price")
    try:
        val = Decimal(str(value))
        if val <= 0:
            raise ValueError("price must be positive")
        result = val.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        if result != val:
            raise ValueError("limit counts require unadjusted prices on exact exchange ticks")
        return result
    except InvalidOperation as exc:
        raise ValueError("invalid price precision") from exc


def limit_streak(rows, trading_dates=None):
    """Use only exchange/vendor-supplied unadjusted daily upper limits.

    Pass exchange session dates for the expected window, so missing/suspended
    dates break the count. A recent suffix with missing limits is incomplete,
    not a verified zero. Touching intraday never counts.
    """
    ds = dict(_days(rows))
    calendar = sorted(set(date.fromisoformat(x).isoformat() for x in trading_dates)) if trading_dates is not None else list(ds)
    count = 0
    last = calendar[-1] if calendar else None
    complete = True
    for day in reversed(calendar):
        r = ds.get(day)
        if r is None or r.get("close") is None or (r.get("limit_up") is None and not r.get("no_price_limit")):
            complete = False
            break
        if r.get("no_price_limit") or _tick(r["close"]) != _tick(r["limit_up"]):
            break
        count += 1
    return {"as_of": last, "verified_consecutive_boards": count if count or complete and last else None,
            "complete": complete and bool(last), "calendar_supplied": trading_dates is not None}


def daily_breakout(rows, window=20, relative_volume=1.5):
    """Closing-price breakout of prior high with prior-only volume benchmark.

    Historical outcomes are research observations, not tradable returns; latest
    row is never assigned a future outcome. Acceptance means next three
    available closing sessions exceed the original breakout level.
    """
    if not isinstance(window,int) or window < 1:
        raise ValueError("window must be a positive integer")
    relative_volume = _num(relative_volume, "relative_volume")
    if relative_volume <= 0:
        raise ValueError("relative volume threshold must be positive")
    series = [(t,_bar(v)) for t,v in _days(rows)]
    next_session_high = max(bar["high"] for _, bar in series[-window:]) if len(series) >= window else None
    if len(series)<=window:
        return {"status":"insufficient_history", "window":window, "latest":None, "history":[],
                "next_session_high": next_session_high}
    states = []
    for i in range(window, len(series)):
        t,b = series[i]
        base = series[i-window:i]
        high = max(x["high"] for _,x in base)
        vol = mean(x["volume"] for _,x in base)
        rv = b["volume"]/vol if vol else None
        crossed = b["close"]>high
        states.append((i, {"date":t, "close":b["close"], "prior_high":high, "relative_volume":rv,
                           "close_breakout":crossed, "volume_confirmed": crossed and rv is not None and rv>=relative_volume}))
    history = []
    for j,(i,out) in enumerate(states):
        if not out["volume_confirmed"] or j and states[j-1][1]["close_breakout"] or i+3>=len(series):
            continue
        fwd = series[i+1:i+4]
        c = out["close"]
        history.append({"date":out["date"], "return_3d":fwd[-1][1]["close"]/c-1,
                        "min_low_3d":min(b["low"] for _,b in fwd)/c-1,
                        "close_held_3d":all(b["close"]>out["prior_high"] for _,b in fwd)})
    return {"status":"ready","window":window,"latest":states[-1][1], "history":history,
            "next_session_high": next_session_high,
            "historical_summary":{"count":len(history),
                                  "median_return_3d":median(x["return_3d"] for x in history) if history else None,
                                  "median_min_low_3d":median(x["min_low_3d"] for x in history) if history else None,
                                  "hold_rate_3d":mean(x["close_held_3d"] for x in history) if history else None}}


def aggregate_flows(rows, as_of=None, cumulative=True):
    """Signed order-size flows in source units; not beneficial-owner activity.

    Accept regular-session 1m end stamps (09:31..11:30 / 13:01..15:00).
    Daily cumulative feeds carry the morning endpoint across lunch; the next
    date starts at an independent zero. Missing minutes produce null buckets
    only when necessary for the data type.
    """
    raw, cutoff = _unique_times(rows, as_of, 1)
    cooked = {t:{k:_num(row[k],k) for k in FLOW_KEYS} for t,row in raw.items()}
    days = sorted({t.date() for t in raw})
    result = {}
    for n in (15,30,60):
        intervals = []
        for d in days:
            for slots,start in _windows(d,n,1,cutoff):
                end = slots[-1]
                if cumulative:
                    if start.time() == time(9,30):
                        anchor = {k:0 for k in FLOW_KEYS}
                    elif start.time() == time(13):
                        anchor = cooked.get(datetime.combine(d,time(11,30),CN))
                    else:
                        anchor = cooked.get(start)
                    last = cooked.get(end)
                    amounts = {k:last[k]-anchor[k] for k in FLOW_KEYS} if anchor is not None and last is not None else None
                else:
                    amounts = {k:sum(cooked[t][k] for t in slots) for k in FLOW_KEYS} if all(t in cooked for t in slots) else None
                if amounts is not None:
                    amounts["main"] = amounts["super_large"]+amounts["large"]
                intervals.append({"start":start.isoformat(),"end":end.isoformat(),"net":amounts})
        result[str(n)] = intervals
    return {"as_of":cutoff.isoformat(), "cumulative_input":bool(cumulative), "intervals":result}
