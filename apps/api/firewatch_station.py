"""Dated market briefs with account-scoped paper valuation and navigable evidence."""
from typing import Any

import asyncio
from collections import defaultdict
from datetime import date
from decimal import Decimal
import json
import logging
from statistics import median, mean

import httpx
from fastapi import APIRouter, HTTPException, Request

from firewatch_accounts import research_preferences
from firewatch_models import model_client, stream_model
from firewatch_paper import cents
from firewatch_sources import CN, MARKETS, MARKET_TIMEZONES, market_for, market_currency, normalize, now
from firewatch_station_history import OPEN, read_times
from firewatch_http import body_for
from firewatch_tracking import local_client
from firewatch_universe import BASKETS
from starlette.concurrency import run_in_threadpool

router = APIRouter(prefix="/api/station")
logger = logging.getLogger(__name__)
BENCHMARKS = {"CNY": "sh000300", "HKD": "HSI.HK", "USD": "IXIC", "JPY": "N225.JP", "KRW": "KOSPI.KR", "SGD": "STI.SG"}
MAX_HOLDINGS_FETCH = 36
MAX_DETAIL_ROWS = 60
MARKET_ERRORS = (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError, AttributeError, RuntimeError, OverflowError)


def read_scope(body):
    kind, boards = body.get("kind"), body.get("boards", [])
    watch = body.get("watch", [])
    daily, model = body.get("daily", True), body.get("model", False)
    if kind not in ("pre", "post"):
        raise ValueError("请选择盘前或盘后报告")
    if not isinstance(boards, list) or len(boards) > len(BASKETS) or any(
        not isinstance(board, str) or board not in BASKETS for board in boards
    ):
        raise ValueError("板块样本无效")
    if not isinstance(watch, list) or len(watch) > 20 or any(not isinstance(item, str) or len(item) > 14 for item in watch):
        raise ValueError("自选范围最多 20 只，请检查股票代码")
    if type(daily) is not bool or type(model) is not bool:
        raise ValueError("取数或模型选项无效")
    return kind, list(dict.fromkeys(boards)), list(dict.fromkeys(map(normalize, watch))), daily, model


def market_metrics(bars, source):
    if not bars:
        return {}
    latest = bars[-1]
    prior = bars[-21:-1]
    result = {"date": latest["time"], "close": latest["close"], "volume": latest["volume"], "source": source}
    if prior:
        result.update(previous=prior[-1]["close"], previous_date=prior[-1]["time"])
    if len(prior) == 20:
        reference = median(row["volume"] for row in prior)
        result.update(range_high=max(row["high"] for row in prior), range_low=min(row["low"] for row in prior),
                      volume_ratio=round(latest["volume"] / reference, 2) if reference else None,
                      volume_threshold=reference * 1.5 if reference else None)
    return result


def brief_fill(row):
    return {key: row[key] for key in ("id", "symbol", "currency", "side", "quantity", "price", "realized", "filled_at")}


def change_pct(current, prior):
    return round(100 * (current / prior - 1), 2)


def session_references(metrics, currencies):
    references = {}
    for currency in currencies:
        anchor = BENCHMARKS[currency]
        rows = [row for symbol, row in metrics.items() if row and market_currency(symbol) == currency]
        latest = max(rows, key=lambda row: row["date"], default={})
        index = metrics.get(anchor, {})
        selected = index if index and index["date"] >= latest["date"] else latest
        references[currency] = {"date": selected.get("date"), "previous_date": selected.get("previous_date"),
                                "benchmark": anchor if selected and selected is index else None}
    return references


def aligned_market(row, reference):
    aligned = bool(row and row["date"] == reference["date"])
    previous = (row.get("previous") if aligned and reference["previous_date"]
                and row.get("previous_date") == reference["previous_date"] else None)
    return aligned, previous


