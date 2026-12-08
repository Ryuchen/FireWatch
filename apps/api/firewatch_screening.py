"""Firewatcher stock-screening workflow and offline evidence adapter."""

from datetime import date, datetime, time
from math import isfinite
import re

from firewatch_analytics import CN, aggregate_flows, analyze_intraday, daily_breakout, limit_streak
from firewatch_fundamentals import fundamental_records, fundamental_report, parse_contracts, parse_financials
from firewatch_plan import DEFAULT_PLAN, DEPTHS, SELECTIONS, assess, criteria_labels
from firewatch_sources import cnkey, normalize
from firewatch_universe import scope, shortlist

SCREENING_ID = "firewatcher-stock-screening"
DATASET_MAX_BYTES = 32 * 1024 * 1024
PERIODS = ("15", "30", "60")

WORKFLOWS = (
    {"name": "板块与自选股横评", "detail": "比较同日多周期趋势、前高、量比与相对强弱。",
     "prompt": "筛选当前范围的 A 股，横评 15、30、60 分钟共振、放量突破和相对强弱，逐只列出复核位。",
     "evidence": "腾讯财经或研究 JSON", "depth": "standard"},
    {"name": "筑底与放量突破", "detail": "核对低点、收盘接受度与回踩失守条件。",
     "prompt": "检查当前范围的筑底、放量突破与回踩，区分盘中触及和收盘确认，列出失效价位。",
     "evidence": "腾讯财经或研究 JSON", "depth": "standard"},
    {"name": "金叉持有复盘", "detail": "检查近 15 日真实金叉、趋势退出与未结束样本。",
     "prompt": "复盘近 15 个交易日 15、30、60 分钟的金叉持有，分别列出穿越组合、严格多头的退出样本与数据缺口。",
     "evidence": "分钟 K 线 · 交易日历可随文件提供", "depth": "deep"},
    {"name": "连板与跨年龙头", "detail": "核验涨停收盘日期、连板覆盖与突破后的表现。",
     "prompt": "复盘当前范围的近 15 个交易日连板和跨年龙头线索，区分已核验的最长连板与窗口内的涨停次数，核对突破与回踩。",
     "evidence": "涨停价与交易日历由研究 JSON 提供", "depth": "standard"},
    {"name": "分单资金复核", "detail": "按 15、30、60 分钟展示超大单与大单合计净额。",
     "prompt": "复核当前范围 15、30、60 分钟分单资金流，列出同日净额、区间结束时间、金额单位和覆盖缺口。",
     "evidence": "分单序列与金额单位由研究 JSON 提供", "depth": "standard"},
    {"name": "业绩、估值与合同", "detail": "横评扣非利润、现金流、PE 与合同披露阶段。",
     "prompt": "横评当前范围的业绩、估值和合同，核对扣非利润、现金流、PE 与合同披露阶段，并列出证据来源。",
     "evidence": "财报、市值与合同来源由研究 JSON 提供", "depth": "standard"},
)


def benchmark_excess(rows, benchmark):
    prices = {row["date"]: float(row["close"]) for row in rows}
    index = {row["date"]: float(row["close"]) for row in benchmark}
    common = sorted(prices.keys() & index.keys())
    if not common or common[-1] != max(prices):
        return {}
    last = common[-1]
    if not all(isfinite(v) and v > 0 for v in (prices[last], index[last])):
        return {}
    return {
        str(n): (prices[last] / prices[common[-n - 1]] - index[last] / index[common[-n - 1]]) * 100
        for n in (5, 20) if len(common) > n and all(
            isfinite(v) and v > 0 for v in (prices[common[-n - 1]], index[common[-n - 1]]))
    }


def confirmed_daily(rows, cutoff):
    today = cutoff.date().isoformat()
    return sorted((row for row in rows
                   if date.fromisoformat(row["date"]) < cutoff.date()
                   or (row["date"] == today and cutoff.time() >= time(15))),
                  key=lambda row: row["date"])


