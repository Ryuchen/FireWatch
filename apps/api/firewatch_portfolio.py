"""Deterministic, account-scoped A-share portfolio comparisons."""

import asyncio
from bisect import bisect_right
from collections import Counter
from datetime import date, datetime, timedelta
from decimal import Decimal
from gzip import compress, decompress
from hashlib import sha256
import json
from math import isfinite
import re
from uuid import uuid4

import httpx
from fastapi import APIRouter, HTTPException, Request
from starlette.concurrency import run_in_threadpool

from firewatch_factors import (FACTOR_CATALOG, entry_signal as template_entry_signal, exit_signal as template_exit_signal,
                               factor_snapshot, strategy_catalog)
from firewatch_paper import cents, money
from firewatch_performance import attach_performance
from firewatch_plan import DEFAULT_PLAN
from firewatch_screening import screening_snapshot, stock_dataset
from firewatch_sensitivity import (VERSION as SENSITIVITY_VERSION, attribute, experiment_config,
                                   original_levels, scenario_rules, scenarios)
from firewatch_sources import CN, INDEX_SYMBOLS, normalize
from firewatch_station_history import CLOSE
from firewatch_strategy_definitions import ENTRY_DAYS, RULES, StrategyDefinitions, delete_definitions, strategy_spec
from firewatch_symbol_names import names_for_symbols, resolve_tokens
from firewatch_strategy_risk import budget_fit_lots, has_exposure_limit, sized_entry
from firewatch_http import body_for
from firewatch_schemas import (DefinitionsCatalogResponse, PortfolioRunDetailResponse, PortfolioRunSummaryResponse,
                               SensitivityArchivedResponse, SensitivitySummaryResponse, SensitivityTraceResponse,
                               SensitivityVerifyResponse, StrategyDefinitionResponse)
from firewatch_tracking import account_context, local_client

router = APIRouter(prefix="/api/research/portfolio-backtests")
BENCHMARK = "sz399107"
PRICES = ("open", "high", "low", "close")
QUESTION = "按同日收盘放量突破、多周期趋势与相对强弱排序。"
SINGLE_SAMPLE_ENGINE = 1
GROUPED_ENGINE = 2
HISTORICAL_GROUP_ENGINE = 3
COMPLETE_RANKING = "complete-members-v1"
WALK_FORWARD_VERSION = 1
MAX_SYMBOLS = 100  # Matches the ranked rows returned by screening_snapshot.
MAX_GROUPS = 20


