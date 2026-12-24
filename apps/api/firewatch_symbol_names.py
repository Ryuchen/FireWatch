"""Shared stock-name resolution and lookup for user-facing stock pickers.

Users enter Chinese stock names (exact or unambiguous partial) or codes; names resolve
through the local catalog directory plus known preset ETFs, with explicit disambiguation
errors instead of guessing among multiple matches.
"""
from typing import Any

import re
import sqlite3

from fastapi import APIRouter, HTTPException, Request

from firewatch_catalog import cn_directory_rows
from firewatch_http import body_for
from firewatch_sources import INDEX_SYMBOLS, normalize
from firewatch_tracking import local_client
from starlette.concurrency import run_in_threadpool


router = APIRouter(prefix="/api/symbols", tags=["symbols"])

ETF_NAMES = {
    "sh510300": "沪深300ETF", "sh510500": "中证500ETF", "sz159915": "创业板ETF",
    "sh511010": "国债ETF", "sh518880": "黄金ETF", "sh513500": "标普500ETF",
    "sh513100": "纳指ETF", "sh513690": "港股红利ETF", "sh511880": "货币基金/现金",
}
EXTRA_NAME_ALIASES = {"货币基金": "sh511880", "货币ETF": "sh511880", "沪深300ETF基金": "sh510300"}

_CODE_RE = re.compile(r"(sh|sz|bj)\d{6}")
_SPLIT_RE = re.compile(r"[\s,，、;；]+")


def split_tokens(values):
    if isinstance(values, str):
        raw = _SPLIT_RE.split(values.strip()) if values.strip() else []
        return [t for t in raw if t]
    if not isinstance(values, list):
        return []
    tokens = []
    for item in values:
        if not isinstance(item, str):
            raise ValueError("标的名称须为字符串")
        tokens.extend(t for t in _SPLIT_RE.split(item.strip()) if t)
    return tokens


def _directory(db):
    code_to_name = {}
    name_to_codes = {}
    try:
        rows = cn_directory_rows(db)
    except sqlite3.OperationalError:
        rows = []
    for row in rows:
        symbol, name = row[0], row[1]
        if not isinstance(symbol, str) or not isinstance(name, str) or not name.strip():
            continue
        symbol = symbol.lower()
        clean_name = name.strip()
        code_to_name.setdefault(symbol, clean_name)
        key = clean_name.casefold()
        bucket = name_to_codes.setdefault(key, [])
        if symbol not in bucket:
            bucket.append(symbol)
    for symbol, name in ETF_NAMES.items():
        code_to_name.setdefault(symbol, name)
        bucket = name_to_codes.setdefault(name.casefold(), [])
        if symbol not in bucket:
            bucket.append(symbol)
    for alias, symbol in EXTRA_NAME_ALIASES.items():
        code_to_name.setdefault(symbol, ETF_NAMES.get(symbol, symbol))
        name_to_codes.setdefault(alias.casefold(), [symbol])
    return code_to_name, name_to_codes


def _resolve_items(db, values):
    tokens = split_tokens(values)
    if not tokens:
        raise ValueError("请至少输入一个股票名称")
    if len(tokens) > 100:
        raise ValueError("单次最多输入 100 个标的")
    code_to_name, name_to_codes = _directory(db)
    names_folded = [(code, code_to_name[code]) for code in code_to_name]
    items = []
    for token in tokens:
        clean = token.strip()
        resolved_symbol, official_name = None, None
        try:
            norm = normalize(clean)
        except ValueError:
            norm = ""
        if norm and _CODE_RE.fullmatch(norm):
            resolved_symbol = norm
            official_name = code_to_name.get(norm, norm)
        else:
            key = clean.casefold()
            exact = name_to_codes.get(key)
            if exact:
                if len(exact) > 1:
                    choices = "、".join(f"{code_to_name.get(s, s)}（{s}）" for s in exact[:5])
                    raise ValueError(f"名称「{clean}」对应多个标的：{choices}，请改用代码")
                resolved_symbol = exact[0]
                official_name = code_to_name.get(resolved_symbol, clean)
            else:
                prefix_matches, contain_matches = [], []
                for symbol, name in names_folded:
                    folded = name.casefold()
                    if folded.startswith(key):
                        prefix_matches.append(symbol)
                    elif key in folded:
                        contain_matches.append(symbol)
                candidates = list(dict.fromkeys(prefix_matches + contain_matches))
                candidates = [s for s in candidates if s not in INDEX_SYMBOLS]
                if len(candidates) == 1:
                    resolved_symbol = candidates[0]
                    official_name = code_to_name.get(resolved_symbol, clean)
                elif len(candidates) > 1:
                    sample = "、".join(f"{code_to_name.get(s, s)}（{s}）" for s in candidates[:5])
                    raise ValueError(f"名称「{clean}」匹配到 {len(candidates)} 只标的（如 {sample}），请写完整股票名称")
                else:
                    raise ValueError(f"找不到股票名称「{clean}」，请核对名称（支持 A 股中文名称）")
        items.append({"input": clean, "symbol": resolved_symbol, "name": official_name})
    symbols = list(dict.fromkeys(item["symbol"] for item in items))
    names = {}
    for symbol in symbols:
        names[symbol] = next(item["name"] for item in items if item["symbol"] == symbol)
    return {"items": items, "symbols": symbols, "names": names}


def resolve_tokens(db, values):
    result = _resolve_items(db, values)
    return result["symbols"], result["names"]


def names_for_symbols(db, symbols):
    code_to_name, _ = _directory(db)
    return {s: code_to_name.get(s, s) for s in symbols}


def search_stocks(db, query, limit=12):
    clean = query.strip()
    if not clean:
        return []
    code_to_name, _ = _directory(db)
    key = clean.casefold()
    scored = []
    for symbol, name in code_to_name.items():
        if symbol in INDEX_SYMBOLS:
            continue
        folded = name.casefold()
        low_sym = symbol.lower()
        if folded == key or low_sym == key:
            score = 0
        elif folded.startswith(key) or low_sym.startswith(key):
            score = 1
        elif key in folded:
            score = 2
        else:
            continue
        scored.append((score, len(name), symbol, name))
    scored.sort()
    return [{"symbol": symbol, "name": name} for _score, _length, symbol, name in scored[:limit]]


@router.get("/search", response_model=dict[str, Any])
def search_endpoint(request: Request, account: str, q: str = "", limit: int = 12):
    local_client(request, account, "股票名称查询")
    if len(q) > 40 or type(limit) is not int or not 1 <= limit <= 30:
        raise HTTPException(422, "查询参数无效")
    db = request.app.state.identity.db
    return {"results": search_stocks(db, q, limit)}


@router.post("/resolve", response_model=dict[str, Any])
async def resolve_endpoint(request: Request, account: str):
    body = await body_for(request, "股票名称解析")
    def _fw_db_work():
        local_client(request, account, "股票名称解析")
        values = body.get("values") if "values" in body else body.get("text")
        try:
            return _resolve_items(request.app.state.identity.db, values)
        except ValueError as exc:
            raise HTTPException(422, str(exc)) from exc
    return await run_in_threadpool(_fw_db_work)