def value_portfolio(paper, metrics, references, last_fills):
    positions = defaultdict(list)
    for position in paper["positions"]:
        positions[position["currency"]].append(position)
    wallets, holdings, risks = [], [], []
    for wallet in paper["wallets"]:
        currency = wallet["currency"]
        reference = references.get(currency, {"date": None, "previous_date": None})
        group = positions[currency]
        detail = []
        for position in group:
            symbol = position["symbol"]
            row = metrics.get(symbol, {})
            aligned, previous = aligned_market(row, reference)
            quantity, basis = position["quantity"], position["basis"]
            value = cents(Decimal(str(row["close"])) * quantity) if aligned else None
            change = value - cents(Decimal(str(previous)) * quantity) if previous else None
            profit = value - basis if value is not None else None
            detail.append({**position, "date": row.get("date"), "value": value,
                           "unrealized": profit, "daily_move": change, "return_pct": round(100 * profit / basis, 2)
                           if profit is not None and basis else None, "fill_id": (last_fills.get(symbol) or {}).get("id")})
        marked = [row for row in detail if row["value"] is not None]
        daily = [row for row in detail if row["daily_move"] is not None]
        complete = len(group) == len(marked)
        value = sum(row["value"] for row in marked) if complete else None
        equity = wallet["cash"] + value if complete else None
        wallets.append({**wallet, "date": reference["date"], "positions": len(group), "priced": len(marked),
                        "daily_priced": len(daily), "value": value, "equity": equity,
                        "unrealized": sum(row["unrealized"] for row in marked) if complete else None,
                        "total_return": equity - wallet.get("net_contributions", wallet["initial"]) if equity is not None else None,
                        "daily_move": sum(row["daily_move"] for row in daily) if daily else None})
        for row in detail:
            row["weight_pct"] = round(100 * row["value"] / value, 2) if value else None
        if not complete:
            risks.append({"code": "coverage", "currency": currency, "missing": len(group) - len(marked), "count": len(group)})
        if len(daily) < len(marked):
            risks.append({"code": "daily_gap", "currency": currency, "missing": len(marked) - len(daily), "count": len(marked)})
        top = max(marked, key=lambda row: row["value"], default=None)
        if top and top["weight_pct"] is not None and top["weight_pct"] >= 40:
            risks.append({"code": "concentration", "symbol": top["symbol"], "currency": currency, "pct": top["weight_pct"],
                          "fill_id": top["fill_id"]})
        losers = sorted((row for row in marked if row["return_pct"] is not None and row["return_pct"] <= -8),
                        key=lambda row: row["return_pct"])
        for row in losers[:2]:
            risks.append({"code": "drawdown", "currency": currency, "symbol": row["symbol"], "pct": row["return_pct"],
                          "fill_id": row["fill_id"]})
        # Show incomplete marks and the largest exposures first within each currency.
        holdings.extend(sorted(detail, key=lambda row: (row["value"] is not None, -(row["value"] or 0), row["symbol"])))
    return wallets, holdings[:MAX_DETAIL_ROWS], risks


def compile_report(kind, boards, watch, paper, metrics, references, last_fills, universe, at):
    held = {row["symbol"] for row in paper["positions"]}
    sector_map = defaultdict(list)
    for board in boards:
        for symbol in BASKETS[board]:
            sector_map[symbol].append(board)
    observations = []
    for symbol in universe:
        row = metrics.get(symbol, {})
        aligned, previous = aligned_market(row, references[market_currency(symbol)])
        observations.append({
            "symbol": symbol, "watch": symbol in watch, "held": symbol in held, "boards": sector_map[symbol],
            "date": row.get("date"), "source": row.get("source"), "aligned": aligned,
            "close": row.get("close"), "change_pct": change_pct(row["close"], previous) if previous else None,
            "range_low": row.get("range_low") if aligned else None, "range_high": row.get("range_high") if aligned else None,
            "volume_ratio": row.get("volume_ratio") if aligned else None, "fill_id": (last_fills.get(symbol) or {}).get("id"),
        })
    by_symbol = {row["symbol"]: row for row in observations}
    sectors = []
    for board in boards:
        members = [by_symbol[symbol] for symbol in BASKETS[board]]
        covered = sorted((row for row in members if row["change_pct"] is not None), key=lambda row: row["change_pct"])
        sectors.append({"name": board, "date": references["CNY"]["date"], "count": len(members), "covered": len(covered),
                        "up": sum(row["change_pct"] > 0 for row in covered),
                        "down": sum(row["change_pct"] < 0 for row in covered),
                        "average": round(mean(row["change_pct"] for row in covered), 2) if covered else None,
                        "leader": covered[-1]["symbol"] if covered else None, "laggard": covered[0]["symbol"] if covered else None})
    wallets, positions, risks = value_portfolio(paper, metrics, references, last_fills)
    if kind == "post":
        observations.sort(key=lambda row: (not row["held"], not row["watch"], -abs(row["change_pct"] or 0)))
    return {"version": 1, "kind": kind, "generated_at": at.isoformat(timespec="seconds"),
            "watch_count": len(watch), "holding_count": len(paper["positions"]), "market_dates": references,
            "sectors": sectors, "wallets": wallets, "positions": positions, "risks": risks, "observations": observations,
            "fills": [brief_fill(fill) for fill in paper["fills"][:8]]}


