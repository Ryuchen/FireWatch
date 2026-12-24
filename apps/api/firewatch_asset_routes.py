"""Multi-asset REST routes (/api/market/assets) backed by the provider adapter facade.

Covers batch quote merge, ETF/futures/crypto/commodity asset lists, asset-class K lines and
asset-tailored detail aggregates. All responses carry provenance and partial-degradation fields
and declare response_model contracts. Non-stock assets are observatory-only (no order endpoints).
"""

import asyncio
from datetime import datetime, timezone
import math
import re
from statistics import median
from typing import Any

from fastapi import APIRouter, HTTPException, Request

from firewatch_adapters.access import get_facade
from firewatch_adapters.ports import AllSourcesFailedError
from firewatch_assets import AssetClass, parse_asset_ref
from firewatch_http import LOCAL_ORIGIN, body_for
from firewatch_sources import now

router = APIRouter(prefix="/api/market/assets")

LIST_CLASSES = {AssetClass.ETF, AssetClass.FUTURES, AssetClass.CRYPTO, AssetClass.COMMODITY}
SORT_KEYS = {"", "change_pct", "turnover_amount", "volume", "price", "main_inflow", "name"}
CATEGORY_RE = re.compile(r"^[A-Za-z_]{0,24}$")

FUTURES_RELATED = {
    "IF": [("sh000300", AssetClass.INDEX, "沪深300指数")],
    "IC": [("sh000905", AssetClass.INDEX, "中证500指数")],
    "IM": [("sh000852", AssetClass.INDEX, "中证1000指数")],
    "IH": [("sh000016", AssetClass.INDEX, "上证50指数")],
    "AU": [("CMDTY:GOLD", AssetClass.COMMODITY, "国际黄金基准")],
    "AG": [("CMDTY:SILVER", AssetClass.COMMODITY, "国际白银基准")],
    "CU": [("CMDTY:COPPER", AssetClass.COMMODITY, "国际铜基准")],
    "SC": [("CMDTY:WTI", AssetClass.COMMODITY, "WTI原油基准")],
    "RB": [("CMDTY:COPPER", AssetClass.COMMODITY, "有色板块联动参考")],
}
INTL_FUT_COMMODITY = {
    "HF_GC": "CMDTY:GOLD", "HF_SI": "CMDTY:SILVER", "HF_CL": "CMDTY:WTI",
    "HF_OIL": "CMDTY:BRENT", "HF_HG": "CMDTY:COPPER", "HF_NG": "CMDTY:NATGAS", "HF_PL": "CMDTY:PLATINUM",
}


def _guard(request: Request) -> None:
    origin = request.headers.get("origin")
    if origin and not LOCAL_ORIGIN.fullmatch(origin):
        raise HTTPException(403, "仅接受本地工作台的资产行情请求")


def _client(request: Request):
    return request.app.state.market_research.client


def summarize_crypto_sources(rows: list[dict]) -> list[dict]:
    """Attach median price and per-source deviation percent without mixing currencies blindly."""
    prices = [r["price"] for r in rows if r.get("available") and isinstance(r.get("price"), (int, float))
              and r["price"] > 0]
    med = median(prices) if prices else None
    out = []
    for r in rows:
        item = dict(r)
        p = item.get("price")
        item["median_price"] = med
        item["deviation_pct"] = round((p - med) / med * 100, 4) if (med and isinstance(p, (int, float))) else None
        out.append(item)
    return out


async def _fetch_stock_etf_bars(request: Request, symbol: str, period: str, adjustment: str):
    research = request.app.state.market_research
    rows, basis, source_desc, _previous = await research.series(symbol, period, adjustment, now())
    return list(rows or []), {
        "basis": basis, "source": source_desc, "source_url": source_desc,
    }, None


@router.post("/quotes", response_model=dict[str, Any])
async def batch_quotes(request: Request):
    _guard(request)
    body = await body_for(request, "多资产批量行情")
    raw = body.get("symbols")
    if not isinstance(raw, list):
        raise HTTPException(422, "缺少 symbols 数组")
    if len(raw) > 200:
        raise HTTPException(422, "单次最多查询 200 个标的")
    asset_class = body.get("asset_class")
    if asset_class is not None and asset_class not in AssetClass.ALL:
        raise HTTPException(422, "无效的资产类别")
    preferred = body.get("preferred") if isinstance(body.get("preferred"), str) else None
    env = await get_facade(request).quote_dataset(
        _client(request), [s for s in raw if isinstance(s, str)], asset_class=asset_class, preferred=preferred,
    )
    return env.to_dict("quotes")


