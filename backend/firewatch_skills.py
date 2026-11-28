"""Reusable FireWatch research workflows backed by deterministic market evidence."""

import re
from dataclasses import dataclass, replace
from typing import Callable

from firewatch_screening import SCREENING_ID, WORKFLOWS, screening_report
from firewatch_sources import cnkey
from firewatch_universe import shortlist

CHANNELS = {"quotes": "报价快照", "daily": "日 K 线", "intraday": "A 股分钟 K 线"}


def value(number, suffix="", signed=False):
    return f"{number:{'+' if signed else ''}.2f}{suffix}" if isinstance(number, (int, float)) else "—"


def instrument(row):
    name = (row.get("quote") or {}).get("name")
    return f"{name}（{row['symbol']}）" if name and name != row["symbol"] else row["symbol"]


def trend(evidence):
    lines = []
    for row in evidence:
        lines.append(instrument(row))
        if not cnkey(row["symbol"]):
            lines.append("当前分钟技术指标覆盖 A 股。")
            continue
        intra = row.get("intraday") or {}
        intervals = intra.get("intervals") or {}
        bars = [item.get("last_bar") or {} for item in intervals.values()]
        if not any(bars):
            lines.append("未取得可验证的已完成分钟 K 线。")
            continue
        dates = {bar["time"][:10] for bar in bars if bar.get("time")}
        consensus = intra.get("consensus")
        if consensus is True and len(dates) == 1:
            lines.append("15、30、60 分钟同时满足严格多头排列。")
        elif consensus is False and len(dates) == 1:
            lines.append("三个周期尚未同时满足严格多头排列。")
        else:
            lines.append("周期数据不足或交易日未对齐，暂无法判断共振。")
        for period in ("15", "30", "60"):
            info = intervals.get(period) or {}
            bar = info.get("last_bar") or {}
            state = {True: "严格多头", False: "未达严格多头", None: "资料不足"}[info.get("strict_multihead")]
            ma = " / ".join(f"{key} {value(number)}" for key, number in (info.get("ma") or {}).items())
            crosses = "、".join(info.get("golden_crosses") or [])
            lines.append(f"{period} 分钟 · {state} · {bar.get('time', '时间未取得')} · 收盘 {value(bar.get('close'))}"
                         + (f" · {ma}" if ma else "") + (f" · 金叉 {crosses}" if crosses else ""))
        lines.append("")
    return lines, ["以同一交易日已完成的 K 线为准，严格多头要求收盘 > MA5 > MA10 > MA20 > MA30。"]


def breakout_line(row):
    latest = (row.get("breakout") or {}).get("latest") or {}
    if not latest:
        return f"{instrument(row)} · 日线样本不足，无法计算前高与量比。"
    if latest.get("volume_confirmed"):
        state = "放量收盘突破"
    elif latest.get("close_breakout"):
        state = "收盘突破，量比未达阈值" if latest.get("relative_volume") is not None else "收盘突破，量比不可用"
    else:
        state = "收盘未突破"
    return (f"{instrument(row)} · {row.get('daily_date') or '日期未取得'} · {state}\n"
            f"收盘 {value(latest.get('close'))} / 前 20 日最高 {value(latest.get('prior_high'))}"
            f" / 量比 {value(latest.get('relative_volume'), ' 倍')}")


def breakout(evidence):
    lines = []
    for row in evidence:
        lines.append(breakout_line(row))
        latest = (row.get("breakout") or {}).get("latest") or {}
        if latest.get("close_breakout"):
            lines.append(f"复核价位 {value(latest.get('prior_high'))} · 后续收盘回到该价位或以下时，观察突破是否失守。")
        elif latest:
            lines.append("后续需观察收盘站上前高，以及成交量是否同时达到阈值。")
        lines.append("")
    return lines, ["量比为当日成交量除以此前 20 个交易日均量，放量条件为量比至少 1.50 倍。"]


def sector(evidence):
    eligible = [row for row in evidence if cnkey(row["symbol"])]
    ranked = shortlist(eligible)
    by_symbol = {row["symbol"]: row for row in evidence}
    lines = []
    if ranked:
        date = by_symbol[ranked[0][-1]]["daily_date"]
        lines.append(f"{date} · 可比较样本 {len(ranked)}/{len(evidence)}")
        for position, (confirmed, crossed, intervals, excess, volume, symbol) in enumerate(ranked, 1):
            state = "放量收盘突破" if confirmed else "收盘突破" if crossed else "收盘未突破"
            aligned = (by_symbol[symbol].get("intraday") or {}).get("intervals") or {}
            covered = sum(
                item.get("strict_multihead") is not None
                and ((item.get("last_bar") or {}).get("time") or "").startswith(date)
                for item in aligned.values()
            )
            trend = f"多头周期 {intervals}/{covered}" if covered else "分钟趋势资料不足"
            lines.append(f"{position}. {instrument(by_symbol[symbol])} · {state} · {trend}"
                         f" · 5 日相对深证 A 指 {value(excess, ' 个百分点', signed=True)} · 量比 {value(volume, ' 倍')}")
    else:
        lines.append("当前范围没有可在同一交易日比较的样本。")
    excluded = set(by_symbol) - {row[-1] for row in ranked}
    if excluded:
        lines.append("未纳入排序 · " + "、".join(instrument(row) for row in evidence if row["symbol"] in excluded))
    return lines, ["排序依次考察放量收盘突破、收盘突破、同日多头周期数、5 日相对强弱和量比。"]