def daily_structure(rows):
    return [{key: float(row[key]) if key != "date" else row[key]
             for key in ("date", "low", "high", "close")} for row in rows[-3:]]


def breakout_evidence(rows):
    result = daily_breakout(rows)
    result["recent_cases"] = result.pop("history")[-3:]
    return result


def boards_in_window(rows, trading_dates):
    if not rows and not trading_dates:
        return None
    dates = sorted(set(trading_dates if trading_dates is not None else (row["date"] for row in rows)))[-15:]
    by_date = {row["date"]: row for row in rows}
    counted, unrestricted, missing = [], [], []
    longest, current = 0, 0
    for day in dates:
        row = by_date.get(day)
        if row is None or row.get("close") is None or (row.get("limit_up") is None and not row.get("no_price_limit")):
            missing.append(day)
        elif row.get("no_price_limit"):
            unrestricted.append(day)
        elif limit_streak([row], [day])["verified_consecutive_boards"]:
            counted.append(day)
            current += 1
            longest = max(longest, current)
            continue
        current = 0
    return {"date": dates[-1] if dates else None, "dates": dates, "boards": counted,
            "no_limit": unrestricted, "missing": missing, "calendar": trading_dates is not None,
            "longest": longest if len(missing) < len(dates) else None}


def stock_dataset(doc, question, *, plan=DEFAULT_PLAN, intraday_study=True):
    cutoff = datetime.fromisoformat(doc["as_of"])
    if cutoff.utcoffset() is None:
        raise ValueError("as_of 须包含时区偏移，例如 +08:00")
    cutoff = cutoff.astimezone(CN)
    instruments = doc["instruments"]
    if not isinstance(instruments, dict) or not instruments:
        raise ValueError("instruments 须为按 A 股代码组织的非空对象")
    if len(instruments) > 8000:
        raise ValueError("文件最多包含 8000 个标的")
    for symbol, data in instruments.items():
        if not re.fullmatch(r"(sh|sz|bj)\d{6}", symbol) or normalize(symbol) != symbol or not isinstance(data, dict):
            raise ValueError(f"无效 A 股代码或数据结构 · {symbol}")
    symbols, tag = scope(question, list(instruments), normalize, "zh", limit=8000)
    if not any(symbol in instruments for symbol in symbols):
        raise ValueError("数据文件中没有问题指定的标的")
    benchmark = confirmed_daily(doc.get("benchmark_daily", []), cutoff)
    tag = {"自选池（非全市场）": "导入文件样本"}.get(tag, f"{tag} · 导入文件")
    rows = []
    for symbol in symbols:
        if symbol not in instruments:
            rows.append({"symbol": symbol, "absent_from_dataset": True})
            continue
        data = instruments[symbol]
        ev = {"symbol": symbol, "daily_adjustment": data.get("daily_adjustment"),
              "minute_adjustment": data.get("m15_adjustment")}
        daily = confirmed_daily(data.get("daily", []), cutoff)
        if daily:
            ev.update(daily_date=daily[-1]["date"], daily_last_close=float(daily[-1]["close"]),
                      history_start=daily[0]["date"], latest_daily_structure=daily_structure(daily),
                      breakout=breakout_evidence(daily), excess_return_vs_399107=benchmark_excess(daily, benchmark))
        if benchmark:
            ev["benchmark_as_of"] = benchmark[-1]["date"]
        calendar = data.get("trading_dates")
        if calendar is not None:
            calendar = [row["date"] for row in confirmed_daily([{"date": day} for day in calendar], cutoff)]
        if plan["depth"] != "light" and "m15" in data:
            ev["intraday"] = analyze_intraday(data["m15"], cutoff, study=intraday_study, trading_dates=calendar)
        if "limit_rows" in data:
            limits = confirmed_daily(data["limit_rows"], cutoff)
            ev["limit_streak"] = limit_streak(limits, calendar)
            ev["board_window"] = boards_in_window(limits, calendar)
        if plan["depth"] != "light" and "minute_flow" in data:
            cumulative = data.get("cumulative_flow", True)
            if not isinstance(cumulative, bool):
                raise ValueError("cumulative_flow 须为布尔值")
            ev["flow"] = aggregate_flows(data["minute_flow"], cutoff, cumulative)
            ev["flow_unit"] = data.get("flow_unit")
        if data.get("fundamentals") is not None:
            ev["financials"] = parse_financials(data["fundamentals"], cutoff)
        if "contracts" in data:
            ev["contracts"] = parse_contracts(data["contracts"], cutoff)
        rows.append(ev)
    return rows, cutoff, source_text(doc.get("source")), len(instruments), tag


