"""Binance adapter: crypto spot quotes via 24hr ticker (batch with per-pair fallback) and OHLCV klines."""

import asyncio
import json
from datetime import datetime, timezone

from firewatch_adapters.ports import MarketDataAdapter

BINANCE_TICKER_URL = "https://api.binance.com/api/v3/ticker/24hr"
BINANCE_KLINE_URL = "https://api.binance.com/api/v3/klines"
_INTERVAL_MAP = {
    "day": "1d", "1d": "1d",
    "week": "1w", "1wk": "1w",
    "m5": "5m", "5m": "5m",
    "m15": "15m", "15m": "15m",
    "m60": "1h", "1h": "1h", "60m": "1h",
    "4h": "4h",
}


def parse_binance_ticker(item, canonical_symbol, name=""):
    """Map a Binance 24hr ticker item to the standard quote dict; None when lastPrice is invalid."""
    try:
        price = float(item["lastPrice"])
    except (KeyError, TypeError, ValueError):
        return None
    if price <= 0:
        return None
    open_price = float(item["openPrice"])
    try:
        as_of = datetime.fromtimestamp(int(item["closeTime"]) / 1000, timezone.utc).isoformat()
    except (KeyError, TypeError, ValueError, OverflowError):
        as_of = None
    return {
        "symbol": canonical_symbol,
        "name": name or canonical_symbol,
        "price": price,
        "previous_close": open_price,
        "change_pct": float(item["priceChangePercent"]),
        "change_basis": "24h",
        "volume": float(item["volume"]),
        "turnover_amount": float(item["quoteVolume"]),
        "currency": "USDT",
        "quote_currency": "USDT",
        "source": "binance",
        "as_of": as_of,
        "open": open_price,
        "high": float(item["highPrice"]),
        "low": float(item["lowPrice"]),
    }


def _parse_binance_klines(payload, interval):
    rows = []
    for item in payload or []:
        try:
            at = datetime.fromtimestamp(int(item[0]) / 1000, timezone.utc)
            rows.append({
                "time": at.strftime("%Y-%m-%d") if interval in ("1d", "1w") else at.isoformat(),
                "open": float(item[1]),
                "high": float(item[2]),
                "low": float(item[3]),
                "close": float(item[4]),
                "volume": float(item[5]),
                "turnover_amount": float(item[7]),
            })
        except (IndexError, TypeError, ValueError):
            continue
    return rows


class BinanceAdapter(MarketDataAdapter):
    id = "binance"
    name = "Binance"
    rate_limit = 8.0
    burst = 16
    default_timeout = 8.0
    asset_classes = frozenset({"crypto"})
    capabilities = frozenset({"quotes", "bars"})

    async def fetch_quotes(self, ctx, refs):
        pairs = {r.meta.get("binance"): r for r in refs if r.meta.get("binance")}
        if not pairs:
            return {}
        out = {}
        try:
            payload = await ctx.runtime.get_json(
                ctx.client, BINANCE_TICKER_URL,
                params={"symbols": json.dumps(sorted(pairs), separators=(",", ":"))},
                adapter=self, timeout=self.default_timeout)
        except Exception:
            payload = None
        if isinstance(payload, list):
            for item in payload:
                ref = pairs.get(item.get("symbol"))
                if ref is None:
                    continue
                quote = parse_binance_ticker(item, ref.symbol, name=ref.name)
                if quote:
                    out[ref.symbol] = quote
            if out:
                return out
        sem = asyncio.Semaphore(4)

        async def one(pair, ref):
            async with sem:
                try:
                    payload = await ctx.runtime.get_json(
                        ctx.client, BINANCE_TICKER_URL, params={"symbol": pair},
                        adapter=self, timeout=self.default_timeout)
                except Exception:
                    return None
                return parse_binance_ticker(payload, ref.symbol, name=ref.name)

        results = await asyncio.gather(*[one(p, r) for p, r in pairs.items()])
        for (_, ref), quote in zip(pairs.items(), results):
            if quote:
                out[ref.symbol] = quote
        return out

    async def fetch_bars(self, ctx, ref, period="day", adjustment="raw"):
        pair = ref.meta.get("binance")
        if not pair:
            raise ValueError(f"binance has no pair for {ref.symbol}")
        interval = _INTERVAL_MAP.get(str(period).lower())
        if not interval:
            raise ValueError(f"binance unsupported period {period}")
        payload = await ctx.runtime.get_json(
            ctx.client, BINANCE_KLINE_URL, params={"symbol": pair, "interval": interval, "limit": 300},
            adapter=self, timeout=self.default_timeout)
        rows = _parse_binance_klines(payload, interval)
        if not rows:
            raise ValueError("binance returned no valid klines")
        return {"rows": rows, "basis": "raw", "adjustment": adjustment, "currency": "USDT",
                "source": self.id, "source_url": BINANCE_KLINE_URL}
