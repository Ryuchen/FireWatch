"""Condition checks run against the local warehouse.

The point of this module is honesty about coverage: a condition is only as good as the bars that
were actually stored, so every report carries the window it read, the row count, and the holes in
that window. Results are observations about price and volume — never a trading instruction.
"""
from typing import Any

import math
from datetime import date

from fastapi import APIRouter, HTTPException, Request

from firewatch_sources import INDEX_SYMBOLS, market_for, normalize
from starlette.concurrency import run_in_threadpool

router = APIRouter(prefix="/api/research")

MIN_LOOKBACK = 20     # a twenty-bar baseline is the shortest reference a breakout can be judged against
CONDITIONS = {"volume_breakout", "volume_fall"}
NOTE = "只作观察：本结果基于本机仓库已存储的日线，不构成交易指令。"


def _bar(value):
    """Keep only bars whose price and volume are usable numbers."""
    close, volume = value.get("close"), value.get("volume")
    if close is None or volume is None:
        return None
    try:
        close, volume = float(close), float(volume)
    except (TypeError, ValueError):
        return None
    if not math.isfinite(close) or not math.isfinite(volume) or close <= 0 or volume < 0:
        return None
    return {"date": value.get("time"), "close": close, "high": value.get("high"),
            "low": value.get("low"), "volume": volume}


def breakout_events(rows, lookback=MIN_LOOKBACK, volume_ratio=2.0, direction="up"):
    """放量突破 / 放量跌破: a bar whose close clears the reference window and whose volume is
    `volume_ratio` times the window average.

    `direction="up"` compares against the highest close in the window, `down` against the lowest.
    Raw warehouse rows are accepted; rows without a usable price or volume are skipped.
    """
    if lookback < MIN_LOOKBACK:
        return []
    usable = [bar for bar in (_bar(row) for row in rows) if bar]
    if len(usable) <= lookback:
        return []
    events = []
    for index in range(lookback, len(usable)):
        window = usable[index - lookback:index]
        reference = max(bar["close"] for bar in window) if direction == "up" else min(bar["close"] for bar in window)
        average = sum(bar["volume"] for bar in window) / len(window)
        bar = usable[index]
        if reference <= 0 or average <= 0:
            continue
        ratio = bar["volume"] / average
        cleared = bar["close"] > reference if direction == "up" else bar["close"] < reference
        if cleared and ratio >= volume_ratio:
            events.append({"date": bar["date"], "close": bar["close"], "volume": bar["volume"],
                           "volume_ratio": round(ratio, 2),
                           "move_pct": round((bar["close"] / reference - 1) * 100, 2)})
    return events


def report(store, symbol, condition, lookback, volume_ratio, start, end):
    """Read the stored bars for one window and state the result with its own coverage."""
    basis = "qfq"
    stored = store.rows(symbol, basis, start, end)
    rows = [bar for bar in (_bar(row) for row in stored) if bar]
    coverage = store.coverage(symbol, basis) or {}
    holes = store.gaps(symbol, basis, start, end)
    events = breakout_events(stored, lookback, volume_ratio,
                             "down" if condition == "volume_fall" else "up")
    hit_days = [event["date"] for event in events]
    return {"symbol": symbol, "condition": condition, "basis": basis,
            "parameters": {"lookback": lookback, "volume_ratio": volume_ratio},
            "window": {"start": start.isoformat(), "end": end.isoformat()},
            "coverage": {"first": coverage.get("first"), "last": coverage.get("last"),
                         "bars": len(rows), "stored_rows": coverage.get("rows"),
                         "provider": coverage.get("provider")},
            "holes": [{"from": begin, "to": finish} for begin, finish in holes],
            "events": events,
            "summary": {"count": len(events),
                        "avg_volume_ratio": round(sum(event["volume_ratio"] for event in events) / len(events), 2) if events else None,
                        "hit_days": hit_days,
                        "tested_bars": max(0, len(rows) - lookback)},
            "note": NOTE}


def _day(value, label):
    try:
        return date.fromisoformat(value)
    except ValueError as exc:
        raise HTTPException(422, f"{label} 应为 YYYY-MM-DD") from exc


@router.get("/backtest", response_model=dict[str, Any])
async def backtest(request: Request, symbol: str, condition: str = "volume_breakout",
                   lookback: int = MIN_LOOKBACK, volume_ratio: float = 2.0,
                   start: str | None = None, end: str | None = None):
    """条件验证：量价突破（up）与放量跌破（down），报告自带覆盖区间与缺口。"""
    def _body():
        store = getattr(request.app.state, "warehouse", None)
        if store is None:
            raise HTTPException(503, "本机行情仓库未启用")
        key = normalize(symbol)
        if key in INDEX_SYMBOLS or market_for(key) not in ("CN", "HK", "US"):
            raise HTTPException(422, "该标的暂未接入仓库日线")
        if condition not in CONDITIONS:
            raise HTTPException(422, "只支持 volume_breakout 与 volume_fall")
        if lookback < MIN_LOOKBACK or lookback > 250:
            raise HTTPException(422, "回看窗口应在 20 到 250 根之间")
        if not math.isfinite(volume_ratio) or volume_ratio < 1 or volume_ratio > 10:
            raise HTTPException(422, "放量倍数应在 1 到 10 之间")
        coverage = store.coverage(key, "qfq")
        if not coverage or not coverage.get("first"):
            raise HTTPException(404, "该标的的复权日线尚未回填")
        begin = _day(start, "起始日期") if start else date.fromisoformat(coverage["first"])
        finish = _day(end, "结束日期") if end else date.fromisoformat(coverage["last"])
        if finish < begin:
            raise HTTPException(422, "结束日期应不早于起始日期")
        return report(store, key, condition, lookback, volume_ratio, begin, finish)
    return await run_in_threadpool(_body)