def source_text(source):
    if isinstance(source, str):
        return source.strip()[:350]
    if isinstance(source, dict):
        return " · ".join(str(source[key])[:140] for key in ("name", "url", "retrieved_at") if source.get(key))
    return ""


def _number(number, suffix="", *, signed=False):
    if not isinstance(number, (int, float)):
        return "—"
    return f"{number:{'+' if signed else ''}.2f}{suffix}"


def _percent(number):
    return _number(number * 100 if number is not None else None, "%", signed=True)


def _trend_label(info):
    state = info.get("strict_multihead")
    return {True: "严格多头", False: "未达严格多头", None: "资料不足"}[state]


def _name(ev):
    symbol = ev["symbol"]
    name = (ev.get("quote") or {}).get("name")
    return f"{name}（{symbol}）" if name and name != symbol else symbol


def _technical_lines(ev, latest_day, cutoff, *, depth="standard"):
    lines = []
    breakout = ev.get("breakout") or {}
    daily = breakout.get("latest") or {}
    intraday = ev.get("intraday") or {}
    intervals = intraday.get("intervals") or {}
    if ev.get("daily_date"):
        basis = {"qfq": "前复权", "raw": "不复权"}.get(ev.get("daily_adjustment"), "复权口径未注明")
        lines.append(f"日线 {ev['daily_date']} · {basis} · 收盘 {_number(ev.get('daily_last_close', daily.get('close')))}"
                     f" / 前 20 日最高 {_number(daily.get('prior_high'))} / 量比 {_number(daily.get('relative_volume'), ' 倍')}")
    for period in PERIODS if depth != "light" else ():
        info = intervals.get(period) or {}
        last = info.get("last_bar") or {}
        if not last.get("time"):
            lines.append(f"{period} 分钟 · 未取得已完成 K 线")
            continue
        stamp = last["time"]
        label = _trend_label(info)
        if latest_day and stamp[:10] != latest_day:
            label += "，日期与排名日不同"
        averages = " ".join(f"{key} {_number(value)}" for key, value in (info.get("ma") or {}).items())
        crosses = info.get("golden_crosses")
        crossing = "金叉 " + "、".join(crosses) if crosses else "无新金叉" if crosses == [] else "金叉资料不足"
        end = stamp[:16].replace("T", " ")
        missing = f" · 缺失应有结束时间 {info['candidate_end'][:16]}" if info.get("status") == "missing_latest_interval" else ""
        lines.append(f"{period} 分钟 · {end} · {label} · 收盘 {_number(last.get('close'))}"
                     f" · {crossing}" + (f" · {averages}" if averages else "") + missing)
    if intraday.get("consensus"):
        lines.append(f"同日共振 · {intervals['15']['last_bar']['time'][:10]} · 严格多头 3/3")
    excess = (ev.get("excess_return_vs_399107") or {}).get("5")
    lines.append("近 5 个共有交易时点的相对深证 A 指（399107）表现 " + _number(excess, " 个百分点", signed=True))
    snap = ev.get("quote") or {}
    if snap.get("stale"):
        lines.append(f"报价为历史快照 · {snap.get('as_of', '时间未取得')}")
    clock = intraday.get("same_clock")
    if clock:
        high = breakout.get("next_session_high")
        lines.append(f"盘中截至 {clock['time'][11:16]} · 同时点量比 {_number(clock.get('relative_volume'), ' 倍')}"
                     f" · {clock['sample_count']} 个可比历史时点 · 已观测最高 {_number(clock['observed_high'])}"
                     f" · 前 20 个已收盘日最高 {_number(high)}")
        if high is not None:
            if ev.get("minute_adjustment") and ev.get("minute_adjustment") == ev.get("daily_adjustment"):
                lines.append("盘中触及前高，仍待收盘核验。" if clock["observed_high"] >= high
                             else "截至上述已完成分钟 K 线尚未触及前高。")
            else:
                lines.append("分钟与日线的价格口径待核对，盘中触及状态未知。")
    elif depth != "light" and time(9, 30) <= cutoff.time() < time(15) and cutoff.weekday() < 5:
        lines.append("当前缺少完整的同时点分钟样本。")
    high = daily.get("prior_high")
    if high is not None:
        lines.append(f"复核位 {_number(high)} · 后续收盘站上且量比达到 1.50 倍可确认"
                     if not daily.get("close_breakout")
                     else f"复核位 {_number(high)} · 后续收盘回到该位或以下会削弱突破形态")
    return lines