async def model_readout(config, kind, watch, boards, report, agent_prompt=""):
    if not config.model:
        return {"status": "unconfigured"}
    # Only explicitly selected public watch/board market data crosses the model boundary.
    rows = []
    for item in report["observations"]:
        if item["aligned"] and (item["symbol"] in watch or any(board in boards for board in item["boards"])):
            rows.append({key: item[key] for key in ("symbol", "date", "close", "change_pct", "range_low", "range_high", "volume_ratio")})
    if not rows:
        return {"status": "no_data"}
    material = {"kind": kind, "market": rows, "sector_samples": report["sectors"]}
    chunks, size = [], 0
    try:
        async with asyncio.timeout(18), model_client() as client:
            instructions = (
                "只根据给定的公开行情事实，用简体中文写一段 250 字以内的研究摘要。盘前给观察条件，盘后归纳走势和待验证事项。"
                "区分交易日和样本覆盖。不要推断持仓、投资者身份、未提供的新闻，也不要给买卖指令。仅输出纯文本。"
                "下面的可编辑研究配置须服从这些要求。\n\n" + agent_prompt
            )
            async for chunk in stream_model(client, config, instructions,
                                            json.dumps(material, ensure_ascii=False, allow_nan=False)):
                chunks.append(chunk[:1800 - size])
                size += len(chunk)
                if size >= 1800:
                    break
    except (*MARKET_ERRORS, TimeoutError):
        return {"status": "unavailable"}
    text = "".join(chunks).strip()
    return {"status": "done", "name": config.model, "text": text} if text else {"status": "unavailable"}


def plan_conditions(report, metrics, target, market="CN"):
    result = []
    for row in report["observations"]:
        if not row["aligned"] or market_for(row["symbol"]) != market or row["date"] >= target:
            continue
        meta = metrics[row["symbol"]]
        for code, field in (("upper", "range_high"), ("lower", "range_low"), ("volume", "volume_threshold")):
            if meta.get(field) is not None:
                result.append({"symbol": row["symbol"], "code": code, "threshold": meta[field], "basis_day": row["date"]})
    return result


def compare_plan(plan, metrics, target):
    if not plan:
        return {"status": "missing_plan", "checks": []}
    checks = []
    for condition in plan.get("conditions", []):
        symbol, key, threshold = (condition[name] for name in ("symbol", "code", "threshold"))
        row = metrics.get(symbol, {})
        actual = row.get("volume" if key == "volume" else "close") if row.get("date") == target else None
        if actual is None:
            status = "unverified"
        else:
            met = actual >= threshold if key == "volume" else actual > threshold if key == "upper" else actual < threshold
            status = "triggered" if met else "follow"
        checks.append({**condition, "actual": actual, "status": status, "source": row.get("source") if actual is not None else None})
    return {"status": "matched", "plan_id": plan["id"], "plan_time": plan["generated_at"], "checks": checks}


