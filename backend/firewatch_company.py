"""Public company research data from Eastmoney, with market-specific field mappings."""

import asyncio
from datetime import date
from html import unescape
import json
from math import isfinite
import re
from urllib.parse import urlencode, urlsplit, urlunsplit

import httpx

from firewatch_data import EM_REFERER, EM_UA
from firewatch_sources import CN, cnkey, exchange_timezone

F10 = "https://emweb.securities.eastmoney.com"
DATACENTER = "https://datacenter.eastmoney.com/securities/api/data/v1/get"
NEWS = "https://search-api-web.eastmoney.com/search/jsonp"
FLOW = "https://push2his.eastmoney.com/api/qt/stock/fflow/daykline/get"
FLOW_HISTORY_LIMIT = 120
SUGGEST = "https://searchapi.eastmoney.com/api/suggest/get"
SECTIONS = ("profile", "news", "financials", "flow", "holders")
FLOW_FIELDS = ("main", "small", "medium", "large", "extra_large")
A_FINANCE = {
    "revenue": "TOTALOPERATEREVE", "revenue_yoy": "TOTALOPERATEREVETZ",
    "profit": "PARENTNETPROFIT", "profit_yoy": "PARENTNETPROFITTZ", "adjusted_profit": "KCFJCXSYJLR",
    "eps": "EPSJB", "roe": "ROEJQ", "gross_margin": "XSMLL", "debt_ratio": "ZCFZL",
    "cash_per_share": "MGJYXJJE",
}
HK_FINANCE = {
    "revenue": "OPERATE_INCOME", "revenue_yoy": "OPERATE_INCOME_YOY",
    "profit": "HOLDER_PROFIT", "profit_yoy": "HOLDER_PROFIT_YOY", "eps": "BASIC_EPS",
    "roe": "ROE_AVG", "gross_margin": "GROSS_PROFIT_RATIO", "debt_ratio": "DEBT_ASSET_RATIO",
    "cash_per_share": "PER_NETCASH_OPERATE",
}
US_FINANCE = {**HK_FINANCE, "profit": "PARENT_HOLDER_NETPROFIT", "profit_yoy": "PARENT_HOLDER_NETPROFIT_YOY"}


def clean(value, limit=240):
    if not isinstance(value, str):
        return None
    return " ".join(re.sub(r"<[^>]*>", "", unescape(value)).split())[:limit] or None


