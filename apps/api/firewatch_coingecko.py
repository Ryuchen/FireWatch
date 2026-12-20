"""CoinGecko adapter: free cryptocurrency spot OHLC bars.

CoinGecko's public API needs no key for the ``/coins/{id}/ohlc`` endpoint.  It returns
[time, open, high, low, close] arrays in the requested vs-currency.  We keep a small
in-memory cache of CoinGecko coin IDs because the ``/coins/list`` call is large (~1 MB).
"""

from datetime import datetime, timedelta, timezone
from math import isfinite
from time import monotonic

import httpx

COIN_LIST_URL = "https://api.coingecko.com/api/v3/coins/list"
OHLC_URL = "https://api.coingecko.com/api/v3/coins/{id}/ohlc"
VS_CURRENCY = "usd"

# Common symbols that map directly; anything else is looked up via /coins/list.
_KNOWN_IDS = {
    "BTC": "bitcoin",
    "ETH": "ethereum",
    "SOL": "solana",
    "XRP": "ripple",
    "DOGE": "dogecoin",
    "ADA": "cardano",
    "DOT": "polkadot",
    "MATIC": "matic-network",
    "AVAX": "avalanche-2",
    "LINK": "chainlink",
    "LTC": "litecoin",
    "BCH": "bitcoin-cash",
    "UNI": "uniswap",
    "AAVE": "aave",
    "SUSHI": "sushi",
    "1INCH": "1inch",
}

_coin_id_cache = {}
_coin_list_fetched = 0.0
_COIN_LIST_TTL = 3600


def _looks_crypto(symbol: str):
    """Bare crypto tickers or crypto-pairs: BTC, BTC-USD, ETH_USDT, etc."""
    base = symbol.split("-")[0].split("_")[0].upper()
    quote = ""
    if "-" in symbol:
        quote = symbol.split("-", 1)[1].upper()
    elif "_" in symbol:
        quote = symbol.split("_", 1)[1].upper()
    if base in _KNOWN_IDS:
        return True
    if quote and quote in {"USD", "USDT", "USDC", "EUR", "GBP", "BTC", "ETH"}:
        return True
    return False


async def _coin_id(client: httpx.AsyncClient, symbol: str):
    """Map a symbol like 'BTC' or 'BTC-USD' to a CoinGecko coin id."""
    if not _looks_crypto(symbol):
        return None
    base = symbol.split("-")[0].split("_")[0].upper()
    if base in _KNOWN_IDS:
        return _KNOWN_IDS[base]
    now = monotonic()
    global _coin_list_fetched
    if not _coin_id_cache or now - _coin_list_fetched > _COIN_LIST_TTL:
        try:
            response = await client.get(COIN_LIST_URL, timeout=20,
                                        headers={"Accept": "application/json"})
            response.raise_for_status()
            payload = response.json()
            _coin_id_cache.clear()
            for item in payload:
                sym = (item.get("symbol") or "").upper()
                cid = item.get("id")
                if sym and cid:
                    _coin_id_cache[sym] = cid
            _coin_list_fetched = now
        except Exception:
            return None
    return _coin_id_cache.get(base)


# CoinGecko /ohlc returns daily granularity for >= 7 days; limit to daily period.
_DAYS = {"day": 365}


def _parse_ohlc(payload, cutoff):
    rows = []
    # Ensure we compare aware datetimes; store as naive UTC ISO string like other adapters.
    cutoff_aware = cutoff if cutoff.tzinfo else cutoff.replace(tzinfo=timezone.utc)
    for stamp, opening, high, low, close in payload:
        try:
            at = datetime.fromtimestamp(stamp / 1000, timezone.utc)
            if at > cutoff_aware:
                continue
            opening, high, low, close = float(opening), float(high), float(low), float(close)
        except (TypeError, ValueError):
            continue
        if not all(isfinite(v) for v in (opening, high, low, close)):
            continue
        if min(opening, low, close) <= 0 or low > min(opening, close) or high < max(opening, close):
            continue
        rows.append({
            "time": at.replace(tzinfo=None).isoformat(),
            "open": opening,
            "high": high,
            "low": low,
            "close": close,
            "volume": None,
        })
    return sorted(rows, key=lambda r: r["time"])


async def coingecko_bars(client: httpx.AsyncClient, symbol, period, adjustment, cutoff):
    """Fetch crypto OHLC from CoinGecko.

    Conforms to the BAR_CHANNELS contract: returns (rows, actual_adjustment, source_url).
    Only daily-like periods are supported; the API returns one bar per day for days >= 1.
    """
    coin_id = await _coin_id(client, symbol)
    if coin_id is None:
        return [], None, None
    days = _DAYS.get(period)
    if days is None:
        return [], None, None
    url = OHLC_URL.format(id=coin_id)
    try:
        response = await client.get(url, params={"vs_currency": VS_CURRENCY, "days": days},
                                    timeout=20, headers={"Accept": "application/json"})
        response.raise_for_status()
        rows = _parse_ohlc(response.json(), cutoff)
    except Exception:
        return [], None, None
    if not rows:
        return [], None, None
    return rows, "raw", f"coingecko://{coin_id}"