@router.get("/list", response_model=dict[str, Any])
async def asset_list(
    request: Request, asset_class: str, category: str = "all", sort: str = "change_pct",
    direction: str = "desc", offset: int = 0, limit: int = 50,
):
    _guard(request)
    if asset_class not in LIST_CLASSES:
        raise HTTPException(422, "asset_class 仅支持 etf、futures、crypto、commodity")
    if sort not in SORT_KEYS or direction not in ("asc", "desc"):
        raise HTTPException(422, "排序字段或方向无效")
    if not CATEGORY_RE.fullmatch(category):
        raise HTTPException(422, "分类标识无效")
    if offset < 0 or offset > 100000 or not 1 <= limit <= 200:
        raise HTTPException(422, "分页参数超出范围")
    facade = get_facade(request)
    try:
        env = await facade.asset_list(_client(request), asset_class, category=category, sort=sort,
                                     direction=direction, offset=offset, limit=limit)
    except AllSourcesFailedError as exc:
        raise HTTPException(502, detail={"message": "资产列表数据源暂不可用，请稍后重试",
                                         "degraded": exc.envelope.degraded}) from exc
    return env.to_dict("rows")


@router.get("/bars", response_model=dict[str, Any])
async def asset_bars(request: Request, symbol: str, asset_class: str | None = None,
                     period: str = "day", adjustment: str = "raw"):
    _guard(request)
    try:
        ref = parse_asset_ref(symbol, asset_class)
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    try:
        if ref.asset_class in (AssetClass.EQUITY, AssetClass.INDEX, AssetClass.ETF):
            rows, meta, err = await _fetch_stock_etf_bars(request, ref.symbol, period, adjustment)
            return {"rows": rows, "asset_class": ref.asset_class, "currency": ref.currency,
                    "adjustment": adjustment, "error": err, **meta}
        env = await get_facade(request).bars(_client(request), ref.symbol, period=period,
                                             adjustment=adjustment, asset_class=ref.asset_class)
        payload = env.to_dict("rows")
        payload["symbol"] = ref.symbol
        payload["asset_class"] = ref.asset_class
        return payload
    except AllSourcesFailedError as exc:
        raise HTTPException(502, detail={"message": "K线数据源暂不可用，请稍后重试",
                                         "degraded": exc.envelope.degraded}) from exc
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc


