"""CoinGecko adapter: crypto spot quotes via simple/price and daily OHLC bars via coingecko_bars."""

from datetime import datetime, timezone

from firewatch_adapters.ports import MarketDataAdapter
from firewatch_coingecko import coingecko_bars

COINGECKO_PRICE_URL = "https://api.coingecko.com/api/v3/simple/price"


def parse_coingecko_price(payload, ref):
    """Map a simple/price response entry to the standard quote dict; None when usd price is invalid."""
    coin = payload.get(ref.meta["coingecko"])
    if not isinstance(coin, dict):
        return None
    price = coin.get("usd")
    if not isinstance(price, (int, float)) or price <= 0:
        return None
    change_pct = coin.get("usd_24h_change")
    previous_close = None
    if isinstance(change_pct, (int, float)) and change_pct > -99:
        previous_close = price / (1 + change_pct / 100)
    return {
        "symbol": ref.symbol,
        "name": ref.name,
        "price": price,
        "previous_close": previous_close,
        "change_pct": change_pct,
        "change_basis": "24h",
        "volume": None,
        "turnover_amount": coin.get("usd_24h_vol"),
        "market_cap": coin.get("usd_market_cap"),
        "currency": "USD",
        "quote_currency": "USD",
        "source": "coingecko",
        "as_of": None,
    }


class CoinGeckoAdapter(MarketDataAdapter):
    id = "coingecko"
    name = "CoinGecko"
    rate_limit = 1.0
    burst = 2
    default_timeout = 10.0
    asset_classes = frozenset({"crypto"})
    capabilities = frozenset({"quotes", "bars"})

    async def fetch_quotes(self, ctx, refs):
        usable = [r for r in refs if r.meta.get("coingecko")]
        if not usable:
            return {}
        ids = ",".join(r.meta["coingecko"] for r in usable)
        payload = await ctx.runtime.get_json(
            ctx.client, COINGECKO_PRICE_URL,
            params={"ids": ids, "vs_currencies": "usd", "include_24hr_change": "true",
                    "include_24hr_vol": "true", "include_market_cap": "true"},
            adapter=self, timeout=self.default_timeout)
        out = {}
        for ref in usable:
            quote = parse_coingecko_price(payload, ref)
            if quote:
                out[ref.symbol] = quote
        return out

    async def fetch_bars(self, ctx, ref, period="day", adjustment="raw"):
        base = ref.meta.get("base")
        if not base:
            raise ValueError(f"coingecko has no coin base for {ref.symbol}")
        rows, basis, source_url = await coingecko_bars(
            ctx.client, base, period, adjustment, datetime.now(timezone.utc))
        normalized = []
        for row in rows or []:
            close = row.get("close")
            if close is None:
                continue
            time_value = row.get("time") or row.get("date")
            if hasattr(time_value, "isoformat"):
                time_value = time_value.isoformat()
            normalized.append({
                "time": time_value,
                "open": row.get("open"),
                "high": row.get("high"),
                "low": row.get("low"),
                "close": close,
                "volume": row.get("volume"),
            })
        if not normalized:
            raise ValueError("coingecko returned no valid bars")
        return {"rows": normalized, "basis": basis or "raw", "adjustment": adjustment,
                "currency": "USD", "source": self.id, "source_url": source_url}