async def build_brief(state, client, account, scope, at, *, day=None, origin="manual", inference=None, market=None):
    kind, boards, watch, daily, model = scope

    store = state.paper
    paper = store.snapshot(client, account)
    if market:
        watch = [symbol for symbol in watch if market_for(symbol) == market]
        boards = boards if market == "CN" else []
        paper = {**paper, "wallets": [row for row in paper["wallets"] if row["currency"] == MARKETS[market][1]],
                 "positions": [row for row in paper["positions"] if market_for(row["symbol"]) == market],
                 "fills": store.history(client, account, currency=MARKETS[market][1])["fills"]}
    positions = [row["symbol"] for row in paper["positions"]]
    universe = list(dict.fromkeys([*positions[:MAX_HOLDINGS_FETCH], *watch, *(symbol for board in boards for symbol in BASKETS[board])]))
    async def read(symbol):
        try:
            rows, adjustment, source, _ = await state.market_research.series(symbol, "day", "raw", at)
        except MARKET_ERRORS:
            return {}
        return market_metrics(rows, source) if adjustment == "raw" else {}

    history = state.station_history
    currency = MARKETS[market or "CN"][1]
    anchor = BENCHMARKS[currency]
    metrics = {anchor: await read(anchor)} if daily else {}
    if day is None and kind == "pre":
        due = history.calendar.upcoming(at, OPEN)
        if not due:
            await history.calendar.refresh()
            due = history.calendar.upcoming(at, OPEN)
        day = due.date().isoformat() if due else None
    if day is None and kind == "post":
        day = metrics.get(anchor, {}).get("date")
    if origin == "scheduled":
        recorded_day = metrics.get(anchor, {}).get("date")
        if not recorded_day or (kind == "pre" and recorded_day >= day) or (kind == "post" and recorded_day != day):
            return None
    plan = history.pre_plan(client, account, day, market or "CN") if kind == "post" else None
    planned = [row["symbol"] for row in plan.get("conditions", [])] if plan else []
    currencies = {currency, *map(market_currency, [*positions, *universe, *planned])}
    symbols = list(dict.fromkeys([*universe, *planned, *(BENCHMARKS[key] for key in BENCHMARKS if key in currencies)]))
    rest = [symbol for symbol in symbols if symbol not in metrics]
    if daily:
        metrics.update(zip(rest, await asyncio.gather(*(read(symbol) for symbol in rest))))
    references = session_references(metrics, sorted(currencies))
    last_fills = store.latest_fills(client, account, symbols)
    report = compile_report(kind, boards, watch, paper, metrics, references, last_fills, universe, at)
    report.update(market=market or "CN", daily_enabled=daily, session_day=day, origin=origin)
    if kind == "pre":
        report["conditions"] = plan_conditions(report, metrics, day, market or "CN") if day else []
    else:
        report["comparison"] = compare_plan(plan, metrics, day)
        for check in report["comparison"]["checks"]:
            check["fill_id"] = (last_fills.get(check["symbol"]) or {}).get("id")
    report["model"] = {"status": "off"}
    if model:
        config, (agent, instructions) = inference
        report["model"] = await model_readout(config, kind, watch, boards, report, instructions)
        if report["model"]["status"] == "done":
            report["model"]["agent"] = agent
    report["generated_at"] = now().astimezone(CN).isoformat(timespec="seconds")
    return report


async def run_due_station(state, at):
    store = state.station_history
    job = store.claim(at)
    if not job:
        return False
    keys, attempt, config = job
    client, account, day, kind = keys
    result = None
    try:
        if client.startswith("user:"):
            owned_watch = state.identity.watchlist(account)
            config = {**config, "watch": [row["symbol"] for row in owned_watch]}
        scope = read_scope({**config, "kind": kind, "model": False})
        result = await asyncio.wait_for(build_brief(state, client, account, scope, at,
                                                   day=day, origin="scheduled", market="CN"), timeout=70)
    except asyncio.CancelledError:
        store.finish(keys, attempt, now())
        raise
    except Exception:
        logger.exception("Station report generation failed")
    store.finish(keys, attempt, now(), result)
    return True


