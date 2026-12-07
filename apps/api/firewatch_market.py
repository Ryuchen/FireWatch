"""Read-only quotes, chart series, and issuer disclosures for the market workspace."""

import asyncio
from collections import OrderedDict
from datetime import date, datetime
from math import isfinite
import re
from time import monotonic

from fastapi import APIRouter, HTTPException, Request
import httpx

from firewatch_chat import Research, parse_daily
from firewatch_company import CompanyResearch, SECTIONS
from firewatch_breaker import CircuitOpenError
from firewatch_data import BAR_CHANNELS, INTRADAY_CHANNELS, chain_for
from firewatch_edgar import edgar_filings
from firewatch_financial_series import financial_series
from firewatch_hkex import hkex_announcements
from firewatch_indices import HKEX_INDEXES, constituent_source, constituents
from firewatch_pool import POOL_KINDS, eastmoney_pool
from firewatch_regional import REGIONAL_MARKETS, regional_quote, regional_source
from firewatch_sources import (DAILY_URL, HK_INDEXES, INDEX_SYMBOLS, MINUTE_URL, cnkey, exchange_timezone,
                               market_for, normalize, now, tencent_code)

router = APIRouter(prefix="/api/market")
LINE_URL = "https://web.ifzq.gtimg.cn/appstock/app/minute/query"
US_DAILY_URL = "https://web.ifzq.gtimg.cn/appstock/app/usfqkline/get"
CNINFO = "https://www.cninfo.com.cn/new"
PERIODS = ("line", "day", "week", "month", "m15", "m30", "m60")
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


def rollup(rows, period):
    groups = OrderedDict()
    for row in rows:
        day = date.fromisoformat(row["time"])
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
        if price is None or price <= 0 or total is None or total < 0:
            continue
        at = datetime.strptime(stamp + parts[0], "%Y%m%d%H%M").replace(tzinfo=zone)
        if at <= cutoff:
            rows[at] = (price, total)
    out, prior = [], 0
    for at, (price, cumulative) in sorted(rows.items()):
        amount = (cumulative - prior) * (100 if mainland else 1) if cumulative >= prior else None
        out.append({"time": at.isoformat(timespec="minutes"), "close": price, "volume": amount})
        prior = cumulative
    return out, previous if previous and previous > 0 else None


class MarketResearch(Research):
    def __init__(self, client):
        super().__init__()
        self.client = client
        self.company = CompanyResearch(self)
        self.ann_cache = OrderedDict()
        self.ann_slots = asyncio.Semaphore(4)
        self.warehouse = None

    async def series(self, symbol, period, adjustment, cutoff):
        if market_for(symbol) in REGIONAL_MARKETS:
            if period not in ("day", "week", "month"):
                return [], "raw", None, None
            rows, actual = await self.daily(self.client, symbol, cutoff)
            for row in rows:
                row["time"] = row.pop("date")
            return rows if period == "day" else rollup(rows, period), actual, regional_source(symbol), None
        code = tencent_code(symbol)
        if period == "line":
            try:
                payload = await self._get(self.client, (period, symbol), LINE_URL, {"code": code})
                rows, previous = intraday_values(payload["data"][code], code, symbol, cutoff)
            except (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError, AttributeError):
                rows, previous = [], None
            if rows:
                return rows, "raw", f"{LINE_URL}?code={code}", previous
            return await self.minute_fallback(symbol, cutoff)
        if period.startswith("m") and period != "month":
            if not cnkey(symbol):
                return await self.minute_fallback(symbol, cutoff)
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
        if period != "day":
            bars = rollup(bars, period)
        if self.warehouse is not None and actual == adjustment:
            bars, deeper = self.warehouse.deepen(symbol, adjustment, period, bars)
            return bars, actual, f"{url}?param={param}" + (" +warehouse" if deeper else ""), None
        return bars, actual, f"{url}?param={param}", None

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

    def warehouse_daily(self, symbol, adjustment, period):
        """Offline degradation: whatever we already stored, flagged so the UI can call it stale."""
        if self.warehouse is None:
            return [], adjustment, None, None
        rows, _ = self.warehouse.deepen(symbol, adjustment, period, [])
        return rows, adjustment, "warehouse" if rows else None, None

    async def daily_fallback(self, symbol, period, adjustment, cutoff):
        """Alt channels when the primary daily feed returns nothing; rows arrive already normalised."""
        chain = chain_for("bars", market_for(symbol))[1:]
        # Sina serves raw CN bars only, so a qfq request that finds nothing on the first pass
        # degrades to raw instead of handing the UI an empty series.
        passes = (adjustment, "raw") if adjustment == "qfq" else (adjustment,)
        for basis in passes:
            for provider in chain:
                fetch = BAR_CHANNELS.get(provider)
                if fetch is None:
                    continue
                try:
                    rows, got, url = await fetch(self.client, symbol, period, basis, cutoff)
                except (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError, AttributeError):
                    continue
                if rows:
                    return rows if period == "day" else rollup(rows, period), got, url, None
        return self.warehouse_daily(symbol, adjustment, period)

    async def minute_fallback(self, symbol, cutoff):
        """Minute bars from alt channels when the primary minute feed comes back empty."""
        for provider in chain_for("intraday", market_for(symbol))[1:]:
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
            issuer_id = next((item["orgId"] for item in search.json() if item.get("code") == code
                              and re.fullmatch(r"\d+", item.get("orgId") or "")), None)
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


