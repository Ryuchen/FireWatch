"""FRED adapter: free U.S. macroeconomic time-series observations.

The Federal Reserve Economic Data (FRED) API serves series such as GDP, CPIAUCSL,
UNRATE and DFF.  A free API key is recommended but not strictly required for low-volume
use; supply it via the ``FRED_API_KEY`` environment variable.

We expose FRED as a daily bar provider for symbols prefixed with ``FRED:`` so the
existing chart UI can render macro series without a new endpoint type.
"""

import os
from datetime import datetime, timedelta
from math import isfinite

import httpx

FRED_OBS = "https://api.stlouisfed.org/fred/series/observations"
# Default demo key allows very limited access; deployments should set FRED_API_KEY.
_FRED_DEMO_KEY = "0123456789abcdef0123456789abcdef"


def _fred_api_key():
    return os.environ.get("FRED_API_KEY") or _FRED_DEMO_KEY


def _fred_series_id(symbol):
    if symbol.startswith("FRED:"):
        return symbol[5:].strip().upper()
    return None


def _parse_observations(payload, cutoff):
    rows = []
    for item in payload.get("observations") or []:
        try:
            at = datetime.fromisoformat(item["date"])
            value = float(item["value"])
        except (TypeError, ValueError, KeyError):
            continue
        if not isfinite(value):
            continue
        if at.date() > cutoff.date():
            continue
        rows.append({
            "time": datetime.combine(at.date(), datetime.min.time()).isoformat(),
            "open": value,
            "high": value,
            "low": value,
            "close": value,
            "volume": 0,
        })
    return sorted(rows, key=lambda r: r["time"])


async def fred_bars(client: httpx.AsyncClient, symbol, period, adjustment, cutoff):
    """Fetch FRED macro observations as daily bars for ``FRED:<series_id>`` symbols.

    Conforms to the BAR_CHANNELS contract: returns (rows, actual_adjustment, source_url).
    Only ``day`` period is supported; weekly/monthly macro series are returned as their
    native observation frequency but the adapter labels the basis as ``raw``.
    """
    series_id = _fred_series_id(symbol)
    if series_id is None:
        return [], None, None
    if period != "day":
        return [], None, None
    end_day = cutoff.date() if isinstance(cutoff, datetime) else cutoff
    start_day = end_day - timedelta(days=365 * 20)
    url = FRED_OBS
    try:
        response = await client.get(url, params={
            "series_id": series_id,
            "api_key": _fred_api_key(),
            "file_type": "json",
            "observation_start": start_day.isoformat(),
            "observation_end": end_day.isoformat(),
            "sort_order": "asc",
        }, timeout=30, headers={"Accept": "application/json"})
        response.raise_for_status()
        rows = _parse_observations(response.json(), cutoff)
    except Exception:
        return [], None, None
    if not rows:
        return [], None, None
    return rows, "raw", f"fred://{series_id}"
