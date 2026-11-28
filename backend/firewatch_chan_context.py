"""Validate and summarize browser-generated Chan structures for a research request."""

import math
import re
from datetime import date, datetime

from firewatch_sources import normalize


LABELS = {
    "fractals": ("分型", "fractals"),
    "strokes": ("笔", "strokes"),
    "segments": ("线段候选", "candidate segments"),
    "zones": ("中枢参考（笔级重叠区）", "stroke-overlap zones"),
}


def timestamp(value):
    if not isinstance(value, str) or not re.fullmatch(r"\d{4}-\d\d-\d\d(?:T[0-9:+-]{5,16})?", value):
        raise ValueError("Invalid chart timestamp")
    (datetime.fromisoformat if "T" in value else date.fromisoformat)(value)
    return value


def price(value):
    if type(value) not in (int, float) or not 0 < value <= 1e12 or not math.isfinite(value):
        raise ValueError("Invalid chart price")
    return value


def pivot(value, *, fractal=False):
    keys = {"price", "time", "kind"} if fractal else {"price", "time"}
    if not isinstance(value, dict) or value.keys() != keys:
        raise ValueError("Invalid chart pivot")
    output = {"time": timestamp(value["time"]), "price": price(value["price"])}
    if fractal:
        if value["kind"] not in ("top", "bottom"):
            raise ValueError("Invalid chart fractal")
        output["kind"] = value["kind"]
    return output


def chart_context(value):
    if value is None:
        return None
    if not isinstance(value, dict) or value.keys() != {
        "symbol", "period", "adjustment", "start", "end", "candle_count", "last_close", "layers"
    }:
        raise ValueError("Invalid chart context shape")
    start, end = timestamp(value["start"]), timestamp(value["end"])
    count, layers = value["candle_count"], value["layers"]
    if (value["period"] not in ("day", "week", "month", "m15", "m30", "m60")
        or value["adjustment"] not in ("raw", "qfq") or start > end or type(count) is not int or not 1 <= count <= 1500
        or not isinstance(layers, dict) or not layers or layers.keys() - LABELS.keys()):
        raise ValueError("Invalid chart scope")
    result = {}
    for key, layer in layers.items():
        if not isinstance(layer, dict) or layer.keys() != {"count", "items"}:
            raise ValueError("Invalid chart layer")
        length, items = layer["count"], layer["items"]
        if type(length) is not int or not 0 <= length <= 1500 or not isinstance(items, list) or len(items) != min(length, 5):
            raise ValueError("Invalid chart layer size")
        entries = []
        for item in items:
            if not isinstance(item, dict):
                raise ValueError("Invalid chart item")
            if key == "fractals":
                entry = pivot(item, fractal=True)
                first = last = entry["time"]
            elif key == "zones" and item.keys() == {"start", "end", "low", "high"}:
                first, last = timestamp(item["start"]), timestamp(item["end"])
                low, high = price(item["low"]), price(item["high"])
                if low >= high:
                    raise ValueError("Invalid zone overlap")
                entry = {"start": first, "end": last, "low": low, "high": high}
            elif key in ("strokes", "segments") and item.keys() == {"from", "to"}:
                entry = {"from": pivot(item["from"]), "to": pivot(item["to"])}
                first, last = entry["from"]["time"], entry["to"]["time"]
            else:
                raise ValueError("Invalid chart item shape")
            if first > last or first > end or last < start or (key != "fractals" and first == last):
                raise ValueError("Chart item is outside the window")
            entries.append(entry)
        result[key] = {"count": length, "items": entries}
    return {"symbol": normalize(value["symbol"]), "period": value["period"], "adjustment": value["adjustment"],
            "start": start, "end": end, "candle_count": count, "last_close": price(value["last_close"]), "layers": result}


def chan_report(context, locale):
    zh = locale == "zh"
    name = "缠论图表复核" if zh else "Chan chart review"
    counts = " · ".join(f"{LABELS[key][0 if zh else 1]} {layer['count']}" for key, layer in context["layers"].items())
    periods = {"day": "日 K", "week": "周 K", "month": "月 K", "m15": "15 分钟", "m30": "30 分钟", "m60": "60 分钟"}
    period = periods[context["period"]] if zh else context["period"]
    adjustment = {"raw": "不复权", "qfq": "前复权"}[context["adjustment"]] if zh else context["adjustment"]
    lines = [f"## {name}", f"{context['symbol']} · {period} · {adjustment} · {context['start']} — {context['end']}", counts]
    for key, layer in context["layers"].items():
        if not layer["items"]:
            continue
        item = layer["items"][-1]
        if key == "fractals":
            kind = ({"top": "顶", "bottom": "底"}[item["kind"]] if zh else item["kind"])
            lines.append(f"- {'最近分型' if zh else 'Latest fractal'} · {kind} · {item['time']} · {item['price']:.6g}")
        elif key == "zones":
            close = context["last_close"]
            relation = ("区间上方" if close > item["high"] else "区间下方" if close < item["low"] else "区间内") if zh else (
                "above" if close > item["high"] else "below" if close < item["low"] else "inside")
            lines.append(f"- {'最近笔级重叠区' if zh else 'Latest stroke-overlap zone'} · {item['start']} — {item['end']} · "
                         f"{item['low']:.6g}–{item['high']:.6g} · "
                         f"{'窗口末根收盘' if zh else 'Window closing price'} {close:.6g} · {relation}")
        else:
            a, b = item["from"], item["to"]
            direction = ("向上" if b["price"] > a["price"] else "向下") if zh else ("up" if b["price"] > a["price"] else "down")
            lines.append(f"- {LABELS[key][0 if zh else 1]} · {direction} · {a['time']} {a['price']:.6g} → {b['time']} {b['price']:.6g}")
    lines.append("以上为传入的图表识别快照。复核时沿用该窗口、周期和复权口径，并关注后续 K 线是否改变末笔或重叠区。"
                 if zh else "This uses an attached chart snapshot. Recheck the same window and adjustment, then see whether later candles alter the last stroke or overlap.")
    return "\n".join(lines) + "\n\n"