@router.get("/detail", response_model=dict[str, Any])
async def asset_detail(request: Request, symbol: str, asset_class: str):
    _guard(request)
    try:
        ref = parse_asset_ref(symbol, asset_class)
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    facade = get_facade(request)
    client = _client(request)
    hints = {ref.symbol: ref.asset_class}

    leg_symbols: list[str] = []
    leg_labels: dict[str, tuple[str, str]] = {ref.symbol: ("intl", f"{ref.name}（国际基准）")}
    if ref.asset_class == AssetClass.COMMODITY:
        cat = ref.meta["catalog"]
        if cat.get("cn_futures"):
            leg_symbols.append(cat["cn_futures"])
            leg_labels[cat["cn_futures"]] = ("cn_futures", cat.get("cn_name") or "国内主力期货")
        if cat.get("etf"):
            leg_symbols.append(cat["etf"])
            leg_labels[cat["etf"]] = ("etf", cat.get("etf_name") or "相关ETF")

    async def safe_bars():
        try:
            if ref.asset_class in (AssetClass.EQUITY, AssetClass.INDEX, AssetClass.ETF):
                rows, meta, _ = await _fetch_stock_etf_bars(request, ref.symbol, "day", "raw")
                return list(rows[-300:]), {**meta, "source": meta.get("source")}, None
            env = await facade.bars(client, ref.symbol, period="day", adjustment="raw",
                                    asset_class=ref.asset_class)
            return env.data, {"basis": env.meta.get("basis"), "source": env.source,
                              "source_url": env.meta.get("source_url")}, None
        except Exception as exc:
            return [], {}, f"{type(exc).__name__}"

    quote_env_coro = facade.quote_dataset(client, [ref.symbol] + leg_symbols, asset_classes=hints) \
        if leg_symbols else facade.quote_dataset(client, [ref.symbol], asset_classes=hints)
    crypto_coro = facade.multi_source_quotes(client, ref.symbol, asset_class=ref.asset_class) \
        if ref.asset_class == AssetClass.CRYPTO else _empty_list()

    quote_env, (bars, bars_meta, bars_error), crypto_rows = await asyncio.gather(quote_env_coro, safe_bars(), crypto_coro)
    quote = quote_env.data.get(ref.symbol)
    partial = bool(quote_env.partial) or bool(bars_error)
    degraded = list(quote_env.degraded)

    extra: dict[str, Any] = {}
    if ref.asset_class == AssetClass.COMMODITY and leg_symbols:
        intl_chg = (quote or {}).get("change_pct")
        linkage = []
        for sym in [ref.symbol] + leg_symbols:
            q = quote_env.data.get(sym)
            leg_kind, label = leg_labels[sym]
            linkage.append({
                "leg": leg_kind, "symbol": sym, "label": label,
                "available": q is not None,
                "price": (q or {}).get("price"), "change_pct": (q or {}).get("change_pct"),
                "currency": (q or {}).get("currency"), "unit_label": (q or {}).get("unit_label"),
                "instrument": (q or {}).get("instrument"), "source": (q or {}).get("source"),
                "as_of": (q or {}).get("as_of"),
            })
        cn_chg = next((x["change_pct"] for x in linkage if x["leg"] == "cn_futures"), None)
        extra["linkage"] = linkage
        extra["link_spread_pct"] = (round(cn_chg - intl_chg, 4)
                                    if isinstance(cn_chg, (int, float)) and isinstance(intl_chg, (int, float))
                                    and math.isfinite(cn_chg) and math.isfinite(intl_chg) else None)
        extra["link_note"] = "联动差为涨跌幅百分点之差（不同币种与单位的价格不直接相减）；非所有国内标的均为同一标的合约"
    elif ref.asset_class == AssetClass.CRYPTO:
        extra["sources_comparison"] = summarize_crypto_sources(crypto_rows)
    elif ref.asset_class == AssetClass.FUTURES:
        extra["contract"] = {
            "instrument": ref.instrument, "exchange": ref.meta.get("exchange") or ("国际期货" if ref.market != "CN" else ""),
            "unit_label": ref.unit_label or (quote or {}).get("unit_label"),
            "multiplier": ref.meta.get("multiplier"), "prev_settle": (quote or {}).get("prev_settle"),
            "open_interest": (quote or {}).get("open_interest"), "change_basis": (quote or {}).get("change_basis") or "prev_settle",
            "margin": None,
        }
        related = []
        if ref.meta.get("product") in FUTURES_RELATED:
            related = [{"symbol": s, "asset_class": ac, "label": lbl} for s, ac, lbl in FUTURES_RELATED[ref.meta["product"]]]
        else:
            code_key = ref.symbol.removeprefix("FUT:")
            cmd_key = INTL_FUT_COMMODITY.get(code_key)
            if cmd_key:
                related.append({"symbol": cmd_key, "asset_class": AssetClass.COMMODITY, "label": "对应大宗商品基准"})
        extra["related"] = related
    elif ref.asset_class == AssetClass.ETF:
        from firewatch_adapters.eastmoney import classify_etf_category
        cat_key, cat_label = classify_etf_category((quote or {}).get("name") or ref.name)
        extra["category"] = cat_key
        extra["category_label"] = cat_label

    return {
        "symbol": ref.symbol, "asset_class": ref.asset_class,
        "name": (quote or {}).get("name") or ref.name or ref.symbol,
        "currency": (quote or {}).get("currency") or ref.currency,
        "unit_label": (quote or {}).get("unit_label") or ref.unit_label,
        "instrument": ref.instrument,
        "quote": quote, "bars": bars, "bars_meta": {**bars_meta, "error": bars_error},
        "partial": partial, "degraded": degraded, "as_of": quote_env.as_of or datetime.now(timezone.utc).isoformat(),
        "source": quote_env.source, "sources": quote_env.sources, **extra,
    }


async def _empty_list():
    return []
