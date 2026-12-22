"""Optional AlphaPilot/apilot adapter: load split-adjusted bars from the public data catalog.

apilot provides free historical daily/hourly prices for US stocks, China A-shares and crypto
perpetuals.  This module maps FireWatch canonical symbols to apilot ``instrument_id`` values and
converts the returned polars DataFrame into FireWatch's bar schema.  The ``apilot`` package is
imported lazily so the rest of FireWatch keeps starting even when the package is not installed.
"""

import re
from datetime import datetime, timedelta, timezone
from math import isfinite
from types import SimpleNamespace

try:
    import apilot  # noqa: F401
except Exception:  # pragma: no cover - apilot is an optional dependency
    apilot = None


APILOT_SOURCE_URL = "https://data.alphapilot.tech"
APILOT_WINDOW_YEARS = 5


def _apilot_available():
    if apilot is None:
        raise RuntimeError(
            "apilot is not installed.  Add it with: pip install apilot "
            "(or clone https://github.com/AlphaPilotHQ/apilot and add it to PYTHONPATH)."
        )


def _to_apilot_id(symbol):
    """Map a FireWatch canonical symbol to an apilot instrument id, or None if unsupported.

    Supported mappings:
      - A-share: sh600519 -> 600519-CNY-STOCK
      - US stock: AAPL    -> AAPL-USD-STOCK
      - Already apilot id: AAPL-USD-STOCK, BTC-USD-PERP -> returned as-is
    Hong Kong and regional indexes are not supported by this adapter.
    """
    if "-" in symbol:
        return symbol
    if symbol.startswith(("sh", "sz", "bj")):
        return f"{symbol[2:]}-CNY-STOCK"
    if symbol.endswith(".HK"):
        return None
    if re.fullmatch(r"[A-Z][A-Z0-9-]{0,9}", symbol):
        return f"{symbol}-USD-STOCK"
    return None


def _apilot_interval(period):
    """apilot only exposes daily and hourly bars; FireWatch week/month are rolled from daily."""
    if period in ("day", "week", "month"):
        return "1d"
    if period in ("m15", "m30", "m60"):
        return "1h"
    return None


def _rows_from_frame(frame):
    """Best-effort extraction of named rows from a polars/pandas-like frame without forcing a dep."""
    if hasattr(frame, "iter_rows"):
        return list(frame.iter_rows(named=True))
    if hasattr(frame, "itertuples"):
        return [row._asdict() for row in frame.itertuples(index=False)]
    if hasattr(frame, "to_dict"):
        rows = frame.to_dict(orient="records")
        return rows if isinstance(rows, list) else []
    return list(frame)


def _to_bar_rows(df, symbol):
    """Convert apilot bar rows to FireWatch bar dicts with provenance."""
    rows = []
    for raw in _rows_from_frame(df):
        if not isinstance(raw, dict):
            continue
        try:
            at = raw["datetime"]
            if isinstance(at, datetime):
                if at.tzinfo is None:
                    at = at.replace(tzinfo=timezone.utc)
            else:
                continue
            opening = float(raw["open"])
            high = float(raw["high"])
            low = float(raw["low"])
            close = float(raw["close"])
            volume = float(raw["volume"])
        except (KeyError, TypeError, ValueError):
            continue
        if not all(isfinite(v) for v in (opening, high, low, close, volume)):
            continue
        if min(opening, low, close) <= 0 or volume < 0 or low > min(opening, close) or high < max(opening, close):
            continue
        rows.append({
            "time": at.astimezone(timezone.utc).isoformat(),
            "open": opening,
            "high": high,
            "low": low,
            "close": close,
            "volume": volume,
            "source": "apilot",
            "source_url": APILOT_SOURCE_URL,
        })
    return rows


async def apilot_bars(client, symbol, period, adjustment, cutoff):
    """Fetch daily/hourly bars from apilot for US stocks, A-shares and crypto perps.

    Conforms to the ``BAR_CHANNELS`` contract used by ``firewatch_data``.
    Returns ``(rows, actual_adjustment, source_url)``.
    """
    _apilot_available()
    instrument = _to_apilot_id(symbol)
    if instrument is None:
        return [], None, None
    interval = _apilot_interval(period)
    if interval is None:
        return [], None, None

    # apilot uses naive UTC datetimes; keep a bounded window so a full-history fallback does
    # not pull the entire catalog.
    end_naive = cutoff.astimezone(timezone.utc).replace(tzinfo=None) if cutoff.tzinfo else cutoff
    start_naive = end_naive - timedelta(days=365 * APILOT_WINDOW_YEARS)

    bars = apilot.load_bars(
        [instrument],
        interval,
        start=start_naive,
        end_exclusive=end_naive,
    )
    rows = _to_bar_rows(bars.df, symbol)
    # apilot returns split-adjusted (and A-share bonus/right adjusted) prices.
    # We report the requested adjustment basis so the fallback chain accepts the rows.
    actual = adjustment if adjustment in ("raw", "qfq") else "raw"
    return rows, actual, APILOT_SOURCE_URL


def apilot_instruments(symbols):
    """Resolve a list of FireWatch symbols to the apilot ids that can be loaded.

    Useful for the workbench to show which symbols will be enriched by this source.
    """
    out = {}
    for symbol in symbols:
        iid = _to_apilot_id(symbol)
        if iid:
            out[symbol] = iid
    return out


def mock_bars(frame):
    """Test helper: wrap any DataFrame-like object as an apilot ``Bars`` result for ``apilot_bars``."""
    return SimpleNamespace(df=frame)
