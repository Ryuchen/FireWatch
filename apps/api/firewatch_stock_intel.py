"""Per-stock extension intel APIs: research reports, dividends and business composition.

Each block is fetched independently through ProviderRuntime (host-scoped breaker + Eastmoney rate
gate) and cached with stale fallback. One failing upstream block never blocks the other blocks.
Pure parser functions are exported for offline MockTransport tests. No SQL lives in this module.
"""

import asyncio
import time
from datetime import date, datetime, timedelta, timezone
import logging
import re
from typing import Any
from urllib.parse import quote

from fastapi import APIRouter, HTTPException, Request

from firewatch_adapters.runtime import ProviderRuntime
from firewatch_company import clean, https_url, numeric
from firewatch_sources import cnkey, normalize

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/api/market/company-intel")

REPORTS_URL = "https://reportapi.eastmoney.com/report/list"
DIVIDEND_URL = "https://datacenter-web.eastmoney.com/api/data/v1/get"
BUSINESS_URL = "https://emweb.securities.eastmoney.com/PC_HSF10/BusinessAnalysis/PageAjax"
BLOCKS = {"reports", "dividends", "business"}
BIZ_TYPE_LABELS = {"1": "行业", "2": "产品", "3": "地区"}
CACHE_TTL = 180.0
BROWSER_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"


def _day_str(value: Any) -> str | None:
    if not isinstance(value, str) or len(value) < 10:
        return None
    try:
        date.fromisoformat(value[:10])
    except ValueError:
        return None
    return value[:10]


def parse_reports(payload: Any, cutoff_day: date) -> list[dict[str, Any]]:
    rows = payload.get("data") if isinstance(payload, dict) else None
    if not isinstance(rows, list):
        raise ValueError("Malformed research report payload")
    items = []
    for row in rows:
        if not isinstance(row, dict):
            continue
        pub = _day_str(row.get("publishDate"))
        title = clean(row.get("title"), 300)
        encode_url = row.get("encodeUrl")
        if not pub or pub > cutoff_day.isoformat() or not title or not isinstance(encode_url, str) or not encode_url:
            continue
        url = https_url("https://data.eastmoney.com/report/zw_stock.jshtml?encodeUrl="
                        + quote(encode_url, safe=""), "eastmoney.com")
        if not url:
            continue
        items.append({
            "title": title,
            "org": clean(row.get("orgSName"), 80),
            "rating": clean(row.get("emRatingName"), 20),
            "date": pub,
            "researchers": clean(row.get("researcher"), 120),
            "eps_this_year": numeric(row.get("predictThisYearEps")),
            "eps_next_year": numeric(row.get("predictNextYearEps")),
            "target_price_low": numeric(row.get("indvAimPriceL")),
            "target_price_high": numeric(row.get("indvAimPriceT")),
            "url": url,
        })
    items.sort(key=lambda r: r["date"], reverse=True)
    return items[:30]


def parse_dividends(payload: Any) -> list[dict[str, Any]]:
    result = payload.get("result") if isinstance(payload, dict) else None
    rows = result.get("data") if isinstance(result, dict) else None
    if not isinstance(rows, list):
        raise ValueError("Malformed dividend payload")
    items = []
    for row in rows:
        if not isinstance(row, dict):
            continue
        rep_date = _day_str(row.get("REPORT_DATE"))
        plan = clean(row.get("IMPL_PLAN_PROFILE"), 160)
        cash = numeric(row.get("PRETAX_BONUS_RMB"))
        bonus = numeric(row.get("BONUS_RATIO"))
        transfer = numeric(row.get("IT_RATIO"))
        if not rep_date or not (plan or cash is not None or bonus is not None or transfer is not None):
            continue
        items.append({
            "date": rep_date,
            "plan": plan or (f"10派{cash}元(含税)" if cash is not None else None),
            "progress": clean(row.get("ASSIGN_PROGRESS"), 40),
            "record_date": _day_str(row.get("EQUITY_RECORD_DATE")),
            "ex_date": _day_str(row.get("EX_DIVIDEND_DATE")),
            "cash_per_10": cash,
            "bonus_ratio": bonus,
            "transfer_ratio": transfer,
            "total_transfer_ratio": numeric(row.get("BONUS_IT_RATIO")),
        })
    items.sort(key=lambda r: (r["ex_date"] or r["date"]), reverse=True)
    return items[:20]


def parse_business(payload: Any, cutoff_day: date, report_date: str | None = None) -> dict[str, Any]:
    rows = payload.get("zygcfx") if isinstance(payload, dict) else None
    if not isinstance(rows, list):
        raise ValueError("Malformed business composition payload")
    records = []
    for row in rows:
        if not isinstance(row, dict):
            continue
        rep = _day_str(row.get("REPORT_DATE"))
        name = clean(row.get("ITEM_NAME"), 80)
        if not rep or rep > cutoff_day.isoformat() or not name or "合计" in name or "总计" in name:
            continue
        raw_type = str(row.get("MAINOP_TYPE") or "").strip()
        ratio = numeric(row.get("MBI_RATIO"))
        gm = numeric(row.get("GROSS_RPOFIT_RATIO"))
        records.append({
            "report_date": rep,
            "category_type": raw_type,
            "category_label": BIZ_TYPE_LABELS.get(raw_type, "其他"),
            "item": name,
            "income": numeric(row.get("MAIN_BUSINESS_INCOME")),
            "income_ratio_pct": round(ratio * 100, 4) if ratio is not None else None,
            "cost": numeric(row.get("MAIN_BUSINESS_COST")),
            "gross_margin_pct": round(gm * 100, 4) if gm is not None else None,
        })
    dates = sorted({r["report_date"] for r in records}, reverse=True)[:8]
    chosen = report_date if report_date and report_date in dates else (dates[0] if dates else None)
    selected = [r for r in records if r["report_date"] == chosen]
    selected.sort(key=lambda r: (r["income"] is None, -(r["income"] or 0.0)))
    return {"items": selected[:40], "report_dates": dates, "selected_date": chosen}