@router.get("/series")
async def series(request: Request, symbol: str, period: str = "day", adjustment: str = "qfq"):
    key = ticker(symbol)
    if period not in PERIODS or adjustment not in ("raw", "qfq"):
        raise HTTPException(422, "不支持的行情周期或复权方式")
    try:
        rows, actual, source, previous = await request.app.state.market_research.series(key, period, adjustment, now())
    except (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError, AttributeError, RuntimeError, OverflowError):
        raise HTTPException(502, "行情源暂未返回可用数据") from None
    # Price-limit QC only makes sense on raw daily closes: qfq rows rescale around
    # ex-dates and rolled week/month bars have no daily band.
    qc = limit_violations(rows, key) if period == "day" and actual == "raw" else []
    return {"symbol": key, "period": period, "adjustment": actual, "source": source, "previous_close": previous,
            "stale": source == "warehouse", "rows": rows, "qc_violations": qc}


@router.get("/warehouse")
async def warehouse(request: Request):
    """What the local store holds and which feeds are healthy."""
    store = getattr(request.app.state, "warehouse", None)
    if store is None:
        raise HTTPException(503, "本机行情仓库未启用")
    return store.summary()


@router.get("/feeds")
async def feeds(request: Request):
    """Channel agreement for the watch list: which secondary source was compared, and how far apart."""
    bus = getattr(request.app.state, "feed_bus", None)
    if bus is None:
        raise HTTPException(503, "行情通道仲裁未启用")
    market = getattr(request.app.state, "market", None)
    stored = {} if market is None else {symbol: (quote["price"], bool(quote.get("realtime")), quote["as_of"])
                                       for symbol, quote in sorted(market.quotes.items())}
    return {"rounds": bus.rounds, "watched": sorted(market.symbols()) if market else [],
            "stored": stored, **bus.summary()}


@router.get("/fundamentals/{symbol}")
async def fundamentals_route(request: Request, symbol: str):
    """Quarterly figures as numbers for mainland listings; other markets answer with an empty series."""
    key = ticker(symbol)
    if key in INDEX_SYMBOLS or market_for(key) != "CN":
        return {"symbol": key, "source": None, "rows": []}
    try:
        rows = await financial_series(request.app.state.market_research.client, key, now())
    except (httpx.HTTPError, KeyError, ValueError, TypeError, AttributeError):
        raise HTTPException(502, "财务数据源暂未返回可用数据") from None
    return {"symbol": key, "source": rows[0]["provider"] if rows else None, "rows": rows}


@router.get("/pool/{kind}")
async def pool_route(request: Request, kind: str):
    """涨停池 / 跌停池.  An empty board means the feed gave no rows, not that nothing moved."""
    if kind not in POOL_KINDS:
        raise HTTPException(422, "只支持涨停池 zt 与跌停池 dt")
    try:
        result = await eastmoney_pool(request.app.state.market_research.client, kind, now())
    except (httpx.HTTPError, KeyError, ValueError, TypeError, AttributeError):
        raise HTTPException(502, "涨跌池数据源暂未返回可用数据") from None
    return {"kind": kind, **result}


@router.get("/calendar/{market}")
async def calendar_route(request: Request, market: str, start: str, end: str):
    """Trading days read from the local warehouse: a day with a bar is a day the market traded."""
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


@router.get("/constituents/{index}")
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


@router.get("/disclosures")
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


@router.get("/company/{section}")
async def company_section(request: Request, section: str, symbol: str):
    key = ticker(symbol)
    if section not in SECTIONS or key in INDEX_SYMBOLS:
        raise HTTPException(422, "请输入支持公司资料的证券与标签")
    if market_for(key) in REGIONAL_MARKETS:
        return {"symbol": key, "items": [], "source": None}
    try:
        result = await request.app.state.market_research.company.section(key, section, now())
    except (httpx.HTTPError, KeyError, ValueError, TypeError, AttributeError, RuntimeError, OverflowError):
        raise HTTPException(502, "资料源暂未返回可用数据") from None
    return {"symbol": key, **result}
