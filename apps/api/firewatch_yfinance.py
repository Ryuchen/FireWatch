"""yfinance adapter: free daily/weekly/monthly bars via the yfinance library.

yfinance wraps Yahoo Finance and is installed as a normal dependency.  Its network calls are
synchronous, so every query runs inside asyncio.to_thread.  It supports split/dividend-adjusted
prices (auto_adjust=True), giving us a qfq-compatible channel for US, HK and other Yahoo markets.
"""

import asyncio
from datetime import datetime, timedelta
from math import isfinite

import httpx

from firewatch_sources import cnkey, market_for

try:
    import yfinance as yf
except Exception:  # pragma: no cover - yfinance is a required dependency for this adapter
    yf = None

YF_WINDOW_YEARS = 10


_YF_PERIODS = {"day": "1d", "week": "1wk", "month": "1mo"}


def _yf_ticker(symbol):
    """Canonical FireWatch symbol to yfinance ticker."""
    if symbol.startswith("^"):
        return None
    if cnkey(symbol):
        return f"{symbol[2:]}.{'SS' if symbol.startswith('sh') else 'SZ'}"
    if market_for(symbol) in {"US", "HK", "JP", "KR", "SG"} or symbol.endswith((".SI", ".TO", ".L", ".F")):
        return symbol
    return None


def _fetch_bars(symbol, start_date, end_date, period, adjustment):
    """Blocking yfinance query; executed in a worker thread."""
    if yf is None:
        raise RuntimeError("yfinance is not installed. Add it with: uv pip install yfinance")
    ticker = _yf_ticker(symbol)
    if ticker is None:
        return []
    interval = _YF_PERIODS.get(period)
    if interval is None:
        return []
    # yfinance end date is exclusive; add one day so the cutoff day is included.
    t = yf.Ticker(ticker)
    df = t.history(start=start_date, end=end_date + timedelta(days=1), interval=interval,
                   auto_adjust=(adjustment != "raw"), actions=False, raise_errors=True)
    rows = []
    for ts, record in df.iterrows():
        try:
            at = ts.to_pydatetime().replace(tzinfo=None)
            if at.date() < start_date or at.date() > end_date:
                continue
            opening, high, low, close = float(record["Open"]), float(record["High"]), float(record["Low"]), float(record["Close"])
            volume = float(record["Volume"])
        except (TypeError, ValueError, KeyError):
            continue
        if not all(isfinite(v) for v in (opening, high, low, close, volume)):
            continue
        if min(opening, low, close) <= 0 or low > min(opening, close) or high < max(opening, close) or volume < 0:
            continue
        rows.append({
            "time": datetime.combine(at.date(), datetime.min.time()).isoformat(),
            "open": opening,
            "high": high,
            "low": low,
            "close": close,
            "volume": volume,
        })
    return rows


async def yfinance_bars(client: httpx.AsyncClient, symbol, period, adjustment, cutoff):
    """Fetch daily/weekly/monthly bars from yfinance.

    Conforms to the BAR_CHANNELS contract: returns (rows, actual_adjustment, source_url).
    Supports ``raw`` and ``qfq`` bases; ``hfq`` is treated as unsupported and returns empty.
    """
    if yf is None or _yf_ticker(symbol) is None or adjustment == "hfq":
        return [], None, None
    if period not in _YF_PERIODS:
        return [], None, None
    end_day = cutoff.date() if isinstance(cutoff, datetime) else cutoff
    start_day = end_day - timedelta(days=365 * YF_WINDOW_YEARS)
    try:
        rows = await asyncio.to_thread(_fetch_bars, symbol, start_day, end_day, period, adjustment)
    except Exception:
        return [], None, None
    if not rows:
        return [], None, None
    actual = "qfq" if adjustment != "raw" else "raw"
    return rows, actual, f"yfinance://{_yf_ticker(symbol)}"