def _followup_lines(ev, question, *, depth="standard"):
    lines = []
    if re.search(r"筑底|higher low|retest|回踩|跨年|龙头", question, re.I):
        structure = ev.get("latest_daily_structure") or []
        if structure:
            lines.append("最近已收盘低点 / 高点 / 收盘 · " + " | ".join(
                f"{bar['date']} {_number(bar['low'])}/{_number(bar['high'])}/{_number(bar['close'])}"
                for bar in structure))
            if len(structure) >= 2:
                a, b = structure[-2:]
                low = "抬高" if b["low"] > a["low"] else "下移" if b["low"] < a["low"] else "持平"
                lines.append(f"最近两根完整日线的低点{low} · {_number(a['low'])} → {_number(b['low'])}")
        lines.append("筑底观察以低位维持、低点抬高或收复阻力为依据。放量回踩失守时降级观察。")
    if re.search(r"连板|涨停|跨年|龙头|limit.up", question, re.I) or ev.get("board_window"):
        window = ev.get("board_window")
        streak = ev.get("limit_streak") or {}
        if window:
            streak_boards = streak.get('verified_consecutive_boards')
            lines.append(f"涨停收盘 · 已核验 {len(window['boards'])} 板"
                         f" / 覆盖 {len(window['dates']) - len(window['missing'])}/{len(window['dates'])} 日"
                         f" · 窗口内已核验最长 {window['longest'] if window['longest'] is not None else '未知'} 板"
                         f" · 连续后缀 {streak_boards if streak_boards is not None else '未知'} 板")
            lines.append("核验日期 · " + ("、".join(window["boards"]) or "无")
                         + " · 无涨跌幅限制 " + str(len(window["no_limit"])) + " 日")
            if not window["calendar"]:
                lines.append("按供应方返回的日期计算，交易日历待核验。")
            elif window["missing"]:
                lines.append("缺失未计数 · " + "、".join(window["missing"]))
        else:
            lines.append("连板未知 · 需要不复权收盘、官方当日涨停价和预期交易日。")
        if re.search(r"跨年|龙头", question):
            lines.append("历史横评需用可核验的突破日或首板日对齐，并观察回撤、承接、板块广度与催化。")
    if re.search(r"分单|资金|flow", question, re.I) or ev.get("flow"):
        buckets = (ev.get("flow") or {}).get("intervals") or {}
        unit = ev.get("flow_unit")
        if not buckets:
            lines.append("分单资金流未知 · 需要同交易日、带单位的供应方分单序列。")
        else:
            last_flow_day = max((bucket["end"][:10] for values in buckets.values() for bucket in values), default="")
            for period in PERIODS:
                last = next((bucket for bucket in reversed(buckets.get(period, []))
                             if bucket["end"][:10] == last_flow_day), None)
                amount = (last.get("net") or {}).get("main") if last else None
                lines.append(f"{period} 分钟分单净额 · {last['end'][:16] if last else '—'}"
                             f" · {_number(amount, signed=True)} {unit or '单位未注明'}")
            lines.append("主力代理为超大单加大单，按源站分单口径解释。")
    if depth != "light" and (depth == "deep" or re.search(r"回测|持有|15.{0,3}(日|交易日)|crossover", question, re.I)):
        calendar = (ev.get("intraday") or {}).get("calendar_supplied")
        lines.append("金叉观察窗口 · " + ("按提供日历的最近 15 个交易日" if calendar else "近 15 个有分钟数据日期，日历完整性待核验"))
        lines.append("严格多头首次成立的收盘记为起点，首次已完成 K 线失去严格排列记为趋势退出。缺口及未结束样本单列。")
        intervals = (ev.get("intraday") or {}).get("intervals") or {}
        if not intervals:
            lines.append("金叉持有复盘 · 分钟线资料不足")
        for period, interval in intervals.items():
            study = interval.get("crossover_study")
            if not study or not study["comparable_bars"]:
                lines.append(f"{period} 分钟 · 有效热身或已完成 K 线不足")
                continue
            crosses = " ".join(f"{pair}×{count}" for pair, count in study["crosses"].items())
            opened = sum(row["reason"] == "open" for row in study["censored"])
            lines.append(f"{period} 分钟 · {len(study['dates'])} 日 · 可判定 {study['comparable_bars']} 根 · {crosses}"
                         f" · 已退出 {len(study['episodes'])} / 未结束 {opened} / 缺口截尾 {len(study['censored']) - opened}")
            for event in study["episodes"][-3:]:
                lines.append(f"  {event['start'][:16]} → {event['end'][:16]} · {event['bars']} 根 / 覆盖 {event['sessions']} 日"
                             f" · 收盘变化 {_percent(event['close_return'])} / 最大有利 {_percent(event['mfe'])}"
                             f" / 最大不利 {_percent(event['mae'])}")
    if depth == "deep" or re.search(r"回测|复盘|历史|跨年|龙头|breakout history", question, re.I):
        stats = (ev.get("breakout") or {}).get("historical_summary") or {}
        if stats.get("count"):
            lines.append(f"日线历史 N={stats['count']} · 后续第 3 个可用收盘变化中位数 {_percent(stats.get('median_return_3d'))}"
                         f" · 期间最低价相对变化中位数 {_percent(stats.get('median_min_low_3d'))}"
                         f" · 3 日均守住突破位比例 {_percent(stats.get('hold_rate_3d')).lstrip('+')}")
            if re.search(r"跨年|龙头|历史", question):
                for case in (ev.get("breakout") or {}).get("recent_cases", []):
                    lines.append(f"  {case['date']} 放量首突破 · 后续第 3 个可用收盘 {_percent(case['return_3d'])}"
                                 f" · 期间最低 {_percent(case['min_low_3d'])}")
        else:
            lines.append("日线历史 · 暂无满足放量首突破且具有三个可用后续收盘的样本。")
    return lines


