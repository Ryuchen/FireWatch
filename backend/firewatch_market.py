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
from firewatch_regional import REGIONAL_MARKETS, regional_quote, regional_source
from firewatch_sources import DAILY_URL, INDEX_SYMBOLS, MINUTE_URL, cnkey, exchange_timezone, market_for, normalize, now, tencent_code

router = APIRouter(prefix="/api/market")
LINE_URL = "https://web.ifzq.gtimg.cn/appstock/app/minute/query"
US_DAILY_URL = "https://web.ifzq.gtimg.cn/appstock/app/usfqkline/get"
CNINFO = "https://www.cninfo.com.cn/new"
PERIODS = ("line", "day", "week", "month", "m15", "m30", "m60")
FINANCIAL_CATEGORY = "category_ndbg_szsh;category_bndbg_szsh;category_yjdbg_szsh;category_sjdbg_szsh;"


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
            payload = await self._get(self.client, (period, symbol), LINE_URL, {"code": code})
            rows, previous = intraday_values(payload["data"][code], code, symbol, cutoff)
            return rows, "raw", f"{LINE_URL}?code={code}", previous
        if period.startswith("m") and period != "month":
            if not cnkey(symbol):
                return [], "raw", None, None
            param = f"{code},{period},,320"
            payload = await self._get(self.client, (period, symbol), MINUTE_URL, {"param": param})
            rows = []
            zone = exchange_timezone(symbol)
            for stamp, opening, close, high, low, volume, *_ in payload["data"][code][period]:
                at = datetime.strptime(stamp, "%Y%m%d%H%M").replace(tzinfo=zone)
                if at <= cutoff:
                    rows.append(dict(time=at.isoformat(timespec="minutes"), open=float(opening), close=float(close),
                                     high=float(high), low=float(low), volume=float(volume)))
            return valid_rows(rows, symbol), "raw", f"{MINUTE_URL}?param={param}", None
        param = f"{code},day,,,540,{adjustment if adjustment == 'qfq' else 'bfq'}"
        url = DAILY_URL if cnkey(symbol) or symbol.endswith(".HK") else US_DAILY_URL
        payload = await self._get(self.client, ("stock-daily", symbol, adjustment), url, {"param": param})
        if url == US_DAILY_URL and adjustment == "raw" and not ((payload.get("data") or {}).get(code) or {}).get("day"):
            # The US feed can expose unadjusted day bars only under the qfq request parameter.
            param = f"{code},day,,,540,qfq"
            candidate = await self._get(self.client, ("stock-daily", symbol, "qfq"), url, {"param": param})
            daily, actual = parse_daily(candidate, symbol, cutoff)
            if actual != "raw":
                return [], "raw", None, None
        else:
            daily, actual = parse_daily(payload, symbol, cutoff)
        for row in daily:
            row["time"] = row.pop("date")
        bars = valid_rows(daily, symbol)
        if period != "day":
            bars = rollup(bars, period)
        return bars, actual, f"{url}?param={param}", None

    async def regional_snapshot(self, symbol):
        try:
            payload = await self.regional_data(self.client, symbol, "5d")
            return regional_quote(payload, symbol)
        except (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError, OverflowError, RuntimeError):
            return None

    async def announcements(self, symbol):
        if not cnkey(symbol) or symbol in INDEX_SYMBOLS:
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
    return {"symbol": key, "period": period, "adjustment": actual, "source": source, "previous_close": previous, "rows": rows}


@router.get("/disclosures")
async def disclosures(request: Request, symbol: str):
    key = ticker(symbol)
    try:
        result = await request.app.state.market_research.announcements(key)
    except (httpx.HTTPError, KeyError, ValueError, TypeError, AttributeError):
        raise HTTPException(502, "公告源暂未返回可用数据") from None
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