def numeric(value):
    if isinstance(value, bool):
        return None
    try:
        value = float(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return value if isfinite(value) else None


def day(value, cutoff):
    if not isinstance(value, str):
        return None
    try:
        parsed = date.fromisoformat(value[:10])
    except ValueError:
        return None
    return parsed.isoformat() if parsed <= cutoff else None


def https_url(value, domain=None):
    if not isinstance(value, str) or not value or re.search(r"[\s\\]", value):
        return None
    try:
        parsed = urlsplit(value if "://" in value else "https://" + value)
        host = parsed.hostname
        if (parsed.scheme not in ("http", "https") or not host or not re.fullmatch(r"[\w.-]+\.[a-zA-Z]{2,}", host)
                or parsed.username or parsed.password or parsed.port):
            return None
        if domain and host != domain and not host.endswith("." + domain):
            return None
        return urlunsplit(("https", host, parsed.path, parsed.query, ""))
    except ValueError:
        return None


def security_code(symbol):
    if cnkey(symbol):
        return symbol[2:] + "." + symbol[:2].upper()
    if symbol.endswith(".HK"):
        return symbol[:-3].zfill(5) + ".HK"
    return symbol


def matches(row, symbol):
    code = security_code(symbol)
    if cnkey(symbol) or symbol.endswith(".HK"):
        return row.get("SECUCODE") == code
    return row.get("SECURITY_CODE") == code


def source_link(symbol, section):
    code = security_code(symbol)
    if cnkey(symbol):
        pages = {"profile": "CompanySurvey/Index", "financials": "NewFinanceAnalysis/Index",
                 "holders": "ShareholderResearch/Index"}
        if section == "flow":
            return f"https://data.eastmoney.com/zjlx/{symbol[2:]}.html"
        return f"{F10}/PC_HSF10/{pages[section]}?code={symbol.upper()}"
    if symbol.endswith(".HK"):
        if section == "flow":
            return f"https://quote.eastmoney.com/hk/{code[:-3]}.html"
        pages = {"profile": "CoreReading", "financials": "FinancialAnalysis", "holders": "MajorShareholder"}
        return f"{F10}/PC_HKF10/pages/home/index.html?{urlencode({'code': code[:-3], 'type': 'web'})}#/{pages[section]}"
    if section == "flow":
        return f"https://quote.eastmoney.com/us/{symbol}.html"
    pages = {"profile": "gsgk", "financials": "cwfx", "holders": "gbgd"}
    return f"{F10}/PC_USF10/pages/index.html?{urlencode({'code': symbol, 'type': 'web'})}#/{pages[section]}"


def parse_profile(row, listing, cutoff):
    return {
        "name": clean(row.get("ORG_NAME")), "short_name": clean(row.get("SECURITY_NAME_ABBR")),
        "english_name": clean(row.get("ORG_NAME_EN") or row.get("ORG_EN_ABBR")),
        "industry": clean(row.get("INDUSTRYCSRC1") or row.get("BELONG_INDUSTRY")),
        "exchange": clean(row.get("TRADE_MARKET") or row.get("BELONG_MARKET")),
        "founded": day(listing.get("FOUND_DATE") or row.get("FOUND_DATE"), cutoff),
        "listed": day(listing.get("LISTING_DATE") or row.get("LISTING_DATE"), cutoff),
        "employees": numeric(row.get("EMP_NUM")), "chair": clean(row.get("CHAIRMAN")),
        "address": clean(row.get("ADDRESS")), "site": https_url(row.get("ORG_WEB")),
        "description": clean(row.get("ORG_PROFILE"), 1600), "business": clean(row.get("BUSINESS_SCOPE"), 1100),
    }


def parse_financials(rows, symbol, cutoff):
    fields = A_FINANCE if cnkey(symbol) else HK_FINANCE if symbol.endswith(".HK") else US_FINANCE
    records = {}
    for row in rows:
        if not matches(row, symbol):
            continue
        end = day(row.get("REPORT_DATE"), cutoff)
        published = day(row.get("NOTICE_DATE"), cutoff)
        if not end or (row.get("NOTICE_DATE") and not published):
            continue
        kind = clean(row.get("REPORT_DATE_NAME") or row.get("REPORT_DATA_TYPE") or row.get("REPORT_TYPE"))
        if not kind:
            continue
        fields_out = {name: numeric(row.get(key)) for name, key in fields.items()}
        if all(value is None for value in fields_out.values()):
            continue
        # Hong Kong data contains both issuer and normalized fields. Show the source's explicit currency.
        currency = clean(row.get("CURRENCY_ABBR") or row.get("CURRENCY"))
        item = {"date": end, "published": published, "kind": kind, "currency": currency, **fields_out}
        records.setdefault((end, kind), item)
    return sorted(records.values(), key=lambda row: row["date"], reverse=True)[:8]


def decode_jsonp(response):
    text = response.text.strip().removesuffix(";")
    if not text.startswith("firewatch(") or not text.endswith(")"):
        raise ValueError("unexpected news response")
    return json.loads(text[len("firewatch("):-1])


def parse_news(rows, names, cutoff):
    tokens = [name for name in names if name]
    patterns = [re.compile(r"(?<![A-Za-z0-9])" + re.escape(name) + r"(?![A-Za-z0-9])", re.I)
                for name in tokens]
    items = {}
    for row in rows:
        title = clean(row.get("title"))
        published = row.get("date")
        stamp = day(published, cutoff)
        url = https_url(row.get("url"), "eastmoney.com")
        if not (title and stamp and url):
            continue
        if not any(pattern.search(title + " " + (clean(row.get("content"), 3000) or "")) for pattern in patterns):
            continue
        items.setdefault(url, {"title": title, "date": published[:19], "media": clean(row.get("mediaName")), "url": url})
    return sorted(items.values(), key=lambda row: row["date"], reverse=True)[:12]


def parse_flow(data, market, code, cutoff):
    if not data:
        return []
    if data.get("code") != code or str(data.get("market")) != market:
        raise ValueError("flow response for another security")
    records = {}
    for record in data.get("klines") or []:
        parts = record.split(",")
        if len(parts) != 11 or not (stamp := day(parts[0], cutoff)):
            continue
        totals = {name: numeric(value) for name, value in zip(FLOW_FIELDS, parts[1:6])}
        ratios = {name: numeric(value) for name, value in zip(FLOW_FIELDS, parts[6:])}
        if totals["main"] is not None:
            records[stamp] = {"date": stamp, **totals, "ratios": ratios}
    return sorted(records.values(), key=lambda row: row["date"], reverse=True)[:FLOW_HISTORY_LIMIT]


def parse_a_holders(data, symbol, cutoff):
    counts = []
    for row in data.get("gdrs") or []:
        stamp = day(row.get("END_DATE"), cutoff)
        count = numeric(row.get("HOLDER_TOTAL_NUM"))
        if matches(row, symbol) and stamp and count is not None and count > 0:
            counts.append({"date": stamp, "count": count, "change_pct": numeric(row.get("TOTAL_NUM_RATIO")),
                           "average_shares": numeric(row.get("AVG_FREE_SHARES"))})
    panels = {}
    for key, ratio in (("sdgd", "HOLD_NUM_RATIO"), ("sdltgd", "FREE_HOLDNUM_RATIO")):
        positions = []
        for row in data.get(key) or []:
            stamp, name = day(row.get("END_DATE"), cutoff), clean(row.get("HOLDER_NAME"))
            if matches(row, symbol) and stamp and name:
                change = row.get("HOLD_NUM_CHANGE")
                amount = numeric(change)
                positions.append({"date": stamp, "name": name, "rank": numeric(row.get("HOLDER_RANK")),
                                  "shares": numeric(row.get("HOLD_NUM")), "ratio": numeric(row.get(ratio)),
                                  "change": amount, "note": clean(change) if amount is None else None})
        latest = max((row["date"] for row in positions), default=None)
        panels[key] = sorted((row for row in positions if row["date"] == latest), key=lambda row: row["rank"] or 99)[:10]
    return {"counts": sorted(counts, key=lambda row: row["date"], reverse=True)[:10],
            "positions": panels["sdgd"], "float_positions": panels["sdltgd"]}


def parse_intl_holders(rows, symbol, cutoff, *, event=False):
    hk = symbol.endswith(".HK")
    result = []
    for row in rows:
        stamp = day(row.get("EVENT_DATE" if event else "REPORT_DATE"), cutoff)
        name = clean(row.get("HOLDER_NAME" if hk else "ORG_NAME"))
        if not (matches(row, symbol) and stamp and name):
            continue
        if hk and event:
            shares, ratio, change = "AFTER_HOLD_SHARES", "AFTER_HOLD_RATIO", "CHANGE_SHARES"
        elif hk:
            shares, ratio, change = "TOTAL_SHARES", "TOTAL_SHARES_RATIO", None
        else:
            shares, ratio, change = "HOLD_SHARES", "HOLD_RATIO", "CHANGE_SHARES"
        result.append({"date": stamp, "name": name, "shares": numeric(row.get(shares)), "ratio": numeric(row.get(ratio)),
                       "change": numeric(row.get(change)), "note": clean(row.get("CHANGE_TYPE" if event else "EQUITY_TYPE"))})
    if not event and result:
        latest = max(row["date"] for row in result)
        result = [row for row in result if row["date"] == latest]
    return result[:12]


class CompanyResearch:
    def __init__(self, market):
        self.market = market

    async def _get(self, tag, url, params, *, decoder=None, ttl=900, headers=None):
        return await self.market._get(self.market.client, ("company", *tag), url, params,
                                      decoder=decoder, ttl=ttl, headers=headers)

    async def _a(self, symbol, route, **params):
        return await self._get((route, symbol), f"{F10}/PC_HSF10/{route}", {"code": symbol.upper(), **params})

    async def _international(self, symbol, report, sort, page_size=12, sort_types="-1"):
        code = security_code(symbol)
        key = "SECUCODE" if symbol.endswith(".HK") else "SECURITY_CODE"
        data = await self._get((report, symbol), DATACENTER, {
            "reportName": report, "filter": f'({key}="{code}")', "columns": "ALL", "pageNumber": 1,
            "pageSize": page_size, "sortColumns": sort, "sortTypes": sort_types, "source": "SECURITIES", "client": "APP",
        })
        if data.get("success") is False and data.get("code") != 9201:
            raise ValueError("company report unavailable")
        return (data.get("result") or {}).get("data") or []

    async def profile(self, symbol, cutoff):
        if cnkey(symbol):
            result = await self._a(symbol, "CompanySurvey/PageAjax")
            rows, listings = result.get("jbzl") or [], result.get("fxxg") or []
        else:
            market = "HK" if symbol.endswith(".HK") else "US"
            rows = await self._international(symbol, f"RPT_{market}F10_INFO_ORGPROFILE", "", 2)
            listings = []
        row = next((item for item in rows if matches(item, symbol)), None)
        listing = next((item for item in listings if matches(item, symbol)), {})
        return parse_profile(row, listing, cutoff) if row else None

    async def news(self, symbol, cutoff):
        try:
            profile = await self.profile(symbol, cutoff) or {}
        except (ValueError, KeyError, TypeError, RuntimeError, httpx.HTTPError):
            profile = {}
        code = security_code(symbol).split(".")[0]
        name = profile.get("short_name")
        names = (name, code, profile.get("english_name"), profile.get("name"))
        keyword = name or code
        params = {"uid": "", "keyword": keyword, "type": ["cmsArticleWebOld"], "client": "web",
                  "clientVersion": "curr", "param": {"cmsArticleWebOld": {
                      "searchScope": "default", "sort": "time", "pageIndex": 1, "pageSize": 20, "preTag": "", "postTag": "",
                  }}}
        result = await self._get(("news", symbol), NEWS, {"cb": "firewatch", "param": json.dumps(params, ensure_ascii=False)},
                                 decoder=decode_jsonp, ttl=300,
                                 headers={"User-Agent": "Mozilla/5.0", "Referer": "https://www.eastmoney.com/"})
        if result.get("code") != 0:
            raise ValueError("news unavailable")
        rows = (result.get("result") or {}).get("cmsArticleWebOld") or []
        return parse_news(rows, names, cutoff), "https://so.eastmoney.com/news/s?" + urlencode({"keyword": keyword})

    async def financials(self, symbol, cutoff):
        if cnkey(symbol):
            payload = await self._a(symbol, "NewFinanceAnalysis/ZYZBAjaxNew", type=0)
            rows = payload.get("data") or []
        elif symbol.endswith(".HK"):
            rows = await self._international(symbol, "RPT_HKF10_FN_MAININDICATOR", "STD_REPORT_DATE", 12)
        else:
            rows = await self._international(symbol, "RPT_USF10_FN_GMAININDICATOR", "REPORT_DATE", 12)
            if not rows:
                for report in ("RPT_USF10_FN_BMAININDICATOR", "RPT_USF10_FN_IMAININDICATOR"):
                    rows = await self._international(symbol, report, "REPORT_DATE", 12)
                    if rows:
                        break
        return parse_financials(rows, symbol, cutoff)

    async def flow(self, symbol, cutoff):
        code = security_code(symbol).split(".")[0]
        if cnkey(symbol):
            market, currency = ("1" if symbol.startswith("sh") else "0"), "CNY"
        elif symbol.endswith(".HK"):
            market, currency = "116", "CNY" if code.startswith("8") else "HKD"
        else:
            result = await self._get(("suggest", symbol), SUGGEST, {"input": symbol, "type": 14})
            rows = (result.get("QuotationCodeTable") or {}).get("Data") or []
            row = next((item for item in rows if item.get("Code") == symbol and item.get("Classify") == "UsStock"), {})
            market, currency = row.get("MktNum"), "USD"
            if market not in ("105", "106", "107"):
                return [], currency
        # push2his fflow answers browser-like headers; the bare research client got RSTed mid-burst.
        result = await self._get(("flow", symbol), FLOW, {
            "secid": f"{market}.{code}", "klt": 101, "lmt": FLOW_HISTORY_LIMIT, "fields1": "f1,f2,f3,f7",
            "fields2": "f51,f52,f53,f54,f55,f56,f57,f58,f59,f60,f61", "ut": "b2884a393a59ad64002292a3e90d46a5",
        }, ttl=60, headers={"Referer": EM_REFERER, "User-Agent": EM_UA})
        return parse_flow(result.get("data"), market, code, cutoff), currency

    async def holders(self, symbol, cutoff):
        if cnkey(symbol):
            data = await self._a(symbol, "ShareholderResearch/PageAjax")
            return parse_a_holders(data, symbol, cutoff)
        if symbol.endswith(".HK"):
            holders, events = await asyncio.gather(
                self._international(symbol, "RPT_HKF10_EQUITYCHG_HOLDER", "REPORT_DATE,TOTAL_SHARES_RATIO", sort_types="-1,-1"),
                self._international(symbol, "RPT_HKF10_SH_EQUITYCHG", "EVENT_DATE,SORT", sort_types="-1,-1"),
            )
            return {"positions": parse_intl_holders(holders, symbol, cutoff),
                    "events": parse_intl_holders(events, symbol, cutoff, event=True)}
        figures, holdings = await asyncio.gather(
            self._international(symbol, "RPT_PCUSF10_STOCK_ORGHOLD", "REPORT_DATE", 8),
            self._international(symbol, "RPT_USF10_SH_ORGHOLDDETAILS", "REPORT_DATE,HOLD_SHARES", sort_types="-1,-1"),
        )
        history = [{"date": stamp, "count": numeric(row.get("SUM")), "shares": numeric(row.get("HOLD_SHARES_SUM")),
                    "ratio": numeric(row.get("HOLD_RATIO_SUM")), "added": numeric(row.get("ZCNUM")),
                    "reduced": numeric(row.get("JCNUM"))}
                   for row in figures if matches(row, symbol) and (stamp := day(row.get("REPORT_DATE"), cutoff))]
        return {"institutional_history": history, "positions": parse_intl_holders(holdings, symbol, cutoff)}

    async def section(self, symbol, section, at):
        cutoff = at.astimezone(CN if section == "news" else exchange_timezone(symbol)).date()
        if section == "news":
            items, source = await self.news(symbol, cutoff)
            return {"items": items, "source": source}
        source = source_link(symbol, section)
        if section == "flow":
            rows, currency = await self.flow(symbol, cutoff)
            return {"items": rows, "currency": currency, "source": source}
        if section == "profile":
            return {"profile": await self.profile(symbol, cutoff), "source": source}
        if section == "financials":
            return {"items": await self.financials(symbol, cutoff), "source": source}
        return {**await self.holders(symbol, cutoff), "source": source}
