"""Yahoo Finance adapter: equity/index/ETF/crypto/commodity/global-futures quotes and bars via v8 chart."""

import asyncio
import urllib.parse
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from firewatch_adapters.ports import MarketDataAdapter
from firewatch_data import yahoo_symbol

_YAHOO_UA = {"User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
                            "(KHTML, like Gecko) Chrome/120.0 Safari/537.36"}
_CHART_URL = "https://query1.finance.yahoo.com/v8/finance/chart/{ticker}"
_BAR_PERIODS = {
    "day": ("1d", "2y"), "1d": ("1d", "2y"),
    "week": ("1wk", "5y"), "1wk": ("1wk", "5y"),
    "month": ("1mo", "10y"), "1mo": ("1mo", "10y"),
    "m15": ("15m", "1mo"), "15m": ("15m", "1mo"),
    "m30": ("30m", "5d"), "30m": ("30m", "5d"),
    "m60": ("60m", "5d"), "60m": ("60m", "5d"), "1h": ("1h", "1mo"),
}


def _chart_result(payload):
    results = ((payload.get("chart") or {}).get("result") or [])
    return results[0] if results else {}


def parse_yahoo_chart_meta(payload, canonical_symbol, source="yahoo", change_basis="prev_close"):
    """Parse Yahoo v8 chart meta into a standard quote dict; None when price is missing/non-positive."""
    result = _chart_result(payload)
    meta = result.get("meta") or {}
    price = meta.get("regularMarketPrice")
    if not isinstance(price, (int, float)) or price <= 0:
        return None
    previous = meta.get("previousClose") or meta.get("chartPreviousClose")
    change_pct = meta.get("regularMarketChangePercent")
    if not isinstance(change_pct, (int, float)):
        change_pct = None
    if change_pct is None and isinstance(previous, (int, float)) and previous > 0:
        change_pct = (price - previous) / previous * 100
    as_of = None
    ts = meta.get("regularMarketTime")
    if isinstance(ts, (int, float)) and ts > 0:
        as_of = datetime.fromtimestamp(ts, timezone.utc).isoformat()
    quote_rows = ((result.get("indicators") or {}).get("quote") or [{}])[0] or {}

    def _last(values):
        for value in reversed(values or []):
            if isinstance(value, (int, float)):
                return value
        return None

    return {
        "symbol": canonical_symbol,
        "name": meta.get("shortName") or meta.get("longName") or canonical_symbol,
        "price": price,
        "previous_close": previous if isinstance(previous, (int, float)) else None,
        "change_pct": change_pct,
        "change_basis": change_basis,
        "volume": None,
        "turnover_amount": None,
        "currency": meta.get("currency"),
        "quote_currency": meta.get("currency"),
        "source": source,
        "as_of": as_of,
        "open": meta.get("regularMarketOpen") or _last(quote_rows.get("open")),
        "high": meta.get("regularMarketDayHigh") or _last(quote_rows.get("high")),
        "low": meta.get("regularMarketDayLow") or _last(quote_rows.get("low")),
    }


def _parse_yahoo_chart_bars(payload, ref, daily):
    result = _chart_result(payload)
    timestamps = result.get("timestamp") or []
    quote_rows = ((result.get("indicators") or {}).get("quote") or [{}])[0] or {}
    closes = quote_rows.get("close") or []
    tz = ZoneInfo("Asia/Shanghai") if ref.currency == "CNY" else timezone.utc
    rows = []
    for ts, opening, high, low, close, volume in zip(
            timestamps, quote_rows.get("open") or [], quote_rows.get("high") or [],
            quote_rows.get("low") or [], closes, quote_rows.get("volume") or []):
        if not isinstance(close, (int, float)):
            continue
        at = datetime.fromtimestamp(ts, tz)
        rows.append({
            "time": at.strftime("%Y-%m-%d") if daily else at.isoformat(),
            "open": opening,
            "high": high,
            "low": low,
            "close": close,
            "volume": volume,
        })
    return rows


class YahooAdapter(MarketDataAdapter):
    id = "yahoo"
    name = "Yahoo Finance"
    rate_limit = 2.0
    burst = 4
    default_timeout = 10.0
    asset_classes = frozenset({"equity", "index", "etf", "crypto", "commodity", "futures"})
    capabilities = frozenset({"quotes", "bars"})

    def _ticker(self, ref):
        if ref.asset_class in ("equity", "index", "etf"):
            return yahoo_symbol(ref.symbol)
        return ref.meta.get("yahoo")

    async def fetch_quotes(self, ctx, refs):
        sem = asyncio.Semaphore(4)
        errors = []

        async def one(ref):
            ticker = self._ticker(ref)
            if not ticker:
                return None
            url = _CHART_URL.format(ticker=urllib.parse.quote(ticker, safe=""))
            async with sem:
                try:
                    payload = await ctx.runtime.get_json(
                        ctx.client, url, headers=_YAHOO_UA, params={"interval": "1d", "range": "5d"},
                        adapter=self, timeout=self.default_timeout)
                    basis = "24h" if ref.asset_class == "crypto" else "prev_close"
                    return parse_yahoo_chart_meta(payload, ref.symbol, source=self.id, change_basis=basis)
                except Exception as exc:
                    errors.append(exc)
                    return None

        results = await asyncio.gather(*[one(r) for r in refs])
        out = {r.symbol: q for r, q in zip(refs, results) if q}
        if not out and refs:
            if errors:
                raise errors[-1]
            raise ValueError("yahoo returned no usable quotes")
        return out

    async def fetch_bars(self, ctx, ref, period="day", adjustment="raw"):
        if ref.asset_class == "futures" and ref.market == "CN":
            raise ValueError("yahoo does not carry domestic futures bars; use sina_futures")
        ticker = self._ticker(ref)
        if not ticker:
            raise ValueError(f"yahoo has no ticker for {ref.symbol}")
        interval, rng = _BAR_PERIODS.get(str(period).lower(), (None, None))
        if not interval:
            raise ValueError(f"yahoo unsupported period {period}")
        url = _CHART_URL.format(ticker=urllib.parse.quote(ticker, safe=""))
        payload = await ctx.runtime.get_json(
            ctx.client, url, params={"interval": interval, "range": rng},
            headers=_YAHOO_UA, adapter=self, timeout=self.default_timeout)
        rows = _parse_yahoo_chart_bars(payload, ref, daily=interval == "1d")
        if not rows:
            raise ValueError("yahoo chart returned no valid bars")
        return {"rows": rows, "basis": "raw", "adjustment": adjustment,
                "currency": ref.currency, "source": self.id, "source_url": url}