def screening_snapshot(evidence, tag, cutoff, *, provider="tencent", plan=DEFAULT_PLAN):
    mainland = [ev for ev in evidence if cnkey(ev["symbol"])]
    rankings = shortlist(sorted(mainland, key=lambda ev: ev["symbol"]))
    latest_day = max((ev["daily_date"] for ev in mainland if ev.get("daily_date")), default=None)
    by_symbol = {ev["symbol"]: ev for ev in evidence}
    eligible = {row[-1] for row in rankings}

    def row(ev):
        daily = (ev.get("breakout") or {}).get("latest") or {}
        return {"symbol": ev["symbol"], "name": (ev.get("quote") or {}).get("name"),
                "date": ev.get("daily_date"), "close": ev.get("daily_last_close", daily.get("close")),
                "prior_high": daily.get("prior_high"), "rvol": daily.get("relative_volume"),
                "excess_5": (ev.get("excess_return_vs_399107") or {}).get("5"),
                "adjustment": ev.get("daily_adjustment")}

    counts = {"pass": 0, "fail": 0, "unknown": 0}
    criteria = plan["criteria"]

    def evaluated(candidate):
        if criteria:
            match, reasons = assess(candidate, criteria)
            counts[match] += 1
            candidate.update(match=match, match_reasons=reasons)
        return candidate

    ranked = []
    for index, (confirmed, crossed, bulls, _, _, symbol) in enumerate(rankings, 1):
        ev = by_symbol[symbol]
        intervals = (ev.get("intraday") or {}).get("intervals") or {}
        comparable = sum(info.get("strict_multihead") is not None
                         and ((info.get("last_bar") or {}).get("time") or "")[:10] == latest_day
                         for info in intervals.values())
        state = "confirmed" if confirmed else "breakout" if crossed else "watch"
        ranked.append(evaluated({**row(ev), "rank": index, "state": state, "bullish": bulls, "comparable": comparable}))
    excluded = []
    for ev in (item for item in evidence if item["symbol"] not in eligible):
        reason = ("导入文件缺少该标的" if ev.get("absent_from_dataset")
                  else "当前流程适用于 A 股" if not cnkey(ev["symbol"])
                  else "未取得已完成日线" if not ev.get("daily_date")
                  else "日线与排名日错位" if ev["daily_date"] != latest_day
                  else "此前交易日或量比资料不足")
        excluded.append(evaluated({**row(ev), "state": "excluded", "reason": reason}))
    if criteria:
        ranked.sort(key=lambda item: item["match"] != "pass")
    return {"kind": "screening", "version": 1, "provider": provider, "scope": tag,
            "as_of": cutoff.isoformat(timespec="seconds"), "trading_date": latest_day,
            "total": len(evidence), "eligible": len(eligible), "confirmed": sum(rank[0] for rank in rankings),
            "plan": plan, "selection": counts if criteria else None, "rows": ranked[:100] + excluded[:100]}


