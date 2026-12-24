"""Sina futures adapter: domestic commodity/CFFEX quotes, international hf_ quotes and daily/minute bars.

Domestic quotes use the 44-field SHFE/DCE/CZCE/GFEX layout (name at index 0) or the 50-field CFFEX
layout (name at index 49); international commodities use the 15-field hf_ layout. All timestamps are
source-local (Asia/Shanghai) and converted to UTC ISO for ``as_of``.
"""

import json
import re
from datetime import datetime, timezone

from firewatch_adapters.ports import MarketDataAdapter
from firewatch_data import SINA_QUOTE, SINA_REFERER
from firewatch_sources import CN

SINA_FUTURES_QUOTE = SINA_QUOTE
SINA_HF_QUOTE = SINA_QUOTE
SINA_DAILY_KLINE_URL = "https://stock2.finance.sina.com.cn/futures/api/jsonp.php/var%20_{sym}{tag}=/InnerFuturesNewService.getDailyKLine"
SINA_MINUTE_KLINE_URL = "https://stock2.finance.sina.com.cn/futures/api/jsonp.php/=/InnerFuturesNewService.getFewMinLine"
_SINA_HEADERS = {"Referer": SINA_REFERER, "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36"}
_MINUTE_TYPES = {"m5": "5", "5m": "5", "m15": "15", "15m": "15", "m30": "30", "30m": "30", "m60": "60", "60m": "60"}


def _shanghai_as_of(date_str, time_str):
    for fmt in ("%H%M%S", "%H:%M:%S"):
        try:
            hhmmss = datetime.strptime(time_str.strip(), fmt).strftime("%H:%M:%S")
            break
        except ValueError:
            continue
    else:
        hhmmss = "15:00:00"
    try:
        stamp = datetime.strptime(f"{date_str.strip()} {hhmmss}", "%Y-%m-%d %H:%M:%S").replace(tzinfo=CN)
        return stamp.astimezone(timezone.utc).isoformat()
    except ValueError:
        return None


def _parse_shfe_dce_quote(fields, ref):
    price = float(fields[5])
    prev_settle = float(fields[10])
    if price <= 0 or prev_settle <= 0:
        return None
    volume = float(fields[14])
    avg_price = float(fields[9])
    multiplier = ref.meta.get("multiplier")
    turnover = round(volume * avg_price * multiplier, 2) if multiplier and avg_price > 0 else None
    return {
        "symbol": ref.symbol,
        "name": fields[0],
        "price": price,
        "previous_close": prev_settle,
        "change_pct": (price - prev_settle) / prev_settle * 100,
        "change_basis": "prev_settle",
        "volume": volume,
        "turnover_amount": turnover,
        "currency": "CNY",
        "quote_currency": "CNY",
        "source": "sina_futures",
        "as_of": _shanghai_as_of(fields[17], fields[1]),
        "open": float(fields[2]),
        "high": float(fields[3]),
        "low": float(fields[4]),
        "avg_price": avg_price,
        "open_interest": float(fields[13]),
        "unit_label": ref.unit_label,
    }


def _parse_cffex_quote(fields, ref):
    if len(fields) < 50:
        return None
    price = float(fields[3])
    prev_settle = float(fields[14])
    if price <= 0 or prev_settle <= 0:
        return None
    volume = float(fields[4])
    avg_price = float(fields[48]) if fields[48] else 0.0
    multiplier = ref.meta.get("multiplier")
    turnover = round(volume * avg_price * multiplier, 2) if multiplier and avg_price > 0 else None
    return {
        "symbol": ref.symbol,
        "name": fields[49],
        "price": price,
        "previous_close": prev_settle,
        "change_pct": (price - prev_settle) / prev_settle * 100,
        "change_basis": "prev_settle",
        "volume": volume,
        "turnover_amount": turnover,
        "currency": "CNY",
        "quote_currency": "CNY",
        "source": "sina_futures",
        "as_of": _shanghai_as_of(fields[36], fields[37]),
        "open": float(fields[0]),
        "high": float(fields[1]),
        "low": float(fields[2]),
        "avg_price": avg_price,
        "open_interest": float(fields[6]),
        "unit_label": ref.unit_label,
    }