def leader_review(evidence):
    lines = []
    for row in evidence:
        lines.append(breakout_line(row))
        summary = (row.get("breakout") or {}).get("historical_summary") or {}
        count = summary.get("count", 0)
        if count:
            change = summary["median_return_3d"] * 100
            lines.append(f"同口径历史事件 {count} 次 · 样本起始 {row.get('history_start', '—')}"
                         f" · T+3 收盘变化中位数 {value(change, '%', signed=True)}")
        elif row.get("daily_date"):
            lines.append("当前历史样本未取得满足条件且有完整后续 3 日收盘的事件。")
        relative = (row.get("excess_return_vs_399107") or {}).get("5")
        lines.append(f"5 日相对深证 A 指 {value(relative, ' 个百分点', signed=True)}")
        lines.append("")
    return lines, [
        "跟踪收盘站上前高、分歧后守住突破位、板块回暖后的相对强弱。",
        "连板、分单资金、合同与业绩催化需独立证据。当前通道无法核实这些项目。",
        "历史事件只描述已发生的价格变化，无法据此估计下一次成功概率。",
    ]


@dataclass(frozen=True)
class Skill:
    id: str
    name: str
    summary: str
    prompt: str
    aliases: tuple[str, ...]
    channels: tuple[str, ...]
    required: str
    run: Callable | None
    max_symbols: int = 6
    version: str = "1.0"

    def title(self):
        return {"id": self.id, "name": self.name, "version": self.version}

    def catalog_entry(self):
        return {**self.title(), "summary": self.summary, "prompt": self.prompt,
                "command": "/" + self.id, "channels": [CHANNELS[key] for key in self.channels],
                "required": CHANNELS.get(self.required, "机构研报索引"), "max_symbols": self.max_symbols, "aliases": self.aliases,
                "accepts_dataset": self.id == SCREENING_ID,
                **({"workflows": WORKFLOWS} if self.id == SCREENING_ID else {})}

    def read_sources(self, settings):
        return replace(settings, **{
            key: getattr(settings, key) and key in self.channels for key in CHANNELS
        })

    def report(self, evidence, scope, *, question="", cutoff=None, snapshot=None):
        if self.id == SCREENING_ID:
            return screening_report(evidence, scope, question, cutoff, snapshot=snapshot)
        observations, checks = self.run(evidence)
        return "\n".join([f"【{self.name}】", f"范围 · {scope} · {len(evidence)} 只标的", "",
                          *observations, "", "复核口径", *(f"• {check}" for check in checks)])


SKILLS = (
    Skill(SCREENING_ID, "吹哨人 A 股选股", "按同日证据排序，核对多周期金叉、放量突破和相对强弱。",
          "按吹哨人方法筛选所选 A 股，比较多周期趋势、量价突破与相对强弱。",
          ("screen", "选股", "a股选股"), ("quotes", "daily", "intraday"), "daily", None, 20),
    Skill("reports", "机构研报检索", "按机构或标题关键词查找官方研报并返回原文链接。",
          "列出近期收录的机构研报", ("研报",), (), "reports", None),
    Skill("trend", "多周期趋势", "核对 15、30、60 分钟的均线排列、金叉和共振。",
          "分析所选标的的 15、30、60 分钟趋势。", ("趋势", "多周期"),
          ("quotes", "intraday"), "intraday", trend),
    Skill("breakout", "量价突破", "比对前 20 个交易日高点与均量，区分收盘突破和放量确认。",
          "检查所选标的是否形成放量收盘突破。", ("突破", "量价"),
          ("quotes", "daily"), "daily", breakout),
    Skill("sector", "板块横评", "用同一交易日的量价、周期趋势和相对强弱比较板块样本。",
          "比较所选范围内的量价信号和相对强弱。", ("板块", "横评", "筛选"),
          ("quotes", "daily", "intraday"), "daily", sector, 20),
    Skill("review", "强势股复盘", "梳理突破位置、分歧后的复核条件和历史对照片段。",
          "复盘所选标的的突破与历史对照，列出下一步观察条件。", ("复盘", "龙头"),
          ("quotes", "daily"), "daily", leader_review),
)
BY_ID = {skill.id: skill for skill in SKILLS}
COMMANDS = {alias: skill for skill in SKILLS for alias in (skill.id, *skill.aliases)}
COMMAND = re.compile(r"^[/\$]([^\s]+)(?:\s+(.*))?$", re.S)


def catalog():
    return [skill.catalog_entry() for skill in SKILLS]


def resolve_skill(message, requested_id):
    if requested_id is not None and (not isinstance(requested_id, str) or requested_id not in BY_ID):
        raise ValueError("Unknown research skill")
    command = COMMAND.fullmatch(message.strip())
    if command and command[1].lower() in COMMANDS:
        skill = COMMANDS[command[1].lower()]
        return skill, (command[2] or "").strip() or skill.prompt
    return BY_ID.get(requested_id), message
