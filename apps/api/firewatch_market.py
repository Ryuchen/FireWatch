"""Read-only quotes, chart series, and issuer disclosures for the market workspace."""
from typing import Any

import asyncio
from collections import OrderedDict
from datetime import date, datetime
from math import isfinite
import re
from time import monotonic

from fastapi import APIRouter, Depends, HTTPException, Request, Response
import httpx

from firewatch_chat import Research, closing_time, parse_daily
from firewatch_company import CompanyResearch, SECTIONS, source_link
from firewatch_breaker import CircuitOpenError
from firewatch_data import BAR_CHANNELS, INTRADAY_CHANNELS, PROVIDERS, chain_for
from firewatch_edgar import edgar_filings
from firewatch_financial_series import SINA_GUIDE, financial_series
from firewatch_factors import factor_snapshot
from firewatch_hkex import hkex_announcements
from firewatch_http import LOCAL_ORIGIN, LOCAL_HOST
from firewatch_indices import HKEX_INDEXES, constituent_source, constituents
from firewatch_pool import POOL_KINDS
from firewatch_regional import REGIONAL_MARKETS, regional_quote, regional_source
from firewatch_sources import (CN, DAILY_URL, HK_INDEXES, INDEX_SYMBOLS, MINUTE_URL, cnkey, exchange_timezone,
                               market_for, normalize, now, tencent_code, volume_lot_shares)
from starlette.concurrency import run_in_threadpool

router = APIRouter(prefix="/api/market")
LINE_URL = "https://web.ifzq.gtimg.cn/appstock/app/minute/query"
DAY_QUERY_URL = "https://web.ifzq.gtimg.cn/appstock/app/day/query"
US_DAILY_URL = "https://web.ifzq.gtimg.cn/appstock/app/usfqkline/get"
CNINFO = "https://www.cninfo.com.cn/new"
PERIODS = ("line", "line5", "day", "week", "month", "m15", "m30", "m60")
FINANCIAL_CATEGORY = "category_ndbg_szsh;category_bndbg_szsh;category_yjdbg_szsh;category_sjdbg_szsh;"
# A traded day is a day with a bar, so the calendar is read from the warehouse's benchmark index.
CALENDAR_INDEX = {"CN": "sh000001", "HK": "HSI.HK", "US": "IXIC"}


def announcement_items(payload, code, issuer_id):
    result = []
    for item in payload.get("announcements") or []:
        path = item.get("adjunctUrl") or ""
        matched = re.fullmatch(r"finalpage/(\d{4}-\d{2}-\d{2})/[A-Za-z0-9_-]+\.PDF", path, re.I)
        title = item.get("announcementTitle")
        if item.get("secCode") == code and item.get("orgId") == issuer_id and matched and isinstance(title, str):
            result.append({"title": re.sub(r"</?em>", "", title), "date": matched[1],
                           "url": "https://static.cninfo.com.cn/" + path})
    return result