def parse_sina_domestic_future(text, refs_by_native):
    """Parse hq.sinajs.cn nf_ futures quotes; dispatch 44-field vs 50-field CFFEX layout per ref."""
    out = {}
    for code, payload in re.findall(r'hq_str_(nf_[A-Za-z0-9]+)="([^"]*)"', text):
        ref = refs_by_native.get(code)
        if ref is None:
            continue
        fields = payload.split(",")
        if len(fields) < 2 or not fields[0]:
            continue
        try:
            if ref.meta.get("exchange_short") == "CFFEX":
                quote = _parse_cffex_quote(fields, ref)
            else:
                quote = _parse_shfe_dce_quote(fields, ref)
        except (ValueError, IndexError, OverflowError):
            continue
        if quote is not None:
            out[ref.symbol] = quote
    return out


def parse_sina_hf_quote(text, refs_by_native):
    """Parse hq.sinajs.cn hf_ international futures quotes (15-field layout)."""
    out = {}
    for code, payload in re.findall(r'hq_str_(hf_[A-Za-z0-9]+)="([^"]*)"', text):
        ref = refs_by_native.get(code)
        if ref is None:
            continue
        fields = payload.split(",")
        if len(fields) < 14:
            continue
        try:
            price = float(fields[0])
        except ValueError:
            continue
        if price <= 0:
            continue
        prev_settle = float(fields[7]) if fields[7] else None
        change_pct = (price - prev_settle) / prev_settle * 100 if prev_settle and prev_settle > 0 else None
        out[ref.symbol] = {
            "symbol": ref.symbol,
            "name": fields[13],
            "price": price,
            "previous_close": prev_settle,
            "change_pct": change_pct,
            "change_basis": "prev_settle",
            "volume": None,
            "turnover_amount": None,
            "currency": "USD",
            "quote_currency": "USD",
            "source": "sina_futures",
            "as_of": _shanghai_as_of(fields[12], fields[6]),
            "open": float(fields[8]) if fields[8] else None,
            "high": float(fields[4]) if fields[4] else None,
            "low": float(fields[5]) if fields[5] else None,
            "unit_label": ref.unit_label,
        }
    return out


def _parse_sina_daily(text):
    try:
        payload = json.loads(text.split("=(", 1)[1].rsplit(");", 1)[0])
    except (ValueError, IndexError):
        return []
    rows = []
    for item in payload if isinstance(payload, list) else []:
        try:
            close = float(item.get("c"))
            if close <= 0:
                continue
            settle = float(item.get("s"))
            rows.append({
                "time": item["d"],
                "open": float(item["o"]),
                "high": float(item["h"]),
                "low": float(item["l"]),
                "close": close,
                "volume": float(item.get("v") or 0),
                "open_interest": float(item.get("p") or 0),
                "settlement": settle if settle > 0 else None,
            })
        except (TypeError, ValueError, KeyError):
            continue
    return rows


def _parse_sina_minute(text):
    try:
        body = text.split("=(", 1)[1].rsplit(");", 1)[0] if "=(" in text else text
        payload = json.loads(body)
    except (ValueError, IndexError):
        return []
    rows = []
    for item in payload if isinstance(payload, list) else []:
        try:
            stamp = datetime.strptime(item["d"], "%Y-%m-%d %H:%M:%S").replace(tzinfo=CN)
            rows.append({
                "time": stamp.isoformat(),
                "open": float(item["o"]),
                "high": float(item["h"]),
                "low": float(item["l"]),
                "close": float(item["c"]),
                "volume": float(item.get("v") or 0),
            })
        except (TypeError, ValueError, KeyError):
            continue
    return rows


def _parse_sina_global_daily(text):
    try:
        body = text.split("=(", 1)[1].rsplit(");", 1)[0] if "=(" in text else text
        payload = json.loads(body)
    except (ValueError, IndexError):
        return []
    rows = []
    for item in payload if isinstance(payload, list) else []:
        if not isinstance(item, dict):
            continue
        try:
            close = float(item.get("c") or item.get("close"))
            if close <= 0:
                continue
            vol = item.get("v", item.get("volume"))
            rows.append({
                "time": str(item.get("d") or item.get("date"))[:10],
                "open": float(item.get("o") or item.get("open")),
                "high": float(item.get("h") or item.get("high")),
                "low": float(item.get("l") or item.get("low")),
                "close": close,
                "volume": float(vol) if vol is not None else None,
            })
        except (TypeError, ValueError):
            continue
    return rows