def screening_report(evidence, tag, question, cutoff, *, file_source=None, universe_size=None, snapshot=None):
    result = snapshot if snapshot is not None else screening_snapshot(evidence, tag, cutoff)
    depth = result["plan"]["depth"]
    criteria = result["plan"]["criteria"]
    selection = result["selection"]
    latest_day = result["trading_date"]
    by_symbol = {ev["symbol"]: ev for ev in evidence}
    mainland = [ev for ev in evidence if cnkey(ev["symbol"])]
    ranked = [row for row in result["rows"] if row["state"] != "excluded"]
    excluded = [row for row in result["rows"] if row["state"] == "excluded"]
    scanned = sum(not ev.get("absent_from_dataset") for ev in evidence)
    supplied_fundamentals = any(row.get("financials") or row.get("contracts") for row in mainland)
    wants_fundamentals = re.search(
        r"业绩|合同|估值|财务|财报|股东|订单|基本面|应收|现金流|回款|valuation|earnings|fundamental", question, re.I
    )
    fundamentals = fundamental_report(mainland, _name) if supplied_fundamentals or wants_fundamentals else []
    lines = ["【吹哨人 A 股选股】",
             f"范围 · {tag} · {len(evidence)} 只标的",
             f"Asia/Shanghai · 截至 {result['as_of']} · 最近可核验日线 {latest_day or '未知'}",
             f"同日可比较 {result['eligible']} 只 · 排除 {result['total'] - result['eligible']} 只",
             "研究深度 · " + DEPTHS[depth]]
    if selection:
        lines.append("筛选条件 · " + " · ".join(criteria_labels(criteria)))
        lines.append(" · ".join(f"{label} {selection[key]} 只" for key, label in SELECTIONS.items()))
    shortlist_rows = [row for row in ranked if not selection or row["match"] == "pass"][:3]
    if shortlist_rows:
        leaders = "、".join(_name(by_symbol[row["symbol"]]) for row in shortlist_rows)
        lines.append(f"候选前 {len(shortlist_rows)} · {leaders}" if selection else f"排名前 {len(shortlist_rows)} · {leaders}")
    if universe_size is not None:
        lines.append(f"文件覆盖 {scanned}/{len(evidence)} 只 · 文件共 {universe_size} 只 · " + (file_source or "数据出处未注明"))
    else:
        lines.append("腾讯财经 · 自选或板块样本 · 交易日历完整性未独立核验")
    lines.append("")
    if supplied_fundamentals and not ranked:
        lines.extend([*fundamentals, ""])
    for row in ranked[:25]:
        ev = by_symbol[row["symbol"]]
        state = {"confirmed": "确认放量收盘突破", "breakout": "收盘突破待量能确认", "watch": "观察候选"}[row["state"]]
        count = row["comparable"]
        alignment = f"排名日严格多头 {row['bullish']}/{count} 个可判定" if count else "排名日分钟证据不足"
        lines.append(f"{row['rank']}. {_name(ev)} · {state}" + (f" · {alignment}" if depth != "light" else ""))
        if selection:
            lines.append("条件 · " + SELECTIONS[row["match"]] + (" · " + "、".join(row["match_reasons"]) if row["match_reasons"] else ""))
        lines.extend([*_technical_lines(ev, latest_day, cutoff, depth=depth),
                      *_followup_lines(ev, question, depth=depth), ""])
    if result["eligible"] > 25:
        lines.append(f"以上逐项展示 25 只，其余 {result['eligible'] - 25} 只已纳入排序。")
    for row in excluded[:20]:
        ev = by_symbol[row["symbol"]]
        lines.append(f"排除 {_name(ev)} · {row['reason']}")
        if len(evidence) <= 20 and cnkey(ev["symbol"]) and not ev.get("absent_from_dataset"):
            lines.extend(_technical_lines(ev, latest_day, cutoff, depth=depth))
            lines.extend(_followup_lines(ev, question, depth=depth))
    excluded_count = result["total"] - result["eligible"]
    if excluded_count > 20:
        lines.append(f"其余 {excluded_count - 20} 只排除标的未逐项显示。")
    if fundamentals and (ranked or not supplied_fundamentals):
        lines.extend(["", *fundamentals])
    lines.extend(["", "复核口径",
                  "• 日线收盘严格高于此前 20 个交易日最高价，且成交量达到此前 20 日均量 1.50 倍，才确认放量突破。",
                  "• 排序依次使用放量收盘突破、收盘突破、同日严格多头周期数、近 5 期相对深证 A 指表现和量比。",
                  "• 严格多头要求收盘 > MA5 > MA10 > MA20 > MA30。金叉按已完成 K 线之间的实际穿越计算。"])
    return "\n".join(lines) + "\n"