def number(value):
    try:
        result = float(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return result if isfinite(result) else None


def valid_rows(rows, symbol):
    result = {}
    for row in rows:
        fields = [row[key] for key in ("open", "high", "low", "close", "volume")]
        if not all(isfinite(value) for value in fields):
            continue
        opening, high, low, closing, volume = fields
        if min(opening, low, closing) <= 0 or low > min(opening, closing) or high < max(opening, closing) or volume < 0:
            continue
        result[row["time"]] = {**row, "volume": volume * (100 if cnkey(symbol) else 1)}
    return [result[key] for key in sorted(result)]


LIMITS = {"main": 0.10, "star": 0.20, "chinext": 0.20, "bse": 0.30}


def board_of(symbol):
    """The price-limit board of a mainland stock, or None when there is no band:
    indices (sh000xxx, sz399xxx), B-shares (sh900xxx) and every non-CN symbol."""
    if not cnkey(symbol):
        return None
    market, code = symbol[:2], symbol[2:]
    if market == "sh":
        if code.startswith("60"):
            return "main"
        if code.startswith("68"):
            return "star"
        return None
    if market == "sz":
        if code.startswith("00"):
            return "main"
        if code.startswith("30"):
            return "chinext"
        return None
    if market == "bj" and code[:2] in ("43", "83", "87", "88", "92"):
        return "bse"
    return None


def limit_violations(rows, symbol):
    """Board-aware daily-close price-limit QC, borrowed from ashare-data-immunity.

    Walks date-sorted raw daily bars and flags closes outside the exchange band
    around the previous close (main ±10%, STAR/ChiNext ±20%, BSE ±30%). The
    first bar has no in-window predecessor and is skipped. Known false-positive
    families on unadjusted (raw/bfq) series, all conservative: ST names trade
    under ±5%, so an ST limit break inside a 10% board is not caught; the first
    session after a listing or a long suspension can legitimately exceed the
    band; and ex-dividend/ex-rights days drop the raw close by the
    distribution while the exchange measures the band from the adjusted
    reference price — full-history raw requests surface these (verified on
    600519: every flag in the full history was a corporate action or a
    resumption day, cross-checked against the qfq chain), recent-window
    requests stay clean.
    """
    board = board_of(symbol)
    if board is None:
        return []
    limit = LIMITS[board]
    out = []
    previous = None
    for row in rows:
        close = row.get("close")
        if isinstance(close, bool) or not isinstance(close, (int, float)):
            previous = None  # a broken close breaks the chain; stay quiet rather than guess
            continue
        close = float(close)
        if previous is not None:
            # Exchanges round limit prices to the 0.01 tick; half a tick of slack
            # (plus float fuzz) keeps at-limit closes clean and one-tick-over closes flagged.
            if close > previous * (1 + limit) + 0.005 + 1e-9 or close < previous * (1 - limit) - 0.005 - 1e-9:
                out.append({"time": row.get("time"), "close": close, "previous_close": previous,
                            "limit": limit, "board": board})
        previous = close
    return out


def completed_rows(rows, symbol, cutoff):
    local = cutoff.astimezone(exchange_timezone(symbol))
    today = local.date().isoformat()
    closed = local.time() >= closing_time(symbol)
    return [row for row in rows if row["time"][:10] < today or (closed and row["time"][:10] == today)]


def rollup(rows, period):
    groups = OrderedDict()
    for row in rows:
        day = date.fromisoformat(row["time"][:10])
        key = day.isocalendar()[:2] if period == "week" else (day.year, day.month)
        if key not in groups:
            groups[key] = dict(row)
            continue
        bar = groups[key]
        bar.update(time=row["time"], close=row["close"], high=max(bar["high"], row["high"]),
                   low=min(bar["low"], row["low"]), volume=bar["volume"] + row["volume"])
    return list(groups.values())


def intraday_values(node, code, symbol, cutoff):
    data = node.get("data") or {}
    stamp = data.get("date") or ""
    quote = (node.get("qt") or {}).get(code) or []
    # The US minute endpoint can omit its date. Its embedded quote is from the same response.
    if not stamp and len(quote) > 30 and re.fullmatch(r"\d{4}-\d{2}-\d{2} .*", quote[30]):
        stamp = quote[30][:10].replace("-", "")
    if not isinstance(stamp, str) or not re.fullmatch(r"\d{8}", stamp):
        return [], None
    session = datetime.strptime(stamp, "%Y%m%d").date()
    zone = exchange_timezone(symbol)
    if session > cutoff.astimezone(zone).date():
        return [], None
    previous = number(quote[4]) if len(quote) > 4 else None
    rows = {}
    mainland = cnkey(symbol)
    for entry in data.get("data") or []:
        parts = entry.split() if isinstance(entry, str) else []
        if len(parts) < 3 or not re.fullmatch(r"(?:[01][0-9]|2[0-3])[0-5][0-9]", parts[0]):
            continue
        clock = parts[0]
        if mainland and not ("0930" <= clock <= "1130" or "1300" <= clock <= "1500"):
            continue
        price, total = number(parts[1]), number(parts[2])
        cum_amount = number(parts[3]) if len(parts) > 3 else None
        if price is None or price <= 0 or total is None or total < 0:
            continue
        at = datetime.strptime(stamp + parts[0], "%Y%m%d%H%M").replace(tzinfo=zone)
        if at <= cutoff:
            rows[at] = (price, total, cum_amount)
    out, prior = [], 0
    unit_shares = volume_lot_shares(symbol)
    for at, (price, cumulative, cum_amount) in sorted(rows.items()):
        amount = (cumulative - prior) * unit_shares if cumulative >= prior else None
        avg_price = (cum_amount / (cumulative * unit_shares)
                     if cum_amount and cumulative > 0 else None)
        out.append({"time": at.isoformat(timespec="minutes"), "close": price, "volume": amount,
                    "avg_price": avg_price})
        prior = cumulative
    return out, previous if previous and previous > 0 else None


def parse_five_day_line(data_map, code, symbol, cutoff):
    """Parse Tencent day/query five-day minute series into chronological rows with avg_price."""
    node = (data_map or {}).get(code) or {}
    raw_days = node.get("data") or []
    if isinstance(raw_days, dict):
        day_list = [{"date": k, "data": v} for k, v in sorted(raw_days.items())]
    else:
        day_list = [d for d in raw_days if isinstance(d, dict)]
    zone = exchange_timezone(symbol)
    mainland = cnkey(symbol)
    unit_shares = volume_lot_shares(symbol)
    by_ts = {}
    for day_item in day_list:
        stamp = str(day_item.get("date") or "")
        if not re.fullmatch(r"\d{8}", stamp):
            continue
        entries = day_item.get("data") or []
        for entry in entries:
            parts = entry.split() if isinstance(entry, str) else []
            if len(parts) < 3 or not re.fullmatch(r"(?:[01][0-9]|2[0-3])[0-5][0-9]", parts[0]):
                continue
            clock = parts[0]
            if mainland and not ("0930" <= clock <= "1130" or "1300" <= clock <= "1500"):
                continue
            price, total = number(parts[1]), number(parts[2])
            cum_amount = number(parts[3]) if len(parts) > 3 else None
            if price is None or price <= 0 or total is None or total < 0:
                continue
            at = datetime.strptime(stamp + clock, "%Y%m%d%H%M").replace(tzinfo=zone)
            if at <= cutoff:
                by_ts[at] = (stamp, price, total, cum_amount)
    out = []
    prior_by_day: dict[str, float] = {}
    for at in sorted(by_ts):
        stamp, price, cumulative, cum_amount = by_ts[at]
        prior = prior_by_day.get(stamp, 0)
        volume = (cumulative - prior) * unit_shares if cumulative >= prior else None
        avg_price = cum_amount / (cumulative * unit_shares) if cum_amount and cumulative > 0 else None
        out.append({"time": at.isoformat(timespec="minutes"), "close": price, "volume": volume,
                    "avg_price": avg_price, "trading_date": f"{stamp[:4]}-{stamp[4:6]}-{stamp[6:]}"})
        prior_by_day[stamp] = cumulative
    quote = (node.get("qt") or {}).get(code) or []
    previous = number(quote[4]) if len(quote) > 4 else None
    return out, previous if previous and previous > 0 else None


DATA_ERRORS = (TimeoutError, httpx.HTTPError, KeyError, ValueError, TypeError, IndexError, AttributeError, RuntimeError, OverflowError)


def company_figures(symbol, rows):
    """Adapt only equivalent fields. An update date is not a disclosure date."""
    provider = rows[0]["provider"]
    link = source_link(symbol, "financials") if provider == "eastmoney" else None
    if provider == "sina":
        link = SINA_GUIDE.format(code=symbol[2:], year=rows[0]["report_date"][:4])
    items = []
    for row in rows[:8]:
        item = {key: row.get(key) for key in ("currency", "revenue", "roe", "gross_margin", "debt_ratio")}
        item.update(date=row["report_date"], published=None, kind=row["period"])
        if provider != "sina":
            item.update(revenue_yoy=row.get("revenue_yoy"), profit=row.get("net_profit"), profit_yoy=row.get("net_profit_yoy"),
                        adjusted_profit=row.get("deducted_profit"), eps=row.get("eps"))
        items.append(item)
    return {"symbol": symbol, "source": link, "provider": provider, "items": items, "fallback": True}


async def financial_data(research, symbol, at, *, company=False):
    """Use the F10 view when available, then the numeric feed, then a marked local copy."""
    kind = "financials" if company else "fundamentals"
    warehouse = getattr(research, "warehouse", None)
    failed = False
    if company:
        try:
            async with asyncio.timeout(5):
                result = await research.company.section(symbol, "financials", at)
            if result["items"]:
                result.update(symbol=symbol, provider="eastmoney")
                if warehouse:
                    warehouse.save_snapshot(symbol, kind, result)
                return result
        except DATA_ERRORS:
            failed = True
    try:
        async with asyncio.timeout(10):
            rows = await financial_series(research.client, symbol, at.astimezone(CN))
    except DATA_ERRORS:
        failed, rows = True, []
    if rows:
        provider = rows[0]["provider"]
        result = {"symbol": symbol, "source": provider, "rows": rows}
        if warehouse:
            warehouse.save_snapshot(symbol, "fundamentals", result)
        if company:
            result = company_figures(symbol, rows)
            if warehouse:
                warehouse.save_snapshot(symbol, kind, result)
        return result
    if warehouse:
        cached = warehouse.snapshot(symbol, kind)
        if cached:
            return cached
        if company and (cached := warehouse.snapshot(symbol, "fundamentals")):
            return {**company_figures(symbol, cached["rows"]), "stale": True, "cached_at": cached["cached_at"]}
    if failed:
        raise HTTPException(502, "财务数据源暂未返回可用数据")
    return {"symbol": symbol, "source": None, ("items" if company else "rows"): []}


class MarketResearch(Research):
    def __init__(self, client):
        super().__init__()
        self.client = client
        self.company = CompanyResearch(self)
        self.ann_cache = OrderedDict()
        self.ann_slots = asyncio.Semaphore(4)
        self.warehouse = None
        self.chart_updates = OrderedDict()

    async def line5_series(self, symbol, cutoff, *, preferred=None):
        code = tencent_code(symbol)
        if not code:
            return [], "raw", None, None
        try:
            payload = await self._get(self.client, ("line5", symbol), DAY_QUERY_URL, {"code": code})
            rows, previous = parse_five_day_line((payload or {}).get("data") or {}, code, symbol, cutoff)
        except (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError, AttributeError):
            rows, previous = [], None
        if rows:
            return rows, "raw", f"{DAY_QUERY_URL}?code={code}", previous
        return await self.series(symbol, "line", "raw", cutoff, preferred=preferred)

    async def series(self, symbol, period, adjustment, cutoff, *, preferred=None):
        if market_for(symbol) in REGIONAL_MARKETS:
            if period not in ("day", "week", "month"):
                return [], "raw", None, None
            rows, actual = await self.daily(self.client, symbol, cutoff)
            for row in rows:
                row["time"] = row.pop("date")
            return rows if period == "day" else rollup(rows, period), actual, regional_source(symbol), None
        code = tencent_code(symbol)
        if period == "line5":
            return await self.line5_series(symbol, cutoff, preferred=preferred)
        if period == "line":
            if not preferred:
                try:
                    payload = await self._get(self.client, (period, symbol), LINE_URL, {"code": code})
                    rows, previous = intraday_values(payload["data"][code], code, symbol, cutoff)
                except (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError, AttributeError):
                    rows, previous = [], None
                if rows:
                    return rows, "raw", f"{LINE_URL}?code={code}", previous
            return await self.minute_fallback(symbol, cutoff, preferred=preferred)
        if period.startswith("m") and period != "month":
            if not cnkey(symbol) and not preferred:
                return await self.minute_fallback(symbol, cutoff)
            if preferred:
                return await self.minute_fallback(symbol, cutoff, preferred=preferred)
            param = f"{code},{period},,320"
            try:
                payload = await self._get(self.client, (period, symbol), MINUTE_URL, {"param": param})
                rows = []
                zone = exchange_timezone(symbol)
                for stamp, opening, close, high, low, volume, *_ in payload["data"][code][period]:
                    at = datetime.strptime(stamp, "%Y%m%d%H%M").replace(tzinfo=zone)
                    if at <= cutoff:
                        rows.append(dict(time=at.isoformat(timespec="minutes"), open=float(opening), close=float(close),
                                         high=float(high), low=float(low), volume=float(volume)))
                bars = valid_rows(rows, symbol)
            except (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError, AttributeError):
                bars = []
            if bars:
                return bars, "raw", f"{MINUTE_URL}?param={param}", None
            return await self.minute_fallback(symbol, cutoff)
        if preferred:
            return await self.daily_fallback(symbol, period, adjustment, cutoff, preferred=preferred)
        param = f"{code},day,,,540,{adjustment if adjustment == 'qfq' else 'bfq'}"
        url = DAILY_URL if cnkey(symbol) or symbol.endswith(".HK") else US_DAILY_URL
        try:
            payload = await self._get(self.client, ("stock-daily", symbol, adjustment), url, {"param": param})
            if url == US_DAILY_URL and adjustment == "raw" and not ((payload.get("data") or {}).get(code) or {}).get("day"):
                # The US feed can expose unadjusted day bars only under the qfq request parameter.
                param = f"{code},day,,,540,qfq"
                candidate = await self._get(self.client, ("stock-daily", symbol, "qfq"), url, {"param": param})
                daily, actual = parse_daily(candidate, symbol, cutoff)
                if actual != "raw":
                    return await self.daily_fallback(symbol, period, adjustment, cutoff)
            else:
                daily, actual = parse_daily(payload, symbol, cutoff)
        except (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError, AttributeError):
            return await self.daily_fallback(symbol, period, adjustment, cutoff)
        for row in daily:
            row["time"] = row.pop("date")
        bars = valid_rows(daily, symbol)
        if not bars:
            return await self.daily_fallback(symbol, period, adjustment, cutoff)
        # Some CN listings get just the last close from Tencent. Treat it as a
        # snapshot, and only replace it with a longer series covering that close.
        if cnkey(symbol) and len(bars) == 1 and actual == "raw":
            history = await self.daily_fallback(symbol, period, actual, cutoff, latest=bars[-1]["time"])
            if history[0] and history[2] != "warehouse":
                return history
        return self.daily_result(symbol, period, actual, bars, "tencent", f"{url}?param={param}", cutoff)

    def daily_result(self, symbol, period, basis, rows, provider, url, cutoff):
        """Merge and store completed day bars before any weekly or monthly aggregation."""
        if cnkey(symbol):
            rows = [{**row, "time": row["time"][:10]} for row in rows]
        if self.warehouse is not None:
            if cnkey(symbol):
                key = (symbol, basis, provider)
                version = (rows[0], len(rows), rows[-1])
                if self.chart_updates.get(key) != version:
                    if self.warehouse.save_daily(symbol, basis, rows, provider):
                        self.chart_updates[key] = version
                    if len(self.chart_updates) > 256:
                        self.chart_updates.popitem(last=False)
            rows, deeper = self.warehouse.deepen(symbol, basis, "day", rows)
            rows = completed_rows(rows, symbol, cutoff)
            if deeper:
                url += " +warehouse"
        return rows if period == "day" else rollup(rows, period), basis, url, None

    async def warehouse_page(self, symbol, basis, start, end):
        """One dated day window from the primary feed; the US endpoint cannot page by date.

        Today's bar is only kept once the session has closed, so the warehouse never stores a
        partial candle that a backtest would read as final.
        """
        if not (cnkey(symbol) or symbol.endswith(".HK")):
            return [], None
        code = tencent_code(symbol)
        param = f"{code},day,{start:%Y-%m-%d},{end:%Y-%m-%d},640,{basis if basis == 'qfq' else 'bfq'}"
        payload = await self._get(self.client, ("warehouse-daily", symbol, basis, str(start), str(end)),
                                  DAILY_URL, {"param": param})
        zone = exchange_timezone(symbol)
        now = datetime.now(zone)
        cutoff = now if end == now.date() else datetime(end.year, end.month, end.day, 16, 0, tzinfo=zone)
        rows, actual = parse_daily(payload, symbol, cutoff)
        return valid_rows([{**row, "time": row.pop("date")} for row in rows], symbol), actual

    async def warehouse_alt(self, symbol, basis, start, end, provider):
        """Whole-series alt fetch trimmed to the requested window; alt channels only serve raw."""
        fetch = BAR_CHANNELS.get(provider)
        if fetch is None:
            return [], None, None
        rows, actual, url = await fetch(self.client, symbol, "day", basis,
                                        datetime(end.year, end.month, end.day, 16, 0, tzinfo=exchange_timezone(symbol)))
        return [row for row in rows if str(start) <= str(row["time"])[:10] <= str(end)], actual, url

    def warehouse_daily(self, symbol, adjustment, period, cutoff=None):
        """Offline degradation: whatever we already stored, flagged so the UI can call it stale."""
        if self.warehouse is None:
            return [], adjustment, None, None
        rows, _ = self.warehouse.deepen(symbol, adjustment, "day", [])
        rows = completed_rows(rows, symbol, cutoff or now())
        if period != "day":
            rows = rollup(rows, period)
        return rows, adjustment, "warehouse" if rows else None, None

    async def daily_fallback(self, symbol, period, adjustment, cutoff, *, latest=None, preferred=None):
        """Alt channels when the primary daily feed returns nothing; rows arrive already normalised."""
        chain = chain_for("bars", market_for(symbol), preferred=preferred)
        if preferred is None:
            chain = [p for p in chain if p != "tencent"]
        # Sina serves raw CN bars only, so a qfq request that finds nothing on the first pass
        # degrades to raw instead of handing the UI an empty series.
        passes = (adjustment, "raw") if adjustment == "qfq" else (adjustment,)
        for basis in passes:
            for provider in chain:
                fetch = BAR_CHANNELS.get(provider)
                if fetch is None:
                    continue
                try:
                    async with asyncio.timeout(3):
                        rows, got, url = await fetch(self.client, symbol, "day", basis, cutoff)
                    if got != basis or not rows:
                        continue
                    rows = completed_rows(rows, symbol, cutoff)
                except DATA_ERRORS:
                    continue
                if rows and (not latest or (len(rows) > 1 and rows[-1]["time"][:10] >= latest[:10])):
                    return self.daily_result(symbol, period, got, rows, provider, url, cutoff)
        return self.cached_daily(symbol, adjustment, period, cutoff)

    def cached_daily(self, symbol, adjustment, period, cutoff):
        cached = self.warehouse_daily(symbol, adjustment, period, cutoff)
        if not cached[0] and adjustment == "qfq" and cnkey(symbol):
            raw = self.warehouse_daily(symbol, "raw", period, cutoff)
            if raw[0]:
                return raw
        return cached

    async def minute_fallback(self, symbol, cutoff, *, preferred=None):
        """Minute bars from alt channels when the primary minute feed comes back empty."""
        for provider in chain_for("intraday", market_for(symbol), preferred=preferred):
            fetch = INTRADAY_CHANNELS.get(provider)
            if fetch is None:
                continue
            try:
                rows, previous, url = await fetch(self.client, symbol, cutoff)
            except (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError, AttributeError):
                continue
            if rows:
                return rows, "raw", url, previous
        return [], "raw", None, None

    async def regional_snapshot(self, symbol):
        try:
            payload = await self.regional_data(self.client, symbol, "5d")
            return regional_quote(payload, symbol)
        except (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError, OverflowError, RuntimeError):
            return None

    async def announcements(self, symbol):
        if symbol in INDEX_SYMBOLS:
            return {"items": [], "financials": []}
        if market_for(symbol) == "US":
            return await self.us_announcements(symbol)
        if market_for(symbol) == "HK":
            return await self.hk_announcements(symbol)
        if not cnkey(symbol):
            return {"items": [], "financials": []}
        code = symbol[2:]
        hit = self.ann_cache.get(symbol)
        if hit and monotonic() - hit[0] < 900:
            return hit[1]
        async with self.ann_slots:
            search = await self.client.post(CNINFO + "/information/topSearch/query", data={"keyWord": code, "maxNum": 5})
            search.raise_for_status()
            raw_items = search.json()
            issuer_id = next((item["orgId"] for item in raw_items if isinstance(item, dict)
                              and item.get("code") == code and isinstance(item.get("orgId"), str)
                              and re.fullmatch(r"[A-Za-z0-9_-]{1,40}", item["orgId"])), None) if isinstance(raw_items, list) else None
            if not issuer_id:
                return {"items": [], "financials": []}
            params = {
                "stock": code + "," + issuer_id, "column": {"sh": "sse", "sz": "szse", "bj": "bjse"}[symbol[:2]],
                "pageNum": 1, "pageSize": 10, "tabName": "fulltext",
            }
            url = CNINFO + "/hisAnnouncement/query"
            response, financial_response = await asyncio.gather(self.client.post(url, data=params),
                self.client.post(url, data={**params, "category": FINANCIAL_CATEGORY}), return_exceptions=True)
            if isinstance(response, Exception):
                raise response
            response.raise_for_status()
            result = {"items": announcement_items(response.json(), code, issuer_id), "financials": None}
            if isinstance(financial_response, httpx.Response) and financial_response.is_success:
                try:
                    reports = announcement_items(financial_response.json(), code, issuer_id)
                    result["financials"] = [row for row in reports if "摘要" not in row["title"]][:4]
                except (ValueError, TypeError, AttributeError):
                    pass
            self.ann_cache[symbol] = (monotonic(), result)
            self.ann_cache.move_to_end(symbol)
            if len(self.ann_cache) > 200:
                self.ann_cache.popitem(last=False)
            return result

    async def hk_announcements(self, symbol):
        """HKEXnews answers a single-company GET with the newest 100 filings; it cannot filter by date."""
        hit = self.ann_cache.get(symbol)
        if hit and monotonic() - hit[0] < 900:
            return hit[1]
        rows = await hkex_announcements(self.client, symbol, now())
        result = {"items": [{"title": row["title"], "date": row["date"], "url": row["url"]} for row in rows],
                  "financials": [row for row in rows if "业绩" in row["title"]][:4]}
        self.ann_cache[symbol] = (monotonic(), result)
        self.ann_cache.move_to_end(symbol)
        if len(self.ann_cache) > 200:
            self.ann_cache.popitem(last=False)
        return result

    async def us_announcements(self, symbol):
        """EDGAR is the official US disclosure channel; it answers only to a declared tool agent."""
        hit = self.ann_cache.get(symbol)
        if hit and monotonic() - hit[0] < 900:
            return hit[1]
        rows = await edgar_filings(self.client, symbol, now())
        result = {"items": [{"title": row["title"], "date": row["filed"], "url": row["url"]} for row in rows],
                  "financials": None}
        self.ann_cache[symbol] = (monotonic(), result)
        self.ann_cache.move_to_end(symbol)
        if len(self.ann_cache) > 200:
            self.ann_cache.popitem(last=False)
        return result


def ticker(raw):
    try:
        return normalize(raw)
    except ValueError as exc:
        raise HTTPException(422, "请输入有效的证券代码") from exc


def local_chart_origin(request: Request, response: Response):
    """Allow the local Flutter web client to read public charts, without credentials."""
    origin = request.headers.get("origin", "")
    if LOCAL_ORIGIN.fullmatch(origin) and LOCAL_HOST.fullmatch(request.headers.get("host", "")):
        response.headers["Access-Control-Allow-Origin"] = origin
        response.headers["Vary"] = "Origin"


@router.get("/series", dependencies=[Depends(local_chart_origin)], response_model=dict[str, Any])
async def series(request: Request, symbol: str, period: str = "day", adjustment: str = "qfq",
                 provider: str | None = None):
    key = ticker(symbol)
    if period not in PERIODS or adjustment not in ("raw", "qfq"):
        raise HTTPException(422, "不支持的行情周期或复权方式")
    if provider is not None and not re.fullmatch(r"[a-z][a-z0-9_]{1,39}", provider):
        raise HTTPException(422, "数据源标识格式不正确")
    try:
        research = request.app.state.market_research
        cutoff = now()
        if cnkey(key) and period in ("day", "week", "month") and not provider:
            try:
                async with asyncio.timeout(14):
                    rows, actual, source, previous = await research.series(key, period, adjustment, cutoff)
            except TimeoutError:
                rows, actual, source, previous = research.cached_daily(key, adjustment, period, cutoff)
                if not rows:
                    raise
        else:
            rows, actual, source, previous = await research.series(key, period, adjustment, cutoff,
                                                                   preferred=provider)
    except DATA_ERRORS:
        raise HTTPException(502, "行情源暂未返回可用数据") from None
    # Price-limit QC only makes sense on raw daily closes: qfq rows rescale around
    # ex-dates and rolled week/month bars have no daily band.
    qc = limit_violations(rows, key) if period == "day" and actual == "raw" else []
    return {"symbol": key, "period": period, "adjustment": actual, "source": source, "previous_close": previous,
            "stale": source == "warehouse", "rows": rows, "qc_violations": qc}


@router.get("/factors/{symbol}", dependencies=[Depends(local_chart_origin)], response_model=dict[str, Any])
async def factors_route(request: Request, symbol: str):
    """Expose the shared point-in-time factor snapshot with its market evidence."""
    result = await series(request, symbol, "day", "qfq")
    rows = [{**row, "date": row["time"]} for row in result["rows"][-260:]]
    return {"symbol": result["symbol"], "as_of": rows[-1]["date"] if rows else None,
            "source": result["source"], "adjustment": result["adjustment"], "stale": result["stale"],
            "factors": factor_snapshot(rows) if rows else {}}


@router.get("/warehouse", response_model=dict[str, Any])
def warehouse(request: Request):
    """What the local store holds and which feeds are healthy."""
    store = getattr(request.app.state, "warehouse", None)
    if store is None:
        raise HTTPException(503, "本机行情仓库未启用")
    return store.summary()


@router.get("/feeds", response_model=dict[str, Any])
def feeds(request: Request):
    """Channel agreement for the watch list: which secondary source was compared, and how far apart."""
    bus = getattr(request.app.state, "feed_bus", None)
    if bus is None:
        raise HTTPException(503, "行情通道仲裁未启用")
    market = getattr(request.app.state, "market", None)
    stored = {} if market is None else {symbol: (quote["price"], bool(quote.get("realtime")), quote["as_of"])
                                       for symbol, quote in sorted(market.quotes.items())}
    return {"rounds": bus.rounds, "watched": sorted(market.symbols()) if market else [],
            "stored": stored, **bus.summary()}


def _provider_spec(spec):
    """Serialize a ProviderSpec for the workbench data-source panel."""
    return {
        "id": spec.id,
        "name": spec.name,
        "license": spec.license,
        "official": spec.official,
        "requires_key": spec.requires_key,
        "rate_limit": spec.rate_limit,
        "burst": spec.burst,
        "capabilities": [
            {
                "name": cap.name,
                "markets": sorted(cap.markets),
                "history": cap.history,
                "realtime": cap.realtime,
                "delay_seconds": cap.delay_seconds,
                "weight": cap.weight,
            }
            for cap in spec.capabilities
        ],
    }


@router.get("/providers", response_model=dict[str, Any])
def providers(request: Request):
    """Installed market data providers plus adapter runtime circuit/rate-gate health."""
    payload: dict[str, Any] = {"providers": [_provider_spec(spec) for spec in PROVIDERS.values()]}
    facade = getattr(request.app.state, "market_facade", None)
    runtime = getattr(facade, "runtime", None) if facade is not None else None
    if runtime is not None and hasattr(runtime, "health_snapshot"):
        payload["adapter_health"] = runtime.health_snapshot()
    return payload


@router.get("/fundamentals/{symbol}", dependencies=[Depends(local_chart_origin)], response_model=dict[str, Any])
async def fundamentals_route(request: Request, symbol: str):
    """Quarterly figures as numbers for mainland listings; other markets answer with an empty series."""
    key = ticker(symbol)
    if key in INDEX_SYMBOLS or market_for(key) != "CN":
        return {"symbol": key, "source": None, "rows": []}
    return await financial_data(request.app.state.market_research, key, now())


@router.get("/pool/{kind}", response_model=dict[str, Any])
async def pool_route(request: Request, kind: str):
    """涨停池 / 跌停池.  An empty board means the feed gave no rows, not that nothing moved."""
    if kind not in POOL_KINDS:
        raise HTTPException(422, "只支持涨停池 zt 与跌停池 dt")
    from firewatch_adapters.access import get_facade
    from firewatch_adapters.ports import AllSourcesFailedError
    facade = get_facade(request)
    try:
        env = await facade.limit_pool(request.app.state.market_research.client, kind, now())
    except AllSourcesFailedError:
        raise HTTPException(502, "涨跌池数据源暂未返回可用数据") from None
    result = {"date": env.meta.get("date"), "count": env.meta.get("count") or len(env.data), "rows": env.data}
    if env.meta.get("basis"):
        result["basis"] = env.meta["basis"]
    return {"kind": kind, **result, "source": env.source, "partial": env.partial, "stale": env.stale,
            "degraded": env.degraded}


@router.get("/calendar/{market}", response_model=dict[str, Any])
async def calendar_route(request: Request, market: str, start: str, end: str):
    """Trading days read from the local warehouse: a day with a bar is a day the market traded."""
    def _body():
        store = getattr(request.app.state, "warehouse", None)
        if store is None:
            raise HTTPException(503, "本机行情仓库未启用")
        if market not in CALENDAR_INDEX:
            raise HTTPException(422, "该市场暂未接入交易日历")
        try:
            begin, finish = date.fromisoformat(start), date.fromisoformat(end)
        except ValueError as exc:
            raise HTTPException(422, "日期格式应为 YYYY-MM-DD") from exc
        if finish < begin:
            raise HTTPException(422, "结束日期早于开始日期")
        reference = CALENDAR_INDEX[market]
        rows = store.rows(reference, "raw", begin, finish)
        return {"market": market, "reference": reference, "start": str(begin), "end": str(finish),
                "open_days": [row["time"] for row in rows], "holes": store.gaps(reference, "raw", begin, finish)}
    return await run_in_threadpool(_body)


def index_key(raw):
    """Index symbols the app knows, plus the pseudo codes whose lists the exchanges publish directly."""
    s = raw.strip().upper()
    if s in HKEX_INDEXES or s == "NASDAQ100":
        return s
    if re.fullmatch(r"(?:SH|SZ)0\d{5}", s):
        return s.lower()
    try:
        return normalize(raw)
    except ValueError as exc:
        raise HTTPException(422, "请输入有效的指数代码") from exc


def note_health(request, provider, ok, message=None):
    """A disclosure or constituent read should show up in the data-source panel, not only in the response."""
    store = getattr(request.app.state, "warehouse", None)
    if store is None or provider is None:
        return
    try:
        store.health(provider, ok, message)
    except Exception:  # a locked warehouse must not turn a read into an error
        pass


@router.get("/constituents/{index}", response_model=dict[str, Any])
async def constituents_route(request: Request, index: str):
    """指数成分。Only the indices a free official source publishes are answered; the rest say so."""
    key = index_key(index)
    provider = constituent_source(key)[0]
    try:
        result = await constituents(request.app.state.market_research.client, key, now())
    except (httpx.HTTPError, KeyError, ValueError, TypeError, AttributeError) as exc:
        # Nasdaq's list endpoint is behind Akamai and can take longer than our timeout to answer.
        if not isinstance(exc, CircuitOpenError):
            # A breaker skip is a deliberate decision, not a feed failure (see the
            # warehouse ledger); answer 502 without polluting the data-source panel.
            note_health(request, provider, False, type(exc).__name__)
        raise HTTPException(502, "成分数据源暂未返回可用数据") from None
    if result is None:
        # No rows is a source limitation (top-10 only, no free table), not a broken channel.
        if key in HK_INDEXES:
            raise HTTPException(422, "恒生系列指数没有免费机器可读的成分表（官方站点需授权）")
        raise HTTPException(422, "该指数暂未接入成分数据")
    note_health(request, result["source"], True)
    return {"index": key, **result}


@router.get("/disclosures", response_model=dict[str, Any])
async def disclosures(request: Request, symbol: str):
    key = ticker(symbol)
    provider = {"HK": "hkex", "US": "edgar"}.get(market_for(key), "cninfo")
    try:
        result = await request.app.state.market_research.announcements(key)
    except (httpx.HTTPError, KeyError, ValueError, TypeError, AttributeError) as exc:
        if not isinstance(exc, CircuitOpenError):
            # A breaker skip is a deliberate decision, not a feed failure (see the
            # warehouse ledger); answer 502 without polluting the data-source panel.
            note_health(request, provider, False, type(exc).__name__)
        raise HTTPException(502, "公告源暂未返回可用数据") from None
    note_health(request, provider, True)
    return {"symbol": key, **result}


@router.get("/company/{section}", response_model=dict[str, Any])
async def company_section(request: Request, section: str, symbol: str):
    key = ticker(symbol)
    if section not in SECTIONS or key in INDEX_SYMBOLS:
        raise HTTPException(422, "请输入支持公司资料的证券与标签")
    if market_for(key) in REGIONAL_MARKETS:
        return {"symbol": key, "items": [], "source": None}
    if section == "financials" and cnkey(key):
        return await financial_data(request.app.state.market_research, key, now(), company=True)
    try:
        result = await request.app.state.market_research.company.section(key, section, now())
    except (httpx.HTTPError, KeyError, ValueError, TypeError, AttributeError, RuntimeError, OverflowError):
        raise HTTPException(502, "资料源暂未返回可用数据") from None
    return {"symbol": key, **result}