def _chunks(items, size):
    for start in range(0, len(items), size):
        yield items[start:start + size]


class SinaFuturesAdapter(MarketDataAdapter):
    id = "sina_futures"
    name = "新浪期货"
    rate_limit = 3.0
    burst = 6
    default_timeout = 8.0
    asset_classes = frozenset({"futures", "commodity"})
    capabilities = frozenset({"quotes", "bars"})

    async def fetch_quotes(self, ctx, refs):
        out = {}
        domestic = [r for r in refs if r.asset_class == "futures" and r.market == "CN"]
        intl = [r for r in refs if r.asset_class == "futures" and str(r.meta.get("sina") or "").startswith("hf_")]
        commodity = [r for r in refs if r.asset_class == "commodity" and str(r.meta.get("sina_hf") or "").startswith("hf_")]
        if domestic:
            by_native = {r.meta["sina"]: r for r in domestic}
            for chunk in _chunks(sorted(by_native), 40):
                text = await ctx.runtime.get_text(
                    ctx.client, SINA_FUTURES_QUOTE + ",".join(chunk), encoding="gb18030",
                    headers=_SINA_HEADERS, adapter=self, timeout=self.default_timeout)
                out.update(parse_sina_domestic_future(text, by_native))
        hf_refs = intl + commodity
        by_native = {}
        for ref in hf_refs:
            native = ref.meta.get("sina") or ref.meta.get("sina_hf")
            if native and native.startswith("hf_"):
                by_native[native] = ref
        if by_native:
            text = await ctx.runtime.get_text(
                ctx.client, SINA_HF_QUOTE + ",".join(sorted(by_native)), encoding="gb18030",
                headers=_SINA_HEADERS, adapter=self, timeout=self.default_timeout)
            out.update(parse_sina_hf_quote(text, by_native))
        return out

    async def fetch_bars(self, ctx, ref, period="day", adjustment="raw"):
        native = str(ref.meta.get("sina") or ref.meta.get("sina_hf") or "")
        if native.startswith("hf_"):
            if str(period).lower() not in ("day", "1d"):
                raise ValueError("sina global futures bars only support daily period")
            bare = native[3:]
            url = ("https://stock2.finance.sina.com.cn/futures/api/jsonp.php/var%20_g=/"
                   "GlobalFuturesService.getGlobalFuturesDailyKLine")
            text = await ctx.runtime.get_text(ctx.client, url, params={"symbol": bare},
                                              headers=_SINA_HEADERS, adapter=self,
                                              timeout=self.default_timeout)
            rows = _parse_sina_global_daily(text)
            if not rows:
                raise ValueError("sina global daily kline returned no rows")
            return {"rows": rows[-500:], "basis": "raw", "adjustment": "raw",
                    "currency": ref.currency or "USD", "source": self.id, "source_url": url}
        if not native.startswith("nf_"):
            raise ValueError("sina_futures bars require domestic nf_ or international hf_ codes")
        symbol = native[3:]
        period_key = str(period).lower()
        if period_key in ("day", "1d"):
            url = SINA_DAILY_KLINE_URL.format(sym=symbol, tag="2026")
            text = await ctx.runtime.get_text(ctx.client, url, params={"symbol": symbol},
                                              headers=_SINA_HEADERS, adapter=self,
                                              timeout=self.default_timeout)
            rows = _parse_sina_daily(text)
            if not rows:
                raise ValueError("sina daily kline returned no valid rows")
            return {"rows": rows[-500:], "basis": "raw", "adjustment": adjustment, "currency": "CNY",
                    "source": self.id, "source_url": url}
        if period_key in _MINUTE_TYPES:
            params = {"symbol": symbol, "type": _MINUTE_TYPES[period_key]}
            text = await ctx.runtime.get_text(ctx.client, SINA_MINUTE_KLINE_URL, params=params,
                                              headers=_SINA_HEADERS, adapter=self, timeout=self.default_timeout)
            rows = _parse_sina_minute(text)
            return {"rows": rows[-300:], "basis": "raw", "adjustment": adjustment, "currency": "CNY",
                    "source": self.id, "source_url": SINA_MINUTE_KLINE_URL}
        raise ValueError(f"sina_futures unsupported period {period}")
