"""Market observatory read APIs: true market breadth, industry/concept rankings and drill-down quotes.

Board rankings and full-market breadth read Tencent's public rank endpoints with polite
bounded concurrency and short-lived server caches (single-flight refresh, stale fallback on
upstream failure). Watchlist and board-member quotes go through ``fetch_quotes_chain`` so provider
fallback and circuit rules stay intact. Local board membership comes only through ``CatalogStore``
helpers in the catalog owner module; this module executes no SQL.
"""

import asyncio
import logging
import re
import statistics
import time
from datetime import datetime, timezone
from decimal import Decimal, ROUND_HALF_UP
from math import isfinite
from typing import Any

import httpx
from fastapi import APIRouter, HTTPException, Request
from starlette.concurrency import run_in_threadpool

from firewatch_assets import AssetClass, parse_asset_ref
from firewatch_adapters.access import get_facade
from firewatch_data import fetch_quotes_chain
from firewatch_http import LOCAL_ORIGIN, body_for
from firewatch_retry import with_retry
from firewatch_sources import normalize

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/api/market/observatory")

TENCENT_RANK_URL = "https://proxy.finance.qq.com/cgi/cgi-bin/rank/"
TENCENT_RANK_HEADERS = {
    "Referer": "https://stockapp.finance.qq.com/mstats/",
    "User-Agent": "Mozilla/5.0 FireWatch/1.0",
}
OVERVIEW_TTL = 20.0
SUPPORTED_MARKETS = ("CN", "HK", "US", "JP", "KR", "SG")
BOARD_ID_RE = re.compile(r"^[A-Za-z0-9:_-]{1,80}$")
ZGB_RE = re.compile(r"^(\d+)/(\d+)$")