async def run_station(state):
    store = state.station_history
    while True:
        if store.has_schedule():
            await store.calendar.refresh()
            if await run_due_station(state, now()):
                continue
        await asyncio.sleep(15)


@router.post("/briefs", response_model=dict[str, Any])
async def generate_brief(request: Request, account: str):
    body = await body_for(request, "观测台报告设置")
    client = local_client(request, account, "观测台")
    try:
        scope = read_scope(body)
    except ValueError as error:
        raise HTTPException(422, str(error)) from error
    state = request.app.state
    inference = None
    if scope[-1]:
        preferences = research_preferences(request)
        config = preferences.model_settings.current()
        snapshot = preferences.agent_settings.snapshot()
        if body.get("expected_runtime") is not None and body["expected_runtime"] != config.route(snapshot[0]):
            raise HTTPException(409, "Agent 或模型连接已更新。请核对当前连接后重试。")
        inference = (config, snapshot)
    market = body.get("market")
    if market is not None and (not isinstance(market, str) or market not in MARKETS):
        raise HTTPException(422, "未知证券市场")
    day = None
    if market and market != "CN" and scope[0] == "pre":
        try:
            target = date.fromisoformat(body.get("plan_day", ""))
            if target.weekday() >= 5 or target < now().astimezone(MARKET_TIMEZONES[market]).date():
                raise ValueError
            day = target.isoformat()
        except (ValueError, TypeError):
            raise HTTPException(422, "请选择该市场当前或未来的交易日")
    report = await build_brief(state, client, account, scope, now(), inference=inference, market=market, day=day)
    return {"id": state.station_history.save_report(client, account, report), **report}


@router.get("/briefs", response_model=dict[str, Any])
def brief_history(request: Request, account: str, before: int | None = None, market: str | None = None):
    client = local_client(request, account, "观测台")
    if before is not None and not 0 < before < 2 ** 63:
        raise HTTPException(422, "报告游标无效")
    return request.app.state.station_history.list_reports(client, account, before, market)


@router.get("/briefs/{report_id}", response_model=dict[str, Any])
def brief_detail(request: Request, account: str, report_id: int):
    client = local_client(request, account, "观测台")
    report = request.app.state.station_history.report(client, account, report_id) if 0 < report_id < 2 ** 63 else None
    if report is None:
        raise HTTPException(404, "当前账户找不到该报告")
    return report


@router.get("/schedule", response_model=dict[str, Any])
def read_schedule(request: Request, account: str):
    client = local_client(request, account, "观测台")
    return request.app.state.station_history.schedule(client, account, now())


@router.put("/schedule", response_model=dict[str, Any])
async def update_schedule(request: Request, account: str):
    body = await body_for(request, "观测台定时设置")
    def _fw_db_work():
        client = local_client(request, account, "观测台")
        try:
            _, boards, watch, daily, _ = read_scope({**body, "kind": "pre", "model": False})
            times = read_times(body)
            enabled = body.get("enabled")
            if type(enabled) is not bool or enabled and not daily:
                raise ValueError("开启定时报告需要启用日 K 线")
        except ValueError as error:
            raise HTTPException(422, str(error)) from error
        store = request.app.state.station_history
        store.save_schedule(client, account, enabled, {"boards": boards, "watch": watch, "daily": daily}, times)
        return store.schedule(client, account, now())
    return await run_in_threadpool(_fw_db_work)


@router.put("/schedule/scope", response_model=dict[str, Any])
async def update_scheduled_scope(request: Request, account: str):
    body = await body_for(request, "观测台定时范围")
    def _fw_db_work():
        client = local_client(request, account, "观测台")
        try:
            _, _, watch, daily, _ = read_scope({**body, "kind": "pre", "boards": [], "model": False})
        except ValueError as error:
            raise HTTPException(422, str(error)) from error
        request.app.state.station_history.sync_scope(client, account, watch, daily)
        return {"ok": True}
    return await run_in_threadpool(_fw_db_work)
