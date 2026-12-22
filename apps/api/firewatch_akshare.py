"""AkShare adapter: free A-share daily bars from the open-source akshare library.

AkShare is installed as a normal dependency.  Its functions are synchronous and may perform
network I/O, so every call runs inside asyncio.to_thread.  Only mainland A-shares are supported.

This adapter uses AkShare's Sina-history interface (`stock_zh_a_hist_sina`) because the
Eastmoney interface (`stock_zh_a_hist_em`) is aggressively rate-limited per IP.  The Sina
interface returns unadjusted OHLCV, so this provider only answers ``adjustment="raw"``.
"""

import asyncio
from datetime import datetime, timedelta
from math import isfinite

try:
    import akshare as ak
except Exception:  # pragma: no cover - akshare is a required dependency for this adapter
    ak = None

AKSHARE_WINDOW_YEARS = 5


def _akshare_available():
    if ak is None:
        raise RuntimeError("akshare is not installed. Add it with: uv pip install akshare")


def _akshare_code(symbol):
    """Keep the exchange prefix: sh600519 -> sh600519; bj430047 -> bj430047."""
    if len(symbol) == 8 and symbol[:2] in ("sh", "sz", "bj") and symbol[2:].isdigit():
        return symbol
    return None


_AK_PERIODS = {"day": "daily", "week": "weekly", "month": "monthly"}


def _fetch_daily(symbol, start_date, end_date, period):
    """Blocking AkShare query; executed in a worker thread."""
    _akshare_available()
    code = _akshare_code(symbol)
    if code is None:
        return []
    ak_period = _AK_PERIODS.get(period)
    if ak_period is None:
        return []
    df = ak.stock_zh_a_hist_sina(symbol=code, period=ak_period)
    rows = []
    for record in df.itertuples(index=False):
        try:
            at = datetime.fromisoformat(str(record[0])).date()
            if at < start_date or at > end_date:
                continue
            opening, high, low, close = float(record[1]), float(record[2]), float(record[3]), float(record[4])
            volume, amount = float(record[5]), float(record[6])
        except (TypeError, ValueError, IndexError):
            continue
        if not all(isfinite(v) for v in (opening, high, low, close, volume)):
            continue
        if min(opening, low, close) <= 0 or low > min(opening, close) or high < max(opening, close) or volume < 0:
            continue
        rows.append({
            "time": datetime.combine(at, datetime.min.time()).isoformat(),
            "open": opening,
            "high": high,
            "low": low,
            "close": close,
            "volume": volume,
            "amount": amount,
        })
    return rows


async def akshare_bars(client, symbol, period, adjustment, cutoff):
    """Fetch A-share daily/weekly/monthly bars from AkShare.

    Conforms to the BAR_CHANNELS contract: returns (rows, actual_adjustment, source_url).
    The Sina-backed interface only provides unadjusted prices, so this provider answers
    ``raw`` basis only; callers requesting ``qfq`` will receive raw rows and the UI will
    label the provenance accordingly.
    """
    if ak is None or _akshare_code(symbol) is None:
        return [], None, None
    if period not in _AK_PERIODS:
        return [], None, None
    end_day = cutoff.date() if isinstance(cutoff, datetime) else cutoff
    start_day = end_day - timedelta(days=365 * AKSHARE_WINDOW_YEARS)
    try:
        rows = await asyncio.to_thread(_fetch_daily, symbol, start_day, end_day, period)
    except Exception:
        return [], None, None
    if not rows:
        return [], None, None
    return rows, "raw", f"akshare://{_akshare_code(symbol)}"