def dataset_records(rows, snapshot):
    records = []
    by_symbol = {row["symbol"]: row for row in rows}
    for candidate in snapshot["rows"][:25]:
        row = by_symbol[candidate["symbol"]]
        minute = ((row.get("intraday") or {}).get("intervals") or {}).get("15") or {}
        flow = ((row.get("flow") or {}).get("intervals") or {}).values()
        latest_flow = max((bucket["end"] for buckets in flow for bucket in buckets if bucket["net"]), default=None)
        for name, stamp in (
            ("daily", row.get("daily_date")),
            ("intraday", (minute.get("last_bar") or {}).get("time")),
            ("limits", (row.get("board_window") or {}).get("date")),
            ("flow", latest_flow),
        ):
            if stamp:
                records.append({"symbol": row["symbol"], "channel": name, "provider": "dataset",
                                "date": stamp, "status": "available", "stale": False})
    if stamp := max((row["benchmark_as_of"] for row in rows if row.get("benchmark_as_of")), default=None):
        records.append({"symbol": "sz399107", "channel": "benchmark", "provider": "dataset",
                        "date": stamp, "status": "available", "stale": False})
    document_rows = [row for row in rows if row.get("financials") or row.get("contracts")]
    for row in document_rows[:25]:
        records.extend(fundamental_records(row))
    return records