def encoded(data):
    return json.dumps(data, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()


def digest(data):
    return sha256(encoded(data)).hexdigest()


def parse_date(value):
    if not isinstance(value, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
        raise ValueError("日期须采用 YYYY-MM-DD")
    return date.fromisoformat(value)


def symbols_for(values):
    if not isinstance(values, list) or not 1 <= len(values) <= MAX_SYMBOLS:
        raise ValueError(f"每次回测需要 1 至 {MAX_SYMBOLS} 只 A 股")
    result = set()
    for value in values:
        symbol = normalize(value)
        if not re.fullmatch(r"(sh|sz|bj)\d{6}", symbol) or symbol in INDEX_SYMBOLS or symbol == BENCHMARK:
            raise ValueError(f"不支持的回测标的 · {symbol}")
        result.add(symbol)
    return sorted(result)


def strategy_engine(config):
    groups = config.get("groups", [])
    if any("catalog_board" in group for group in groups):
        return HISTORICAL_GROUP_ENGINE
    return GROUPED_ENGINE if groups else SINGLE_SAMPLE_ENGINE


def check_risk_groups(definition, groups):
    if definition and "group_exposure_pct" in definition["spec"]["rules"] and not groups:
        raise ValueError("已启用板块敞口上限，请添加固定概念成分或选择逐日归档板块")


def rule_version(config, engine, *, rules=None, plan=None, **policy):
    spec = config.get("definition", {}).get("spec", {})
    plan = spec.get("plan", DEFAULT_PLAN) if plan is None else plan
    if spec:
        policy["execution_contract"] = "paper-ledger-v1"
    if plan != DEFAULT_PLAN:
        policy["entry_plan"] = plan
    if spec.get("entry_day", "daily") != "daily":
        policy["entry_day"] = spec["entry_day"]
    strategy = spec.get("strategy", {"template": "breakout"})
    if strategy["template"] != "breakout":
        policy["strategy"] = strategy
    if config.get("ranking_policy") and (policy.get("top_only") or "walk_forward" in policy):
        policy["ranking_policy"] = config["ranking_policy"]
    return digest({"engine": engine, **(spec.get("rules", RULES) if rules is None else rules), **policy})


def parse_groups(value, catalog, sessions):
    if not isinstance(value, list) or not 1 <= len(value) <= MAX_GROUPS:
        raise ValueError(f"概念分组须包含 1 至 {MAX_GROUPS} 个板块")
    groups, boards = {}, set()
    for row in value:
        if not isinstance(row, dict):
            raise ValueError("每组需要填写板块名称和成分股代码")
        if "catalog_board" in row:
            board = row["catalog_board"]
            if (not isinstance(board, str) or not re.fullmatch(r"pt[A-Za-z0-9]{6,16}", board)
                    or board in boards or set(row) != {"catalog_board"}):
                raise ValueError("逐日板块须指定唯一的腾讯概念代码，成分由本地归档提供")
            if catalog is None:
                raise ValueError("本地概念成分归档未启用")
            group = catalog.concept_timeline(board, sessions, MAX_SYMBOLS)
            if not group["symbols"]:
                raise ValueError(f"「{group['name']}」在此区间没有已归档的成分股")
            boards.add(board)
        else:
            if not isinstance(row.get("name"), str):
                raise ValueError("每组需要填写板块名称和成分股代码")
            group = {"name": row["name"].strip(), "symbols": symbols_for(row.get("symbols"))}
            if row.get("as_of") is not None:
                group["as_of"] = str(parse_date(row["as_of"]))
            if row.get("observed_at") is not None:
                observed = datetime.fromisoformat(row["observed_at"]) if isinstance(row["observed_at"], str) else None
                if observed is None or observed.utcoffset() is None or str(observed.astimezone(CN).date()) != group.get("as_of"):
                    raise ValueError("成分同步时间须包含时区，并与成分日期一致")
                group["observed_at"] = observed.astimezone(CN).isoformat()
        name = group["name"]
        if not 1 <= len(name) <= 80 or name.casefold() in groups:
            raise ValueError("板块名称须为 1 至 80 字，同一次回测中名称不能重复")
        groups[name.casefold()] = group
    return [groups[key] for key in sorted(groups)]


def parse_walk_forward(value, sessions, groups):
    if not isinstance(value, dict):
        raise ValueError("滚动验证需要填写训练窗和验证窗")
    training = value.get("training_sessions")
    testing = value.get("test_sessions")
    if type(training) is not int or type(testing) is not int or training < 5 or testing < 2:
        raise ValueError("训练窗至少 5 个交易日，验证窗至少 2 个交易日")
    if training + testing > len(sessions):
        raise ValueError(f"当前区间有 {len(sessions)} 个交易日，至少需要 {training + testing} 个来完成首轮验证")
    for group in groups:
        if group.get("as_of", "") > sessions[0]:
            raise ValueError(f"「{group['name']}」的成分日期晚于首个训练交易日，请使用当时已知的成分")
        if "observed_at" in group and datetime.fromisoformat(group["observed_at"]) > datetime.combine(parse_date(sessions[0]), CLOSE, CN):
            raise ValueError(f"「{group['name']}」的成分在首个训练交易日收盘后才同步，请使用收盘时已知的成分")
    return {"version": WALK_FORWARD_VERSION, "training_sessions": training, "test_sessions": testing}


def checked_prices(row, stamp, *, raw):
    values = {key: row.get(key) for key in (*PRICES, "volume")}
    if any(type(value) not in (int, float) or not isfinite(value) or abs(value) > 10**14
           for value in values.values()):
        raise ValueError(f"{stamp} 含无效价量")
    if (values["volume"] < 0 or raw and min(values[key] for key in PRICES) <= 0
            or values["low"] > min(values["open"], values["close"])
            or values["high"] < max(values["open"], values["close"])):
        raise ValueError(f"{stamp} 的开高低收或成交量不一致")
    return values


def checked_bars(rows, first, last, *, minute=False, raw=True):
    if not isinstance(rows, list) or len(rows) > 40000:
        raise ValueError("行情序列无效或过长")
    stamp_key = "time" if minute else "date"
    dates = {}
    for row in rows:
        if not isinstance(row, dict):
            raise ValueError("行情每一行须为对象")
        stamp = row.get(stamp_key, row.get("time"))
        if minute:
            at = datetime.fromisoformat(stamp) if isinstance(stamp, str) else None
            if at is None or at.utcoffset() is None:
                raise ValueError("分钟线须包含时区偏移")
            at = at.astimezone(CN)
            if at.time() > CLOSE:
                continue
            stamp, day = at.isoformat(timespec="seconds"), at.date()
        else:
            day = parse_date(stamp)
        if not first <= day <= last:
            continue
        values = checked_prices(row, stamp, raw=raw)
        if stamp in dates:
            raise ValueError(f"行情日期或时间重复 · {stamp}")
        # JSON clients may send 10 or 10.0 for the same quote. Freeze the same numeric representation.
        dates[stamp] = {stamp_key: stamp, **{key: float(value) if value else 0.0 for key, value in values.items()}}
    return [dates[stamp] for stamp in sorted(dates)]


def backtest_input(body, calendar, now, catalog=None, *, definition=None):
    first, last = parse_date(body.get("start")), parse_date(body.get("end"))
    if not first <= last <= now.date() or (last - first).days > 365:
        raise ValueError("回测起止日期无效，最多一年")
    if last == now.date() and now.time() < CLOSE and calendar.is_open(last):
        raise ValueError("结束日期须为已经收盘的交易日或休市日")
    if any(year not in calendar.years for year in range(first.year, last.year + 1)):
        raise ValueError("指定区间缺少已核验的 A 股交易日历")
    session_dates = [first + timedelta(days=offset) for offset in range((last - first).days + 1)]
    sessions = [str(day) for day in session_dates if calendar.is_open(day)]
    if not sessions:
        raise ValueError("指定区间没有交易日")
    capital = cents(money(body.get("capital", "200000"), 2, "起始资金"))
    if not 100 <= capital <= 10_000_000_000:
        raise ValueError("起始资金须为 1 元至 1 亿元")
    label = body.get("label", "")
    if not isinstance(label, str) or len(label) > 80:
        raise ValueError("样本名称最多 80 字")
    dataset = body.get("dataset")
    group_values = body.get("groups")
    explicit_sample = definition is not None and bool(body.get("symbols"))
    if dataset is not None:
        if not isinstance(dataset, dict) or not isinstance(dataset.get("names"), dict) or not isinstance(dataset.get("data"), dict):
            raise ValueError("行情文件须包含 names 与 data")
        names, records = dataset["names"], dataset["data"]
        if group_values is None and not explicit_sample:
            group_values = dataset.get("groups")
        source = dataset.get("source", "导入的腾讯口径行情（加法前复权）")
        if not isinstance(source, str) or len(source) > 350:
            raise ValueError("行情来源文字过长")
    groups = parse_groups(group_values, catalog, sessions) if group_values is not None else []
    check_risk_groups(definition, groups)
    if any(group.get("as_of", "") > str(now.date()) or
           ("observed_at" in group and datetime.fromisoformat(group["observed_at"]) > now) for group in groups):
        raise ValueError("板块成分日期不能晚于今天")
    if groups:
        symbols = symbols_for(sorted({symbol for group in groups for symbol in group["symbols"]}))
    elif dataset is not None and not explicit_sample:
        symbols = symbols_for(list(names))
        if set(names) != set(symbols):
            raise ValueError("行情文件的 names 须使用标准 A 股代码")
    else:
        symbols = symbols_for(body.get("symbols"))

    if dataset is not None:
        for symbol in symbols:
            if symbol not in names or symbol not in records:
                raise ValueError(f"行情文件缺少所选标的 · {symbol}")
        names = {symbol: names[symbol] for symbol in symbols}
        if not all(isinstance(name, str) and len(name) <= 100 for name in names.values()):
            raise ValueError("行情文件的 names 须使用股票名称")
    else:
        names = {symbol: symbol for symbol in symbols}
        source = "本地仓库 · 腾讯财经前复权和不复权日线"
        records = None

    if (definition and "require_complete_ranking" in body
            and body["require_complete_ranking"] is not definition["spec"]["require_complete_ranking"]):
        raise ValueError("排名口径须与选择的策略版本一致")
    complete_ranking = definition["spec"]["require_complete_ranking"] if definition else body.get("require_complete_ranking", False)
    if type(complete_ranking) is not bool:
        raise ValueError("完整成分排名须为开关值")
    history = {"start": str(first), "end": str(last), "capital": capital, "label": label.strip(),
               "source": source, "names": names, "sessions": sessions}
    if definition:
        history["definition"] = definition
    if complete_ranking:
        history["ranking_policy"] = COMPLETE_RANKING
    if groups:
        history["groups"] = groups
    if body.get("walk_forward") is not None:
        history["walk_forward"] = parse_walk_forward(body["walk_forward"], sessions, groups)
    return history, records


def warehouse_window(history):
    return parse_date(history["start"]) - timedelta(days=180), parse_date(history["end"])


def warehouse_rows(store, history):
    warmup, last = warehouse_window(history)
    rows = {symbol: {basis: store.rows(symbol, basis, warmup, last, provider="tencent")
                     for basis in ("raw", "qfq")} for symbol in history["names"]}
    rows[BENCHMARK] = {"raw": store.rows(BENCHMARK, "raw", warmup, last)}
    return rows


async def fill_warehouse_gaps(store, research, history):
    if store is None:
        raise ValueError("本地行情仓库未启用，可导入历史行情文件")
    records = warehouse_rows(store, history)
    sessions = set(history["sessions"])
    first = history["sessions"][0]
    missing = {}
    for symbol, record in records.items():
        days = {row["time"] for row in record["raw"]}
        if symbol == BENCHMARK:
            if sessions - days or not any(stamp < first for stamp in days):
                missing[symbol] = ("raw",)
        else:
            adjusted = {row["time"] for row in record["qfq"]}
            if days != adjusted or sessions - days or sum(stamp < first for stamp in days) < 20:
                missing[symbol] = ("raw", "qfq")
    if not missing:
        return records

    warmup, last = warehouse_window(history)
    window_start, window_end = str(warmup), str(last)
    slots = asyncio.Semaphore(4)

    async def fetch(symbol, bases):
        async with slots:
            pages = {}
            try:
                for basis in bases:
                    rows, actual = await research.warehouse_page(symbol, basis, warmup, last)
                    window = [row for row in rows if window_start <= row["time"] <= window_end]
                    if not window or actual != basis:
                        return
                    pages[basis] = window
            except (httpx.HTTPError, KeyError, ValueError, TypeError):
                return
            if "qfq" in pages and {row["time"] for row in pages["raw"]} != {row["time"] for row in pages["qfq"]}:
                return
            for basis, rows in pages.items():
                store.upsert(symbol, basis, rows, "tencent")

    try:
        async with asyncio.timeout(35):
            await asyncio.gather(*(fetch(symbol, bases) for symbol, bases in missing.items()))
    except TimeoutError:
        pass  # Completed refills remain available for the next run.
    return warehouse_rows(store, history)


def freeze_history(history, records):
    first, last = history["start"], history["end"]
    warmup, end = warehouse_window(history)
    symbols, sessions = history["names"], history["sessions"]

    benchmark_record = records.get(BENCHMARK)
    benchmark = checked_bars(benchmark_record.get("raw", []), warmup, end) if isinstance(benchmark_record, dict) else []
    benchmark_days = {row["date"] for row in benchmark}
    missing = sorted(set(sessions) - benchmark_days)
    if missing:
        raise ValueError(f"深证 A 指缺少 {len(missing)} 个交易日的日线，首个缺口 {missing[0]}")
    if not any(row["date"] < sessions[0] for row in benchmark):
        raise ValueError("深证 A 指缺少回测开始前的收盘基准")
    expected = set(sessions)
    if any(first <= stamp <= last and stamp not in expected for stamp in benchmark_days):
        raise ValueError("深证 A 指的日期与 A 股交易日历不符")

    instruments, coverage = {}, []
    short_history, unpaired = [], []
    for symbol in symbols:
        record = records.get(symbol) or {}
        if not isinstance(record, dict):
            raise ValueError(f"{symbol} 的行情数据无效")
        raw = checked_bars(record.get("raw", []), warmup, end)
        qfq = checked_bars(record.get("qfq", []), warmup, end, raw=False)
        minute = checked_bars(record.get("m15", []), warmup, end, minute=True)
        raw_days = {row["date"] for row in raw}
        adjusted_days = {row["date"] for row in qfq}
        if raw_days != adjusted_days:
            unpaired.append(symbol)
            continue
        if any(first <= stamp <= last and stamp not in expected for stamp in raw_days):
            raise ValueError(f"{symbol} 的日期与交易日历不符")
        if not raw_days & expected or len(raw) < 21:
            short_history.append(symbol)
            continue
        absent = sorted(expected - raw_days)
        coverage.append({"symbol": symbol, "missing_sessions": absent, "minute_bars": len(minute),
                         "warmup_bars": sum(stamp < sessions[0] for stamp in raw_days)})
        instruments[symbol] = {"raw": raw, "qfq": qfq, "m15": minute}

    if short_history or unpaired:
        reasons = []
        if short_history:
            reasons.append("缺少回测日线或 20 根历史参考日线 · " + "、".join(short_history))
        if unpaired:
            reasons.append("不复权与前复权交易日无法对齐 · " + "、".join(unpaired))
        raise ValueError(f"{len(short_history) + len(unpaired)}/{len(symbols)} 只标的行情待补齐。" + "。".join(reasons))
    return {**history, "benchmark": benchmark, "instruments": instruments, "coverage": coverage}


def memberships_on(groups, day):
    memberships = {}
    for group in groups:
        members = group["symbols"]
        if "membership" in group:
            members = next((point["symbols"] for point in reversed(group["membership"]) if point["date"] <= day), [])
        for symbol in members:
            memberships.setdefault(symbol, []).append(group["name"])
    return memberships


def first_adjustment_change(raw, adjusted, signal_day, opened, through):
    """First paired close whose additive adjustment differs from the entry signal's basis."""
    if signal_day not in raw or signal_day not in adjusted:
        return None
    initial = Decimal(str(raw[signal_day])) - Decimal(str(adjusted[signal_day]))
    return min((day for day in raw.keys() & adjusted.keys() if opened <= day <= through
                and abs(Decimal(str(raw[day])) - Decimal(str(adjusted[day])) - initial) >= Decimal("0.011")),
               default=None)


def build_signals(history, raw, *, plan=None):
    benchmark = history["benchmark"]
    spec = history.get("definition", {}).get("spec", {})
    plan = spec.get("plan", DEFAULT_PLAN) if plan is None else plan
    entry_day = spec.get("entry_day", "daily")
    strategy = spec.get("strategy", {"template": "breakout", "parameters": {}})
    template, parameters = strategy["template"], strategy["parameters"]
    minute_days = {symbol: [row["time"][:10] for row in record["m15"]]
                   for symbol, record in history["instruments"].items() if record["m15"]}
    groups = history.get("groups", [])
    signals = {}
    for day in history["sessions"]:
        entry_due = entry_day == "daily" or date.fromisoformat(day).weekday() == ENTRY_DAYS.index(entry_day) - 1
        memberships = memberships_on(groups, day)
        daily_benchmark = [row for row in benchmark if row["date"] <= day]
        calendar = [row["date"] for row in daily_benchmark]
        instruments = {}
        for symbol, record in history["instruments"].items():
            if groups and symbol not in memberships:
                continue
            # Keep the lookback in the price scale available on this session, before later actions.
            adjusted = [row for row in record["qfq"] if row["date"] <= day]
            offset = raw[symbol][adjusted[-1]["date"]]["close"] - adjusted[-1]["close"] if adjusted else 0
            daily = [{**row, **{key: round(row[key] + offset, 4) for key in PRICES}} for row in adjusted]
            instruments[symbol] = {"daily": daily, "daily_adjustment": "qfq", "trading_dates": calendar}
            if symbol in minute_days:
                minute_end = bisect_right(minute_days[symbol], day)
                instruments[symbol].update(m15=record["m15"][:minute_end], m15_adjustment="raw")
        ranked = {"eligible": 0, "rows": []}
        if instruments:
            doc = {"as_of": f"{day}T15:05:00+08:00", "benchmark_daily": daily_benchmark, "instruments": instruments}
            evidence, cutoff, _, _, tag = stock_dataset(doc, QUESTION, plan=plan, intraday_study=False)
            snapshot = screening_snapshot(evidence, tag, cutoff, plan=plan)
            if snapshot["trading_date"] == day:
                ranked = snapshot
        member_groups = memberships if groups else dict.fromkeys(history["names"], ("所选样本",))
        gaps = {}
        if entry_due and history.get("ranking_policy") == COMPLETE_RANKING:
            covered = {row["symbol"] for row in ranked["rows"] if row["state"] != "excluded" and row["date"] == day
                       and not (base_entry(row, plan) and row.get("match") == "unknown")}
            for symbol in sorted(member_groups.keys() - covered):
                for group in member_groups[symbol]:
                    gaps.setdefault(group, []).append(symbol)
            ranked["rank_gaps"] = gaps
        group_ranks = Counter()
        for row in ranked["rows"]:
            if template != "breakout" and row["state"] != "excluded":
                adjusted = instruments[row["symbol"]]["daily"]
                row["factors"] = factor_snapshot(adjusted, fast=parameters.get("fast", 12), slow=parameters.get("slow", 26),
                                                rsi_period=parameters.get("period", 14),
                                                boll_period=parameters.get("period", 20),
                                                boll_multiple=parameters.get("multiple", 2))
            if template != "breakout":
                approved, reason = template_entry_signal(row.get("factors", {}), strategy)
                row["entry_signal"] = entry_due and approved and row.get("match", "pass") == "pass"
                row["signal_reason"] = reason
                if not row["entry_signal"]:
                    row["entry_reason"] = "非约定入场检查日" if not entry_due else reason
            elif plan["criteria"] or entry_day != "daily":
                row["entry_signal"] = entry_due and base_entry(row, plan) and row.get("match", "pass") == "pass"
                if base_entry(row, plan) and not row["entry_signal"]:
                    row["entry_reason"] = ("非约定入场检查日" if not entry_due else "、".join(row["match_reasons"]))
            if not entry_signal(row):
                continue
            member_ranks = {}
            for group in member_groups[row["symbol"]]:
                if group in gaps:
                    row.setdefault("pending_groups", []).append(group)
                else:
                    group_ranks[group] += 1
                    member_ranks[group] = group_ranks[group]
            if groups:
                row["group_ranks"] = member_ranks
        if template != "breakout":
            def template_order(row):
                if row["state"] == "excluded":
                    return (1, 0, 0, row["symbol"])
                factors = row.get("factors", {})
                if template == "rsi_reversion":
                    metric = factors.get("strategy_rsi")
                    return (0, not row["entry_signal"], metric if metric is not None else float("inf"), row["symbol"])
                if template == "boll_reversion":
                    close, lower = factors.get("close"), factors.get("strategy_boll_lower")
                    metric = (close - lower) / lower if close is not None and lower else float("inf")
                    return (0, not row["entry_signal"], metric, row["symbol"])
                metric = factors.get("strategy_macd_dif")
                return (0, not row["entry_signal"], -(metric if metric is not None else float("-inf")), row["symbol"])
            ranked["rows"].sort(key=template_order)
            rank = 0
            for row in ranked["rows"]:
                if row["state"] != "excluded":
                    rank += 1
                    row["rank"] = rank
        signals[day] = ranked
    return signals


def base_entry(row, plan):
    return row["state"] == "confirmed" or (plan["criteria"].get("breakout") == "close" and row["state"] == "breakout")


def entry_signal(row):
    return row.get("entry_signal", row["state"] == "confirmed")


def signal_reason(row):
    if row.get("entry_signal") and row.get("signal_reason"):
        return row["signal_reason"]
    return "收盘突破" if row["state"] == "breakout" else "收盘放量突破"


def exit_reason(close, level, held, rules, *, strategy=None, factors=None):
    if strategy and strategy["template"] != "breakout":
        reason = template_exit_signal(factors or {}, strategy)
        if reason:
            return reason
    elif close <= level:
        return "收盘跌回突破位"
    if held >= rules["hold_sessions"]:
        return f"持满 {rules['hold_sessions']} 个交易日"
    return None


def fee(amount, side, rules=RULES):
    funds = Decimal(amount) / 100

    def rate(bps):
        return cents(funds * Decimal(str(bps)) / 10000)

    return {"commission": max(rules["minimum_commission"], rate(rules[side + "_bps"])),
            "transfer": rate(rules["transfer_bps"]), "tax": rate(rules["sell_tax_bps"]) if side == "sell" else 0,
            "slippage": rate(rules["slippage_bps"])}


def is_concentration_winner(signal, first):
    group_ranks = signal.get("group_ranks")
    return 1 in group_ranks.values() if group_ranks is not None else signal is first and not signal.get("pending_groups")


class MissingEquityEvent(ValueError):
    """A price adjustment requires a corporate-action ledger before this arm can be priced."""


def replay(history, signals, raw, *, top_only, engine, schedule=None, rules=None, plan=None):
    cash = peak = capital = history["capital"]
    if rules is None:
        rules = history.get("definition", {}).get("spec", {}).get("rules", RULES)
    strategy = history.get("definition", {}).get("spec", {}).get("strategy", {"template": "breakout", "parameters": {}})
    check_exposure = has_exposure_limit(rules)
    reserve = capital * rules["reserve_pct"] // 100
    position_cap = capital * rules["position_pct"] // 100
    lot = rules["lot"]
    book, queue = {}, []
    start = history["sessions"][0]
    closes = {symbol: previous[-1] for symbol, bars in raw.items()
              if (previous := [bar["close"] for day, bar in bars.items() if day < start])}
    fills, decisions, daily = [], [], []
    adjustment_close = {symbol: {row["date"]: row["close"] for row in record["qfq"]}
                        for symbol, record in history["instruments"].items()}

    def adjustment_offset(symbol, day):
        return raw[symbol][day]["close"] - adjustment_close[symbol][day]

    def execute(day, side, quantity, signal, reason):
        nonlocal cash
        symbol = signal["symbol"]
        price = Decimal(str(raw[symbol][day]["open"]))
        amount = cents(price * quantity)
        costs = fee(amount, side, rules)
        total_cost = sum(costs.values())
        cash += (amount if side == "sell" else -amount) - total_cost
        fill = {"date": day, "symbol": symbol, "side": side, "quantity": quantity, "price": float(price),
                "amount": amount, "fees": total_cost, "costs": costs, "cash": cash, "signal_date": signal["date"],
                "rank": signal["rank"], "reason": reason}
        if "group_ranks" in signal:
            fill["group_ranks"] = signal["group_ranks"]
        fills.append(fill)
        return fill

    for day in history["sessions"]:
        openings = {symbol: bars[day] for symbol, bars in raw.items() if day in bars}
        if check_exposure and queue:
            signal_day = queue[0]["date"]
            memberships = memberships_on(history.get("groups", []), signal_day)
            marks = {symbol: Decimal(str(bar["open"])) for symbol, bar in openings.items()
                     if bar["volume"] > 0 and signal_day in raw[symbol]}
            mark_issues = {symbol: "缺少信号日不复权收盘价" for symbol in openings if signal_day not in raw[symbol]}
        for symbol, position in book.items():
            # A change in the additive adjustment during a holding calls for explicit corporate-action
            # data. Stop rather than mark the split or distribution as a price return.
            if symbol in openings and abs(adjustment_offset(symbol, day) - position["offset"]) >= 0.011:
                raise MissingEquityEvent(f"{symbol} 在 {day} 持仓期间发生复权变化，缺少权益事件流水")
        protection = Decimal(rules["open_protection_pct"]) / 100

        def restricted(symbol, side):
            previous = Decimal(str(closes[symbol]))
            opening = cents(Decimal(str(openings[symbol]["open"])))
            return (opening >= cents(previous * (1 + protection)) if side == "buy"
                    else opening <= cents(previous * (1 - protection)))

        for symbol, position in list(book.items()):
            if not position["exit"]:
                continue
            exit_block = None
            if symbol not in openings:
                exit_block = "缺开盘行情"
            elif "definition" in history and not openings[symbol]["volume"]:
                exit_block = "当日无成交量"
            elif restricted(symbol, "sell"):
                exit_block = "触及模拟开盘保护"
            elif "definition" in history:
                amount = cents(Decimal(str(openings[symbol]["open"])) * position["quantity"])
                if sum(fee(amount, "sell", rules).values()) > amount:
                    exit_block = "费用超过成交金额"
            if exit_block:
                deferred = {"date": day, "symbol": symbol, "state": "exit_deferred", "reason": exit_block}
                if "group_ranks" in position["signal"]:
                    deferred["group_ranks"] = position["signal"]["group_ranks"]
                decisions.append(deferred)
                continue
            fill = execute(day, "sell", position["quantity"], position["signal"], position["exit"])
            fill["realized"] = fill["amount"] - fill["fees"] - position["basis"]
            del book[symbol]

        for signal in queue:
            symbol = signal["symbol"]
            reason = None
            risk = None
            if symbol in book:
                reason = "已有仓位"
            elif len(book) >= rules["positions"]:
                reason = "仓位已满"
            elif symbol not in openings:
                reason = "缺开盘行情"
            elif "definition" in history and not openings[symbol]["volume"]:
                reason = "当日无成交量"
            elif abs(adjustment_offset(symbol, day) - adjustment_offset(symbol, signal["date"])) >= 0.011:
                raise MissingEquityEvent(f"{symbol} 在信号日至 {day} 开盘之间发生复权变化，缺少权益事件流水")
            elif restricted(symbol, "buy"):
                reason = "触及模拟开盘保护"
            elif check_exposure:
                price = Decimal(str(openings[symbol]["open"]))
                quantity, reason, risk = sized_entry(
                    symbol, price, min(position_cap, cash - reserve), cash,
                    {stock: item["quantity"] for stock, item in book.items()}, marks, mark_issues, memberships, rules,
                    lambda amount: sum(fee(amount, "buy", rules).values()))
            else:
                price = Decimal(str(openings[symbol]["open"]))
                budget = min(position_cap, cash - reserve)
                quantity = budget_fit_lots(price, lot, budget, lambda gross: sum(fee(gross, "buy", rules).values()))
                if not quantity:
                    reason = "可用预算不足一手"
                elif "definition" in history:
                    gross = cents(price * quantity)
                    if sum(fee(gross, "buy", rules).values()) > gross:
                        reason = "费用超过成交金额"
            if reason:
                skipped = {"date": day, "symbol": symbol, "signal_date": signal["date"],
                           "rank": signal["rank"], "state": "entry_skipped", "reason": reason}
                if risk is not None:
                    skipped["risk"] = risk
                if "group_ranks" in signal:
                    skipped["group_ranks"] = signal["group_ranks"]
                decisions.append(skipped)
                continue
            fill = execute(day, "buy", quantity, signal, signal_reason(signal))
            if risk is not None:
                fill["risk"] = risk
            book[symbol] = {"quantity": quantity, "signal": signal, "age": 0, "exit": None,
                            "basis": fill["amount"] + fill["fees"],
                            "offset": adjustment_offset(symbol, signal["date"])}

        closes.update((symbol, row["close"]) for symbol, row in openings.items())
        for symbol, position in book.items():
            if symbol not in openings:
                continue
            position["age"] += 1
            if position["exit"]:
                continue
            factor_row = next((row for row in signals[day]["rows"] if row["symbol"] == symbol), {})
            position["exit"] = exit_reason(closes[symbol], position["signal"]["prior_high"], position["age"], rules,
                                           strategy=strategy, factors=factor_row.get("factors"))

        ranked = signals[day]
        confirmed = [row for row in ranked["rows"] if entry_signal(row)]
        decisions.extend({"date": day, "symbol": row["symbol"], "rank": row["rank"], "state": "entry_filtered",
                          "reason": row["entry_reason"]} for row in ranked["rows"] if row.get("entry_reason"))
        limit_entries = schedule[day] == "top" if schedule is not None else top_only
        queue = []
        for row in confirmed:
            group_ranks = row.get("group_ranks")
            if not limit_entries or is_concentration_winner(row, confirmed[0]):
                queue.append(row)
                continue
            skipped = {"date": day, "symbol": row["symbol"], "signal_date": day,
                       "rank": row["rank"], "state": "rank_skipped", "reason": "样本内同日仅取排名第一"}
            if group_ranks is not None:
                skipped.update(group_ranks=group_ranks, reason="未取得所属概念板块的当日第一名")
            if row.get("pending_groups"):
                skipped.update(state="rank_unverified", reason="成分行情不足，无法确认第一名", pending_groups=row["pending_groups"])
            decisions.append(skipped)
        market_value = sum(cents(Decimal(str(closes[symbol])) * position["quantity"])
                           for symbol, position in book.items())
        equity = cash + market_value
        peak = max(peak, equity)
        daily.append({"date": day, "cash": cash, "market_value": market_value, "equity": equity,
                      "drawdown_pct": round((peak - equity) / peak * 100, 8), "positions": len(book),
                      "eligible": ranked["eligible"], "signals": len(confirmed)})

    for row in queue:
        expired = {"date": history["sessions"][-1], "symbol": row["symbol"], "rank": row["rank"],
                   "signal_date": row["date"], "state": "entry_expired", "reason": "次日开盘超出回测区间"}
        if "group_ranks" in row:
            expired["group_ranks"] = row["group_ranks"]
        decisions.append(expired)
    orders = Counter(fill["side"] for fill in fills)
    pnl = daily[-1]["equity"] - capital
    strategy = "top" if top_only else "all"
    policy = {"top_only": top_only}
    if schedule is not None:
        strategy = "walk"
        policy = {"walk_forward": history["walk_forward"]}
    return {"id": strategy,
            "strategy_version": rule_version(history, engine, rules=rules, plan=plan, **policy),
            "stats": {"buys": orders["buy"], "sells": orders["sell"], "pnl": pnl,
                      "return_pct": round(pnl / capital * 100, 8), "drawdown_pct": max(row["drawdown_pct"] for row in daily),
                      "fees": sum(fill["fees"] for fill in fills), "open_positions": len(book)},
            "fills": fills, "decisions": decisions, "daily": daily}


def benchmark_return(benchmark, sessions):
    days = [row["date"] for row in benchmark]
    before = benchmark[bisect_right(days, sessions[0]) - 2]["close"]
    after = benchmark[bisect_right(days, sessions[-1]) - 1]["close"]
    return round((after / before - 1) * 100, 8)


def walk_forward(history, signals, raw, engine):
    options = history["walk_forward"]
    training, testing = options["training_sessions"], options["test_sessions"]
    sessions = history["sessions"]
    schedule, folds = {}, []
    for split in range(training, len(sessions), testing):
        train_days = sessions[split - training:split]
        test_days = sessions[split:split + testing]
        train_history = {**history, "sessions": train_days}
        training_results = {arm["id"]: arm["stats"] for arm in
                            (replay(train_history, signals, raw, top_only=choice, engine=engine)
                             for choice in (False, True))}
        # Training starts with the same cash each round and ends at the final training close.
        # Queued training orders never enter the validation account.
        winner = max(training_results, key=lambda arm: (training_results[arm]["pnl"],
                                                         -training_results[arm]["drawdown_pct"], arm == "all"))
        folds.append({"training_start": train_days[0], "training_end": train_days[-1],
                      "test_start": test_days[0], "test_end": test_days[-1], "test_sessions": len(test_days),
                      "selected": winner, "training": training_results})
        schedule.update(dict.fromkeys(test_days, winner))

    test_history = {**history, "sessions": sessions[training:]}
    selected = replay(test_history, signals, raw, top_only=False, engine=engine, schedule=schedule)
    alternatives = [replay(test_history, signals, raw, top_only=choice, engine=engine) for choice in (False, True)]
    previous_equity = history["capital"]
    cursor = 0
    for fold in folds:
        window = selected["daily"][cursor:cursor + fold["test_sessions"]]
        cursor += len(window)
        end_equity = window[-1]["equity"]
        fold.update(start_equity=previous_equity, end_equity=end_equity,
                    pnl=end_equity - previous_equity, return_pct=round((end_equity / previous_equity - 1) * 100, 8))
        previous_equity = end_equity

    return {**options, "fixed_membership_dated": bool(history.get("groups"))
            and all(group.get("as_of") and "membership" not in group for group in history["groups"]),
            "benchmark_pct": benchmark_return(history["benchmark"], test_history["sessions"]),
            "folds": folds, "selected": selected, "alternatives": alternatives}


def compare(history):
    engine = strategy_engine(history)
    raw = {symbol: {row["date"]: row for row in record["raw"]} for symbol, record in history["instruments"].items()}
    signals = build_signals(history, raw)
    snapshot_fields = {key: history[key] for key in ("start", "end", "capital", "label", "source", "names", "sessions", "coverage")}
    if history.get("groups"):
        snapshot_fields["groups"] = history["groups"]
    definition = history.get("definition")
    report = {**snapshot_fields, "input_hash": digest(history), "engine": engine,
              "rules": definition["spec"]["rules"] if definition else RULES,
              "benchmark_pct": benchmark_return(history["benchmark"], history["sessions"]),
              "signals": {day: [row for row in result["rows"] if entry_signal(row)] for day, result in signals.items()},
              "variants": [replay(history, signals, raw, top_only=choice, engine=engine) for choice in (False, True)]}
    for key in ("definition", "comparison_base"):
        if key in history:
            report[key] = history[key]
    if history.get("ranking_policy"):
        report["ranking_policy"] = history["ranking_policy"]
        report["rank_gaps"] = {day: result["rank_gaps"] for day, result in signals.items() if result.get("rank_gaps")}
    if "walk_forward" in history:
        report["walk_forward"] = walk_forward(history, signals, raw, engine)
    strategy = history.get("definition", {}).get("spec", {}).get("strategy", {"template": "breakout"})
    if strategy["template"] != "breakout":
        report["factor_catalog"] = FACTOR_CATALOG
    return report


def market_hash(history):
    keys = ("start", "end", "capital", "source", "names", "sessions", "groups", "benchmark", "instruments", "coverage")
    return digest({key: history[key] for key in keys if key in history})


def comparison_base(history, result, variant):
    definition = result.get("definition")
    if variant not in ("top", "all") or definition and variant != definition["spec"]["variant"]:
        raise ValueError("请选择原回测的有效对照规则")
    arm = next(row for row in result["variants"] if row["id"] == variant)
    spec = definition["spec"] if definition else {
        "variant": variant, "require_complete_ranking": bool(result.get("ranking_policy")) and variant == "top",
        "entry_day": "daily", "plan": DEFAULT_PLAN, "rules": result["rules"]}
    return {"run": result["id"], "name": definition["name"] if definition else "内置放量突破",
            "revision": definition["revision"] if definition else None, "spec": spec,
            "strategy_version": arm["strategy_version"], "stats": arm["stats"], "market_hash": market_hash(history)}


def study_replay(history, saved, body, *, trace_index=None):
    definition = history.get("definition", {})
    engine = strategy_engine(history)
    if (digest(history) != saved["input_hash"] or engine != saved["engine"]
            or history.get("definition") != saved.get("definition")
            or saved["rules"] != definition.get("spec", {}).get("rules", RULES)
            or history.get("ranking_policy") != saved.get("ranking_policy")):
        raise HTTPException(409, "原回测的行情快照或策略设置核验失败")
    variant = body.get("variant", definition.get("spec", {}).get("variant", "top"))
    base = comparison_base(history, saved, variant)
    spec = base["spec"]
    config = experiment_config(body, spec, "walk_forward" in history)
    rows = scenarios(config, complete_ranking=bool(history.get("ranking_policy")))
    if trace_index is not None and not 0 <= trace_index < len(rows):
        raise HTTPException(404, "找不到检验情景")
    # Validate combined fee schedules before replaying any of the requested changes.
    parameters = [scenario_rules(spec, change) for change in rows]
    original = saved["variants"]
    if config["period"] == "validation":
        walk = history["walk_forward"]
        if walk["version"] != WALK_FORWARD_VERSION:
            raise HTTPException(409, "原回测的滚动验证版本与当前引擎不同")
        history = {**history, "sessions": history["sessions"][walk["training_sessions"]:]}
        original = saved["walk_forward"]["alternatives"]
    original_arm = next(row for row in original if row["id"] == variant)
    raw = {symbol: {row["date"]: row for row in record["raw"]} for symbol, record in history["instruments"].items()}
    signals = build_signals(history, raw)
    sessions = history["sessions"]
    report = {"version": SENSITIVITY_VERSION, "run": saved["id"], "config": config,
              "input_hash": saved["input_hash"], "market_hash": base["market_hash"],
              "strategy_version": original_arm["strategy_version"], "baseline": original_levels(spec),
              "start": sessions[0], "end": sessions[-1], "sessions": len(sessions), "capital": history["capital"],
              "benchmark_pct": benchmark_return(history["benchmark"], sessions), "scenarios": []}
    trace = None
    for index, (change, (rules, plan)) in enumerate(zip(rows, parameters)):
        if trace_index is not None and index not in (0, trace_index):
            continue
        outcome = {"index": index, "change": change}
        scenario = history
        if "complete_ranking" in change:
            scenario = dict(history)
            if change["complete_ranking"]:
                scenario["ranking_policy"] = COMPLETE_RANKING
            else:
                scenario.pop("ranking_policy", None)
        ranked = signals if scenario is history and plan == spec["plan"] else build_signals(scenario, raw, plan=plan)
        gaps = None
        if config.get("compare_coverage") and scenario.get("ranking_policy") == COMPLETE_RANKING:
            gaps = {day: item["rank_gaps"] for day, item in ranked.items() if item.get("rank_gaps")}
            outcome.update(incomplete_rank_days=len(gaps), rank_gaps_hash=digest(gaps))
        try:
            arm = replay(scenario, ranked, raw, top_only=variant == "top", engine=engine, rules=rules, plan=plan)
        except MissingEquityEvent as exc:
            if not index:
                raise HTTPException(409, "原规则复跑与保存结果不一致") from exc
            outcome["unavailable"] = str(exc)
        else:
            if not index and arm != original_arm:
                raise HTTPException(409, "原规则复跑与保存结果不一致")
            outcome.update(stats=arm["stats"], result_hash=digest(arm),
                           **attribute(arm, raw, history["capital"]))
            if index == trace_index:
                trace = {key: arm[key] for key in ("strategy_version", "fills", "decisions")}
                if gaps is not None:
                    trace["rank_gaps"] = gaps
        report["scenarios"].append(outcome)
    return report, trace


class PortfolioRuns:
    def __init__(self, db):
        self.db = db
        self.definitions = StrategyDefinitions(db)
        db.execute("""CREATE TABLE IF NOT EXISTS portfolio_runs (
            id TEXT PRIMARY KEY, client TEXT NOT NULL, account TEXT NOT NULL, created TEXT NOT NULL,
            label TEXT NOT NULL, start TEXT NOT NULL, end TEXT NOT NULL, input BLOB NOT NULL, result BLOB NOT NULL
        )""")
        if "strategy_label" not in {row[1] for row in db.execute("PRAGMA table_info(portfolio_runs)")}:
            db.execute("ALTER TABLE portfolio_runs ADD COLUMN strategy_label TEXT")
        db.execute("CREATE INDEX IF NOT EXISTS portfolio_runs_owner ON portfolio_runs(client, account, created)")
        db.execute("""CREATE TABLE IF NOT EXISTS portfolio_sensitivity (
            run TEXT NOT NULL REFERENCES portfolio_runs(id) ON DELETE CASCADE,
            id TEXT NOT NULL, created TEXT NOT NULL, config TEXT NOT NULL, result BLOB NOT NULL,
            PRIMARY KEY (run, id))""")
        db.commit()

    def save(self, client, account, history, result):
        record = {**result, "id": str(uuid4()), "created": datetime.now(CN).isoformat()}
        definition = history.get("definition")
        strategy_label = f"{definition['name']} · V{definition['revision']}" if definition else None
        with self.db:
            self.db.execute("INSERT INTO portfolio_runs(id,client,account,created,label,start,end,input,result,strategy_label) "
                            "VALUES (?,?,?,?,?,?,?,?,?,?)",
                            (record["id"], client, account, record["created"], history["label"], history["start"],
                             history["end"], compress(encoded(history), mtime=0), compress(encoded(record), mtime=0), strategy_label))
        return record

    def list(self, client, account):
        return [dict(row) for row in self.db.execute("SELECT id, created, label, start, end, strategy_label FROM portfolio_runs "
                                                    "WHERE client=? AND account=? ORDER BY created DESC LIMIT 50",
                                                    (client, account))]

    def get(self, client, account, run_id):
        row = self.db.execute("SELECT input, result FROM portfolio_runs WHERE client=? AND account=? AND id=?",
                              (client, account, run_id)).fetchone()
        if row is None:
            raise HTTPException(404, "找不到回测记录")
        return row

    def delete_account(self, client, account):
        self.db.execute("DELETE FROM portfolio_sensitivity WHERE run IN "
                        "(SELECT id FROM portfolio_runs WHERE client=? AND account=?)", (client, account))
        self.db.execute("DELETE FROM portfolio_runs WHERE client=? AND account=?", (client, account))
        delete_definitions(self.db, client, account)

    def require_run(self, client, account, run_id):
        if not self.db.execute("SELECT 1 FROM portfolio_runs WHERE client=? AND account=? AND id=?",
                               (client, account, run_id)).fetchone():
            raise HTTPException(404, "找不到回测记录")

    def study(self, client, account, run_id, study_id):
        row = self.db.execute("SELECT s.id, s.created, s.result FROM portfolio_sensitivity s "
                              "JOIN portfolio_runs p ON p.id=s.run WHERE p.client=? AND p.account=? AND p.id=? AND s.id=?",
                              (client, account, run_id, study_id)).fetchone()
        if row is None:
            raise HTTPException(404, "找不到这次检验")
        return {**json.loads(decompress(row["result"])), "id": row["id"], "created": row["created"]}

    def save_study(self, client, account, report):
        study_id = digest({key: report[key] for key in ("version", "run", "config", "input_hash")})
        with self.db:
            self.db.execute("INSERT INTO portfolio_sensitivity(run,id,created,config,result) "
                            "SELECT id, ?, ?, ?, ? FROM portfolio_runs WHERE client=? AND account=? AND id=? "
                            "ON CONFLICT(run,id) DO NOTHING",
                            (study_id, datetime.now(CN).isoformat(), encoded(report["config"]).decode(),
                             compress(encoded(report), mtime=0), client, account, report["run"]))
            saved = self.study(client, account, report["run"], study_id)
            if {k: v for k, v in saved.items() if k not in ("id", "created")} != report:
                raise HTTPException(409, "相同设置已归档，当前重算结果与原检验不同")
        return saved


def account_runs(request, account):
    """Deprecated compatibility shim; prefer account_context(request, account, "组合回测")."""
    ctx = account_context(request, account, "组合回测")
    return request.app.state.portfolio_runs, ctx.client


@router.get("", response_model=list[PortfolioRunSummaryResponse])
def list_runs(request: Request, account: str):
    ctx = account_context(request, account, "组合回测")
    store, client = request.app.state.portfolio_runs, ctx.client
    return store.list(client, account)


@router.get("/definitions", response_model=DefinitionsCatalogResponse)
def list_definitions(request: Request, account: str):
    ctx = account_context(request, account, "组合回测")
    store, client = request.app.state.portfolio_runs, ctx.client
    return {"defaults": strategy_spec({}), "versions": store.definitions.list(client, account),
            "templates": strategy_catalog(), "factor_catalog": FACTOR_CATALOG}


@router.post("/definitions", response_model=StrategyDefinitionResponse)
async def publish_definition(request: Request, account: str):
    ctx = account_context(request, account, "组合回测")
    store, client = request.app.state.portfolio_runs, ctx.client
    body = await body_for(request, "策略版本")
    try:
        return store.definitions.publish(client, account, body, symbols_for)
    except (ValueError, OverflowError) as exc:
        raise HTTPException(422, str(exc)) from exc


@router.post("", response_model=PortfolioRunDetailResponse)
async def create_run(request: Request, account: str):
    ctx = account_context(request, account, "组合回测")
    store, client = request.app.state.portfolio_runs, ctx.client
    body = await body_for(request, "历史行情与回测设置", max_bytes=8 * 1024 * 1024)
    state = request.app.state

    def _prepare():
        catalog = getattr(state, "catalog_sync", None)
        db = store.db
        resolved_names = {}
        if body.get("symbols") and isinstance(body["symbols"], list):
            body["symbols"], resolved_names = resolve_tokens(db, body["symbols"])
        if isinstance(body.get("groups"), list):
            for group in body["groups"]:
                if isinstance(group, dict) and "catalog_board" not in group and group.get("symbols"):
                    group["symbols"], group_names = resolve_tokens(db, group["symbols"])
                    resolved_names.update(group_names)
        definition = store.definitions.get(client, account, body["definition"]) if "definition" in body else None
        spec, records = backtest_input(body, state.station_history.calendar, datetime.now(CN),
                                       catalog.store if catalog else None, definition=definition)
        catalog_names = names_for_symbols(db, list(spec["names"]))
        spec["names"] = {s: resolved_names.get(s) or catalog_names.get(s) or n for s, n in spec["names"].items()}
        return spec, records, definition

    try:
        spec, records, definition = await run_in_threadpool(_prepare)
        if records is None:
            records = await fill_warehouse_gaps(state.warehouse, state.market_research, spec)
        history = freeze_history(spec, records)
        result = await run_in_threadpool(compare, history)
    except (ValueError, OverflowError) as exc:
        raise HTTPException(422, str(exc)) from exc
    local_client(request, account, "组合回测")
    if definition is not None:
        await run_in_threadpool(store.definitions.get, client, account, body["definition"])
    saved = await run_in_threadpool(store.save, client, account, history, result)
    return attach_performance(history, saved)


@router.post("/{run_id}/compare-version", response_model=PortfolioRunDetailResponse)
async def compare_version(request: Request, account: str, run_id: str):
    ctx = account_context(request, account, "组合回测")
    store, client = request.app.state.portfolio_runs, ctx.client
    body = await body_for(request, "快照版本对比")
    row = store.get(client, account, run_id)
    history = json.loads(decompress(row["input"]))
    previous = json.loads(decompress(row["result"]))
    try:
        definition = store.definitions.get(client, account, body.get("definition"))
        check_risk_groups(definition, history.get("groups", []))
        base = comparison_base(history, previous, body.get("baseline_variant"))
        history.update(definition=definition, comparison_base=base)
        history.pop("ranking_policy", None)
        if definition["spec"]["require_complete_ranking"]:
            history["ranking_policy"] = COMPLETE_RANKING
        result = await run_in_threadpool(compare, history)
    except (ValueError, OverflowError) as exc:
        raise HTTPException(422, str(exc)) from exc
    local_client(request, account, "组合回测")
    # Account removal also deletes the source run, including for anonymous local workspaces.
    store.get(client, account, run_id)
    return attach_performance(history, store.save(client, account, history, result))


@router.get("/{run_id}", response_model=PortfolioRunDetailResponse)
def get_run(request: Request, account: str, run_id: str):
    ctx = account_context(request, account, "组合回测")
    store, client = request.app.state.portfolio_runs, ctx.client
    row = store.get(client, account, run_id)
    history = json.loads(decompress(row["input"]))
    result = json.loads(decompress(row["result"]))
    return attach_performance(history, result)


@router.get("/{run_id}/sensitivity", response_model=list[SensitivitySummaryResponse])
def list_studies(request: Request, account: str, run_id: str):
    ctx = account_context(request, account, "组合回测")
    store, client = request.app.state.portfolio_runs, ctx.client
    store.require_run(client, account, run_id)
    rows = store.db.execute("SELECT id, created, config FROM portfolio_sensitivity WHERE run=? ORDER BY created DESC",
                            (run_id,))
    return [{"id": row["id"], "created": row["created"], "config": json.loads(row["config"])} for row in rows]


async def run_study(request, account, run_id, body, *, trace_index=None):
    ctx = account_context(request, account, "组合回测")
    store, client = request.app.state.portfolio_runs, ctx.client
    row = store.get(client, account, run_id)

    def compute():
        saved = json.loads(decompress(row["result"]))
        if saved["id"] != run_id:
            raise HTTPException(409, "回测归档与所选记录不一致")
        return study_replay(json.loads(decompress(row["input"])), saved, body, trace_index=trace_index)

    try:
        result = await run_in_threadpool(compute)
    except (ValueError, OverflowError) as exc:
        raise HTTPException(422, str(exc)) from exc
    local_client(request, account, "组合回测")
    store.require_run(client, account, run_id)
    return result


@router.post("/{run_id}/sensitivity", response_model=SensitivityArchivedResponse)
async def create_study(request: Request, account: str, run_id: str):
    body = await body_for(request, "参数与成本检验")
    report, _ = await run_study(request, account, run_id, body)
    ctx = account_context(request, account, "组合回测")
    store, client = request.app.state.portfolio_runs, ctx.client
    return store.save_study(client, account, report)


@router.get("/{run_id}/sensitivity/{study_id}", response_model=SensitivityArchivedResponse)
async def get_study(request: Request, account: str, run_id: str, study_id: str):
    def _fw_sync_route_body():
        ctx = account_context(request, account, "组合回测")
        store, client = request.app.state.portfolio_runs, ctx.client
        return store.study(client, account, run_id, study_id)
    return await run_in_threadpool(_fw_sync_route_body)


@router.post("/{run_id}/sensitivity/{study_id}/verify", response_model=SensitivityVerifyResponse)
async def verify_study(request: Request, account: str, run_id: str, study_id: str):
    archived = await get_study(request, account, run_id, study_id)
    if archived["version"] != SENSITIVITY_VERSION:
        raise HTTPException(409, "检验版本已更新，可继续查看归档结果")
    report, _ = await run_study(request, account, run_id, archived["config"])
    return {"verified": report == {k: v for k, v in archived.items() if k not in ("id", "created")},
            "input_hash": report["input_hash"]}


@router.post("/{run_id}/sensitivity/{study_id}/trace/{index}", response_model=SensitivityTraceResponse)
async def study_trace(request: Request, account: str, run_id: str, study_id: str, index: int):
    archived = await get_study(request, account, run_id, study_id)
    if archived["version"] != SENSITIVITY_VERSION:
        raise HTTPException(409, "检验版本已更新，可继续查看归档结果")
    report, trace = await run_study(request, account, run_id, archived["config"], trace_index=index)
    saved_rows = {row["index"]: row for row in archived["scenarios"]}
    if any(row != saved_rows.get(row["index"]) for row in report["scenarios"]):
        raise HTTPException(409, "逐笔复跑结果与检验归档不同")
    if trace is None:
        raise HTTPException(422, report["scenarios"][-1]["unavailable"])
    return trace


@router.post("/{run_id}/verify", response_model=SensitivityVerifyResponse)
async def verify_run(request: Request, account: str, run_id: str):
    ctx = account_context(request, account, "组合回测")
    store, client = request.app.state.portfolio_runs, ctx.client
    row = await run_in_threadpool(store.get, client, account, run_id)
    previous = json.loads(decompress(row["result"]))
    if previous["engine"] not in (SINGLE_SAMPLE_ENGINE, GROUPED_ENGINE, HISTORICAL_GROUP_ENGINE):
        raise HTTPException(409, "原记录的策略版本与当前引擎不同，可继续查看原始结果")
    if previous.get("walk_forward", {}).get("version", WALK_FORWARD_VERSION) != WALK_FORWARD_VERSION:
        raise HTTPException(409, "原记录的滚动验证版本与当前引擎不同，可继续查看原始结果")
    previous.pop("id")
    previous.pop("created")
    frozen = json.loads(decompress(row["input"]))
    replayed = await run_in_threadpool(compare, frozen)
    verified = replayed == previous
    if base := frozen.get("comparison_base"):
        parent = await run_in_threadpool(store.get, client, account, base["run"])
        original = comparison_base(json.loads(decompress(parent["input"])), json.loads(decompress(parent["result"])),
                                   base["spec"]["variant"])
        verified = verified and original == base and base["market_hash"] == market_hash(frozen)
    return {"verified": verified, "input_hash": replayed["input_hash"]}