def fnum(value: Any) -> float | None:
    try:
        number = float(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return number if isfinite(number) else None


def limit_prices(symbol: str, name: str, pre_close: float) -> tuple[float, float]:
    """Exchange tick-rounded up/down limit prices for A-share codes (10% / ST 5% / 20% / BJ 30%)."""
    pre = Decimal(f"{pre_close:.2f}")
    if symbol.startswith("bj"):
        rate = Decimal("1.30")
    elif symbol.startswith(("sh68", "sz30")):
        rate = Decimal("1.20")
    elif "ST" in (name or "").upper():
        rate = Decimal("1.05")
    else:
        rate = Decimal("1.10")
    quantum = Decimal("0.01")
    up = (pre * rate).quantize(quantum, rounding=ROUND_HALF_UP)
    down = (pre * (Decimal("2") - rate)).quantize(quantum, rounding=ROUND_HALF_UP)
    return float(up), float(down)


def parse_board_row(item: Any) -> dict[str, Any] | None:
    """Map a Tencent ``pt/getRank`` board row to the observatory industry/concept schema."""
    if not isinstance(item, dict):
        return None
    board_id, name = item.get("code"), item.get("name")
    if not isinstance(board_id, str) or not isinstance(name, str) or not name.strip():
        return None
    up_count = member_count = None
    match = ZGB_RE.fullmatch(str(item.get("zgb") or ""))
    if match:
        up_count, member_count = int(match.group(1)), int(match.group(2))
    lead = None
    raw_lead = item.get("lzg")
    if isinstance(raw_lead, dict) and isinstance(raw_lead.get("code"), str) and raw_lead.get("code"):
        lead = {
            "symbol": raw_lead["code"],
            "name": str(raw_lead.get("name") or raw_lead["code"]),
            "price": fnum(raw_lead.get("zxj")),
            "change_pct": fnum(raw_lead.get("zdf")),
        }
    turnover = fnum(item.get("turnover"))
    inflow = fnum(item.get("zljlr"))
    return {
        "board_id": board_id,
        "name": name.strip(),
        "price": fnum(item.get("zxj")),
        "change_pct": fnum(item.get("zdf")),
        "pct_5d": fnum(item.get("zdf_d5")),
        "pct_20d": fnum(item.get("zdf_d20")),
        "up_count": up_count,
        "member_count": member_count,
        "turnover_amount": turnover * 10000 if turnover is not None else None,
        "main_inflow": inflow * 10000 if inflow is not None else None,
        "turnover_pct": fnum(item.get("hsl")),
        "lead": lead,
    }


def parse_astock_row(item: Any) -> dict[str, Any] | None:
    """Map a Tencent ``hs/getBoardRankList`` row to breadth inputs; invalid rows return None."""
    if not isinstance(item, dict):
        return None
    code = item.get("code")
    if not isinstance(code, str) or not code:
        return None
    name = str(item.get("name") or code)
    price = fnum(item.get("zxj"))
    change_pct = fnum(item.get("zdf"))
    delta = fnum(item.get("zd"))
    turnover = fnum(item.get("turnover"))
    pre_close = None
    if price is not None and price > 0 and delta is not None:
        pre_close = round(price - delta, 2)
    elif price is not None and price > 0 and change_pct is not None and change_pct > -99:
        pre_close = round(price / (1 + change_pct / 100), 2)
    return {
        "symbol": code,
        "name": name,
        "price": price,
        "change_pct": change_pct,
        "pre_close": pre_close,
        "turnover_amount": turnover * 10000 if turnover is not None else None,
    }


def compute_breadth(records: list[dict[str, Any]], reported_total: int | None = None) -> dict[str, Any]:
    """Aggregate true full-sample breadth; unquoted/suspended rows never count as flat."""
    traded = [r for r in records if (r.get("price") or 0) > 0 and r.get("change_pct") is not None]
    up = sum(1 for r in traded if r["change_pct"] > 0)
    down = sum(1 for r in traded if r["change_pct"] < 0)
    flat = sum(1 for r in traded if r["change_pct"] == 0)
    limit_up = limit_down = 0
    for r in traded:
        pre = r.get("pre_close")
        if pre and pre > 0:
            up_price, down_price = limit_prices(r["symbol"], r["name"], pre)
            rounded = round(r["price"], 2)
            if rounded == up_price:
                limit_up += 1
            elif rounded == down_price:
                limit_down += 1
    pct_values = [r["change_pct"] for r in traded]
    buckets = [
        {"key": "gte5", "label": "≥5%", "count": sum(1 for p in pct_values if p >= 5)},
        {"key": "up", "label": "0~5%", "count": sum(1 for p in pct_values if 0 < p < 5)},
        {"key": "flat", "label": "平盘", "count": flat},
        {"key": "down", "label": "-5~0%", "count": sum(1 for p in pct_values if -5 < p < 0)},
        {"key": "lte5", "label": "≤-5%", "count": sum(1 for p in pct_values if p <= -5)},
    ]
    return {
        "up": up,
        "down": down,
        "flat": flat,
        "traded": len(traded),
        "unquoted": len(records) - len(traded),
        "total": reported_total if reported_total else len(records),
        "limit_up": limit_up,
        "limit_down": limit_down,
        "strong_up": buckets[0]["count"],
        "strong_down": buckets[4]["count"],
        "median_pct": round(statistics.median(pct_values), 4) if pct_values else None,
        "turnover_amount": round(sum(r["turnover_amount"] for r in traded if r.get("turnover_amount") is not None), 2),
        "buckets": buckets,
    }


async def _rank_data(client, endpoint: str, params: dict[str, Any]) -> dict[str, Any]:
    async def op():
        response = await client.get(TENCENT_RANK_URL + endpoint, params=params, headers=TENCENT_RANK_HEADERS, timeout=10)
        response.raise_for_status()
        payload = response.json()
        if not isinstance(payload, dict) or payload.get("code") != 0 or not isinstance(payload.get("data"), dict):
            raise ValueError("Tencent rank payload rejected")
        return payload["data"]

    return await with_retry(op, attempts=3, delay=0.4, backoff="linear", retry_on=(httpx.HTTPError, ValueError))


async def _fetch_board_rank(client, board_type: str, count: int, direction: str = "down") -> list[dict[str, Any]]:
    data = await _rank_data(client, "pt/getRank", {
        "board_type": board_type, "sort_type": "priceRatio", "direct": direction, "offset": 0, "count": count,
    })
    rows = data.get("rank_list") or []
    if not isinstance(rows, list):
        raise ValueError("Malformed board rank rows")
    parsed = [row for row in (parse_board_row(item) for item in rows) if row is not None]
    parsed.sort(key=lambda r: (r["change_pct"] is None, -(r["change_pct"] if r["change_pct"] is not None else 0.0)))
    return parsed[:count]


def _by_change_desc(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return sorted(rows, key=lambda r: (r.get("change_pct") is None,
                                       -(r["change_pct"] if r.get("change_pct") is not None else 0.0)))


async def _fetch_full_breadth(client) -> dict[str, Any]:
    page_size = 200
    first = await _rank_data(client, "hs/getBoardRankList", {
        "board_code": "aStock", "sort_type": "priceRatio", "direct": "down",
        "offset": 0, "count": page_size, "_appver": "11.17.0",
    })
    total = first.get("total")
    if type(total) is not int or not 0 < total <= 30000:
        raise ValueError("Invalid reported A-share total")
    items = list(first.get("rank_list") or [])
    offsets = list(range(page_size, total, page_size))

    async def page(offset):
        data = await _rank_data(client, "hs/getBoardRankList", {
            "board_code": "aStock", "sort_type": "priceRatio", "direct": "down",
            "offset": offset, "count": page_size, "_appver": "11.17.0",
        })
        rows = data.get("rank_list") or []
        if not isinstance(rows, list) or len(rows) != min(page_size, total - offset):
            raise ValueError("Incomplete A-share page")
        return rows

    for start in range(0, len(offsets), 4):
        wave = offsets[start:start + 4]
        results = await asyncio.gather(*(page(offset) for offset in wave))
        for chunk in results:
            items.extend(chunk)
        if start + 4 < len(offsets):
            await asyncio.sleep(0.08)
    records = [row for row in (parse_astock_row(item) for item in items) if row is not None]
    return compute_breadth(records, total)


def _local_guard(request: Request) -> None:
    origin = request.headers.get("origin")
    if origin and not LOCAL_ORIGIN.fullmatch(origin):
        raise HTTPException(403, "仅接受本地工作台的市场观测请求")


def _market_client(request: Request):
    return request.app.state.market_research.client


def _catalog_store(request: Request):
    return request.app.state.catalog_sync.store


async def fetch_chunked_quotes(client, symbols: list[str], chunk_size: int = 50,
                              max_concurrency: int = 3, timeout: float = 8.0) -> dict[str, dict]:
    """Fetch chain quotes in provider-safe URL batches; failed chunks leave symbols missing."""
    unique = list(dict.fromkeys(symbols))
    chunks = [unique[i:i + chunk_size] for i in range(0, len(unique), chunk_size)]
    if not chunks:
        return {}
    sem = asyncio.Semaphore(max_concurrency)

    async def one(chunk):
        async with sem:
            try:
                async with asyncio.timeout(timeout):
                    return await fetch_quotes_chain(client, chunk)
            except Exception as exc:
                logger.info("observatory quote chunk degraded: %s", type(exc).__name__)
                return {}

    parts = await asyncio.gather(*(one(c) for c in chunks))
    merged: dict[str, dict] = {}
    for part in parts:
        merged.update(part)
    return merged


def slim_quote(q: dict) -> dict[str, Any]:
    keys = ("symbol", "name", "price", "change_pct", "previous_close", "volume", "turnover_amount",
            "turnover_pct", "pe", "pb", "market_cap", "relative_volume", "currency", "source", "as_of")
    return {k: q.get(k) for k in keys}


def _obs_board_rows(env):
    rows = []
    for r in env.data or []:
        item = dict(r)
        src_id = item.get("board_id")
        canon = item.get("canonical_board_id") or src_id
        item["source_board_id"] = item.get("source_board_id") or src_id
        item["board_id"] = canon
        item["canonical_board_id"] = canon
        item.setdefault("source", env.source)
        rows.append(item)
    return rows


async def _breadth_eastmoney(client, runtime):
    """Eastmoney full A-share paginated snapshot fallback for market breadth."""
    url = "https://push2.eastmoney.com/api/qt/clist/get"
    params = {"pz": 200, "po": 1, "np": 1, "fltt": 2, "invt": 2, "fid": "f3",
              "fs": "m:0+t:6,m:0+t:80,m:1+t:2,m:1+t:23", "fields": "f12,f13,f14,f2,f3,f6,f18"}
    headers = {"Referer": "https://quote.eastmoney.com/", "User-Agent": BROWSER_UA_VALUE, "Accept": "application/json"}
    first = await runtime.get_json(client, url, params={**params, "pn": 1}, headers=headers,
                                   provider_id="eastmoney", timeout=8)
    data = (first or {}).get("data") or {}
    total = data.get("total")
    diff = data.get("diff") or []
    if type(total) is not int or total <= 0 or not diff:
        raise ValueError("Invalid Eastmoney breadth page")
    items = list(diff)
    pages = list(range(2, (total + 199) // 200 + 1))

    async def page(pn):
        p = await runtime.get_json(client, url, params={**params, "pn": pn}, headers=headers,
                                   provider_id="eastmoney", timeout=8)
        return ((p or {}).get("data") or {}).get("diff") or []

    for start in range(0, len(pages), 4):
        results = await asyncio.gather(*(page(pn) for pn in pages[start:start + 4]))
        for chunk in results:
            items.extend(chunk)
        if start + 4 < len(pages):
            await asyncio.sleep(0.08)
    records = []
    for item in items:
        code = str(item.get("f12") or "")
        if not code.isdigit():
            continue
        mkt = item.get("f13")
        sym = ("sh" if mkt == 1 else "sz") + code
        records.append({"symbol": sym, "name": item.get("f14") or sym, "price": fnum(item.get("f2")),
                        "change_pct": fnum(item.get("f3")), "pre_close": fnum(item.get("f18")),
                        "turnover_amount": fnum(item.get("f6"))})
    breadth = compute_breadth(records, total)
    breadth["source"] = "eastmoney"
    return breadth


BROWSER_UA_VALUE = "Mozilla/5.0 Chrome/120.0 Safari/537.36"


async def _breadth_chain(client, runtime):
    try:
        b = await asyncio.wait_for(_fetch_full_breadth(client), timeout=30)
        b["source"] = "tencent"
        return b
    except Exception:
        return await _breadth_eastmoney(client, runtime)


@router.get("/overview", response_model=dict[str, Any])
async def overview(request: Request, market: str = "CN"):
    _local_guard(request)
    market = market.upper()
    if market not in SUPPORTED_MARKETS:
        raise HTTPException(422, "不支持该市场的观测")
    now_iso = datetime.now(timezone.utc).isoformat()
    if market != "CN":
        return {
            "market": market, "as_of": now_iso, "source": "腾讯财经", "stale": False,
            "breadth": None, "industries": [], "concepts": [],
            "warnings": ["全市场宽度与行业/概念行情排行当前接入沪深京 A 股；本市场可使用自选分组观测与个股下钻"],
        }

    app = request.app.state
    if not hasattr(app, "observatory_cache"):
        app.observatory_cache = {}
        app.observatory_locks = {}
    cache = app.observatory_cache
    lock = app.observatory_locks.setdefault(market, asyncio.Lock())

    async with lock:
        cached = cache.get(market)
        if cached and time.monotonic() - cached["at"] < OVERVIEW_TTL:
            return {**cached["payload"], "stale": False}
        client = _market_client(request)
        facade = get_facade(request)
        industries_res, breadth_res, concepts_res = await asyncio.gather(
            facade.board_rank(client, kind="hy", direction="down", limit=31),
            _breadth_chain(client, facade.runtime),
            facade.board_rank(client, kind="gn", direction="down", limit=12),
            return_exceptions=True,
        )
        warnings = []
        industries = _obs_board_rows(industries_res) if not isinstance(industries_res, Exception) else []
        breadth = breadth_res if isinstance(breadth_res, dict) else None
        concepts = _obs_board_rows(concepts_res) if not isinstance(concepts_res, Exception) else []
        if not industries:
            warnings.append("一级行业排行暂未返回数据")
            logger.warning("industry rank failed: %r", industries_res)
        if breadth is None:
            warnings.append("全市场宽度暂未拉取完整，已保留缺失而非估算")
            logger.warning("breadth fetch failed: %r", breadth_res)
        if not concepts:
            warnings.append("概念热点排行暂未返回数据")
            logger.warning("concept rank failed: %r", concepts_res)

        if breadth is None and not industries and not concepts:
            if cached:
                return {**cached["payload"], "stale": True, "warnings": ["数据源暂时不可用，展示上一次成功快照"]}
            raise HTTPException(502, "市场观测数据源暂未返回可用数据，请稍后重试")

        payload = {
            "market": "CN", "as_of": now_iso, "source": "MarketDataFacade", "stale": False,
            "breadth": breadth, "industries": industries, "concepts": concepts,
            "warnings": warnings,
        }
        cache[market] = {"at": time.monotonic(), "payload": payload}
        return payload


@router.post("/watchlist-enrich", response_model=dict[str, Any])
async def watchlist_enrich(request: Request):
    _local_guard(request)
    body = await body_for(request, "自选行情补全")
    raw = body.get("symbols")
    if not isinstance(raw, list):
        raise HTTPException(422, "缺少 symbols 数组")
    symbols = []
    invalid = []
    for item in raw[:200]:
        if not isinstance(item, str):
            continue
        try:
            key = normalize(item)
        except ValueError:
            invalid.append(item)
            continue
        if key not in symbols:
            symbols.append(key)
    client = _market_client(request)
    store = _catalog_store(request)
    facade = get_facade(request)
    stock_syms = []
    asset_classes = {}
    for s in symbols:
        try:
            ref = parse_asset_ref(s)
        except ValueError:
            continue
        asset_classes[ref.symbol] = ref.asset_class
        if ref.asset_class in (AssetClass.EQUITY, AssetClass.INDEX, AssetClass.ETF):
            stock_syms.append(s)
    env, industries = await asyncio.gather(
        facade.quote_dataset(client, symbols),
        run_in_threadpool(store.industry_membership, stock_syms),
    )
    return {
        "as_of": env.as_of or datetime.now(timezone.utc).isoformat(),
        "quotes": env.data,
        "industries": industries,
        "asset_classes": asset_classes,
        "missing": list(dict.fromkeys(list(env.missing) + invalid)),
        "partial": env.partial,
        "degraded": env.degraded,
        "source": env.source,
    }


@router.get("/board-members", response_model=dict[str, Any])
async def board_members(request: Request, board: str, offset: int = 0, limit: int = 100):
    _local_guard(request)
    if not BOARD_ID_RE.fullmatch(board):
        raise HTTPException(422, "板块标识无效")
    if offset < 0 or not 1 <= limit <= 200:
        raise HTTPException(422, "分页参数超出范围")
    store = _catalog_store(request)
    meta, total, members = await run_in_threadpool(store.board_members_page, board, offset, limit)
    if meta is None:
        raise HTTPException(404, "本地目录未收录该板块")
    symbols = [m["symbol"] for m in members]
    client = _market_client(request)
    facade = get_facade(request)
    qenv = await facade.quote_dataset(client, symbols) if symbols else None
    quotes = qenv.data if qenv is not None else {}
    industries = await run_in_threadpool(store.industry_membership, symbols) if symbols else {}
    rows = []
    for m in members:
        sym = m["symbol"]
        q = quotes.get(sym)
        row = {"symbol": sym, "name": m.get("name") or sym, "industry": (industries.get(sym) or {}).get("name") or "",
               "price": None, "change_pct": None, "turnover_amount": None, "turnover_pct": None,
               "pe": None, "pb": None, "market_cap": None, "relative_volume": None, "as_of": None, "source": None}
        if q is not None:
            row.update({k: q.get(k) for k in ("price", "change_pct", "turnover_amount", "turnover_pct",
                                              "pe", "pb", "market_cap", "relative_volume", "as_of", "source")})
        rows.append(row)
    rows = _by_change_desc(rows)
    return {
        "board_id": meta["id"], "name": meta["name"], "kind": meta["kind"], "market": meta["market"],
        "total": total, "offset": offset, "limit": limit, "rows": rows,
        "missing_quotes": sum(1 for r in rows if r["price"] is None),
        "source": qenv.source if qenv is not None else "本地目录", "as_of": datetime.now(timezone.utc).isoformat(),
        "partial": qenv.partial if qenv is not None else False,
        "degraded": qenv.degraded if qenv is not None else [],
    }