def _runtime(request: Request) -> ProviderRuntime:
    facade = getattr(request.app.state, "market_facade", None)
    if facade is not None and getattr(facade, "runtime", None) is not None:
        return facade.runtime
    runtime = getattr(request.app.state, "market_runtime", None)
    if runtime is None:
        runtime = ProviderRuntime()
        request.app.state.market_runtime = runtime
    return runtime


@router.get("/{block}", response_model=dict[str, Any])
async def company_intel(request: Request, block: str, symbol: str, report_date: str | None = None):
    if block not in BLOCKS:
        raise HTTPException(422, "支持的资讯块为 reports、dividends、business")
    try:
        key = normalize(symbol)
    except ValueError as exc:
        raise HTTPException(422, "无效的股票代码") from exc
    if not cnkey(key):
        raise HTTPException(422, "扩展资讯当前接入沪深京 A 股；港美股请使用新闻与公告接口")
    if report_date is not None and not re.fullmatch(r"\d{4}-\d{2}-\d{2}", report_date):
        raise HTTPException(422, "报告期格式应为 YYYY-MM-DD")

    state = request.app.state
    cache = getattr(state, "company_intel_cache", None)
    if cache is None:
        cache = {}
        state.company_intel_cache = cache
    ck = (block, key, report_date or "")
    hit = cache.get(ck)
    if hit and time.monotonic() - hit[0] < CACHE_TTL:
        return {**hit[1], "stale": False}

    client = state.market_research.client
    runtime = _runtime(request)
    code = key[2:]
    today = datetime.now(timezone.utc).date()
    label = {"reports": "个股研报", "dividends": "分红送配", "business": "主营构成"}[block]
    try:
        async with asyncio.timeout(10.0):
            if block == "reports":
                payload = await runtime.get_json(
                    client, REPORTS_URL, provider_id="eastmoney", timeout=8,
                    headers={"Referer": "https://data.eastmoney.com/report/stock.jshtml", "User-Agent": BROWSER_UA},
                    params={
                        "industryCode": "*", "pageSize": "30", "industry": "*", "rating": "*", "ratingChange": "*",
                        "beginTime": (today - timedelta(days=400)).isoformat(),
                        "endTime": (today + timedelta(days=365)).isoformat(),
                        "pageNo": "1", "fields": "", "qType": "0", "orgCode": "", "code": code, "rcode": "",
                        "p": "1", "pageNum": "1", "pageNumber": "1",
                    })
                items = parse_reports(payload, today)
                body = {"symbol": key, "block": block, "items": items, "source": "eastmoney",
                        "source_url": "https://data.eastmoney.com/report/stock.jshtml", "as_of": datetime.now(timezone.utc).isoformat()}
            elif block == "dividends":
                payload = await runtime.get_json(
                    client, DIVIDEND_URL, provider_id="eastmoney", timeout=8,
                    headers={"Referer": "https://data.eastmoney.com/yjfp/", "User-Agent": BROWSER_UA},
                    params={
                        "sortColumns": "REPORT_DATE", "sortTypes": "-1", "pageSize": "20", "pageNumber": "1",
                        "reportName": "RPT_SHAREBONUS_DET", "columns": "ALL", "source": "WEB", "client": "WEB",
                        "filter": f'(SECURITY_CODE="{code}")',
                    })
                body = {"symbol": key, "block": block, "items": parse_dividends(payload), "source": "eastmoney",
                        "source_url": f"https://data.eastmoney.com/yjfp/detail/{code}.html",
                        "as_of": datetime.now(timezone.utc).isoformat()}
            else:
                payload = await runtime.get_json(
                    client, BUSINESS_URL, provider_id="eastmoney", timeout=8,
                    headers={"Referer": "https://emweb.securities.eastmoney.com/", "User-Agent": BROWSER_UA},
                    params={"code": key.upper()})
                parsed = parse_business(payload, today, report_date)
                body = {"symbol": key, "block": block, **parsed, "source": "eastmoney",
                        "source_url": f"https://emweb.securities.eastmoney.com/PC_HSF10/BusinessAnalysis/Index?code={key.upper()}",
                        "as_of": datetime.now(timezone.utc).isoformat()}
    except Exception as exc:
        logger.info("company intel %s degraded for %s: %s", block, key, type(exc).__name__)
        if hit:
            return {**hit[1], "stale": True}
        raise HTTPException(502, f"{label}数据源暂未返回可用数据，请稍后重试") from None

    cache[ck] = (time.monotonic(), body)
    if len(cache) > 600:
        cache.pop(next(iter(cache)))
    return {**body, "stale": False}
