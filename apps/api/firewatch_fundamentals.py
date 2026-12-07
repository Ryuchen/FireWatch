"""Point-in-time financial and contract evidence supplied with research datasets."""

from collections import defaultdict
from datetime import date, datetime, time
from math import isfinite
from statistics import median
from urllib.parse import urlsplit

from firewatch_analytics import CN

FINANCIAL_FIELDS = (
    "ttm_adjusted_profit_cny", "adjusted_profit_cny", "prior_year_adjusted_profit_cny",
    "latest_quarter_adjusted_profit_cny", "operating_cash_flow_cny", "cash_capex_cny",
    "receivables_cny",
)
FLAGS = {"distorted_base": "同期基数失真", "consolidation_change": "合并范围变化",
         "non_operating_gain": "非经常性收益需复核"}
CONTRACT_STAGES = {"relationship": "合作或关联线索", "product": "具体产品或供货证据",
                   "tender": "招标", "award_candidate": "中标候选", "award": "中标",
                   "signed": "已签约", "delivery": "已交付",
                   "revenue": "已确认收入", "cash": "已回款"}


def _text(value, field, limit=240):
    if not isinstance(value, str) or not (value := " ".join(value.split())) or len(value) > limit:
        raise ValueError(f"{field} 须为 1 至 {limit} 字的文本")
    return value


def _amount(value, field, *, nonnegative=False):
    if value is None:
        return None
    if (isinstance(value, bool) or not isinstance(value, (int, float))
            or not isfinite(value) or (nonnegative and value < 0)):
        raise ValueError(f"{field} 须为{'非负' if nonnegative else '有限'}数值，单位为人民币元")
    return value


def _source(raw):
    title = _text(raw["title"], "证据标题")
    url = _text(raw["url"], "证据 URL", 900)
    parsed = urlsplit(url)
    if (parsed.scheme != "https" or not parsed.hostname or parsed.username is not None
            or parsed.password is not None or any(char.isspace() for char in url)):
        raise ValueError("证据 URL 须为无凭证的 HTTPS 地址")
    issued = datetime.fromisoformat(raw["published_at"])
    if issued.utcoffset() is None:
        raise ValueError("证据 published_at 须包含时区偏移")
    return {"title": title, "url": url, "published_at": issued.astimezone(CN)}


def parse_financials(raw, cutoff):
    filing = _source(raw["filing"])
    if filing["published_at"] > cutoff:
        return None
    period_end = date.fromisoformat(raw["period_end"])
    if period_end > filing["published_at"].date():
        raise ValueError("财报期末不得晚于财报披露日")
    snapshot = {key: _amount(raw.get(key), key, nonnegative=key in ("cash_capex_cny", "receivables_cny"))
                for key in FINANCIAL_FIELDS}
    flags = raw.get("flags", [])
    if not isinstance(flags, list) or any(flag not in FLAGS for flag in flags):
        raise ValueError("基本面 flags 包含未知口径")
    snapshot.update(period_end=period_end.isoformat(), filing=filing, flags=list(dict.fromkeys(flags)))
    cap = raw.get("market_cap")
    if cap is not None:
        day = date.fromisoformat(cap["date"])
        cap_source = _source(cap["source"])
        cap_close = datetime.combine(day, time(15), CN)
        if cap_source["published_at"] < cap_close:
            raise ValueError("市值快照来源时间早于估值日收盘")
        if cap_source["published_at"] <= cutoff:
            amount = _amount(cap["amount_cny"], "market_cap.amount_cny", nonnegative=True)
            if not amount:
                raise ValueError("市值须大于零")
            if filing["published_at"] <= cap_close:
                snapshot["market_cap"] = {"date": day.isoformat(), "amount": amount, "source": cap_source}
            else:
                snapshot["valuation_gap"] = "财报披露晚于估值日收盘"
    return snapshot


def parse_contracts(raw, cutoff):
    if not isinstance(raw, list):
        raise ValueError("contracts 须为证据列表")
    events = []
    for item in raw:
        source = _source(item["source"])
        if source["published_at"] > cutoff:
            continue
        stage = item["stage"]
        if stage not in CONTRACT_STAGES:
            raise ValueError(f"未知合同证据阶段 · {stage}")
        events.append({"stage": stage, "source": source, "subject": _text(item["subject"], "合同证据事项"),
                       "counterparty": _text(item["counterparty"], "合同对方") if item.get("counterparty") else None,
                       "amount": _amount(item.get("amount_cny"), "合同阶段金额", nonnegative=True)})
    return sorted(events, key=lambda item: item["source"]["published_at"], reverse=True)


def fundamental_records(row):
    def record(channel, source, context):
        return {"symbol": row["symbol"], "channel": channel, "provider": "dataset",
                "url": source["url"], "title": source["title"], "context": context,
                "date": source["published_at"].isoformat(timespec="seconds"),
                "status": "available", "stale": False}

    records = []
    financials = row.get("financials")
    if financials:
        records.append(record("filing", financials["filing"], "财报期末 " + financials["period_end"]))
        if cap := financials.get("market_cap"):
            records.append(record("market_cap", cap["source"], "估值日 " + cap["date"]))
    for event in (row.get("contracts") or [])[:10]:
        context = CONTRACT_STAGES[event["stage"]] + " · " + event["subject"]
        records.append(record("contract", event["source"], context))
    return records


def _money(amount):
    if amount is None:
        return "未知"
    for unit, factor in (("亿元", 100_000_000), ("万元", 10_000)):
        if abs(amount) >= factor:
            return f"{amount / factor:,.2f} {unit}"
    return f"{amount:,.2f} 元"


def _cite(source):
    return f"{source['title']} · {source['published_at'].isoformat(timespec='minutes')} · {source['url']}"


def fundamental_report(evidence, name):
    supplied = [row for row in evidence if row.get("financials") or row.get("contracts")]
    if not supplied:
        return ["基本面证据待核验",
                "按同日市值、经常性 TTM 盈利及 PE 口径横评，同时核对扣非利润同比、季度集中度、经营现金流、现金资本开支及应收账款。",
                "关系、签约、交付、收入确认和回款需分别核对。当前证据中没有可用于此处的公告或财报。"]

    lines = [f"基本面与合同证据 · 导入来源，可按原始链接复核 · 覆盖 {len(supplied)}/{len(evidence)} 只",
             "估值口径 · A 股收盘市值 ÷ 扣非归母净利润 TTM"]
    peer_groups = defaultdict(list)
    for index, row in enumerate(supplied):
        financials = row.get("financials")
        cap = financials.get("market_cap") if financials else None
        ttm = financials["ttm_adjusted_profit_cny"] if financials else None
        pe = cap["amount"] / ttm if cap and ttm and ttm > 0 else None
        if cap and ttm is not None:
            peer_groups[(cap["date"], financials["period_end"])].append((name(row), pe))
        if index >= 25:
            continue
        lines.append(name(row))
        if financials:
            now, then = financials["adjusted_profit_cny"], financials["prior_year_adjusted_profit_cny"]
            quarter = financials["latest_quarter_adjusted_profit_cny"]
            cfo, capex = financials["operating_cash_flow_cny"], financials["cash_capex_cny"]
            yoy = ("同期基数非正" if then is not None and then <= 0
                   else f"{(now / then - 1):+.2%}" if now is not None and then else "未知")
            concentration = f"{quarter / ttm:.2%}" if ttm and ttm > 0 and quarter is not None else "未知"
            pe_label = "N/M（扣非 TTM 盈利非正）" if ttm is not None and ttm <= 0 else f"{pe:.2f} 倍" if pe is not None else "未知"
            lines.append(f"财报期末 {financials['period_end']} · 扣非归母 TTM {_money(ttm)} · PE {pe_label}")
            lines.append(f"本期扣非归母净利 {_money(now)} · 同比 {yoy} · 最近单季占 TTM {concentration}")
            free_cash = cfo - capex if cfo is not None and capex is not None else None
            lines.append(f"经营现金流 {_money(cfo)} · 现金资本开支 {_money(capex)}"
                         f" · 两者差额 {_money(free_cash)} · 应收账款 {_money(financials['receivables_cny'])}")
            lines.append("财报来源 · " + _cite(financials["filing"]))
            if cap:
                lines.append(f"市值 {cap['date']} · {_money(cap['amount'])} · " + _cite(cap["source"]))
            elif financials.get("valuation_gap"):
                lines.append("估值口径待核验 · " + financials["valuation_gap"])
            if financials["flags"]:
                lines.append("财报口径提示 · " + "、".join(FLAGS[flag] for flag in financials["flags"]))
        else:
            lines.append("财报证据待核验")
        contracts = row.get("contracts", [])
        for event in contracts[:10]:
            counterparty = f" · 对方 {event['counterparty']}" if event["counterparty"] else ""
            lines.append(f"{CONTRACT_STAGES[event['stage']]} · {event['subject']}{counterparty}"
                         f" · 该阶段已披露金额 {_money(event['amount'])}")
            lines.append("阶段来源 · " + _cite(event["source"]))
        if not contracts:
            lines.append("合同阶段证据待核验")
        elif len(contracts) > 10:
            lines.append(f"其余 {len(contracts) - 10} 条阶段证据未逐项展示。")

    for (valuation_date, period), peers in sorted(peer_groups.items(), reverse=True):
        valid = [(label, pe) for label, pe in peers if pe is not None]
        if len(valid) < 2:
            continue
        middle = median(pe for _, pe in valid)
        positions = "、".join(f"{label} {pe:.2f} 倍" for label, pe in sorted(valid, key=lambda entry: entry[1])[:25])
        lines.append(f"同日同财报期估值横评 · {valuation_date} / {period} · 正盈利 {len(valid)}/{len(peers)} 只"
                     f" · 样本 PE 中位数 {middle:.2f} 倍 · {positions}")
        if len(valid) > 25:
            lines.append(f"该组另有 {len(valid) - 25} 只有效 PE 已计入样本中位数。")
    if not any(sum(pe is not None for _, pe in peers) >= 2 for peers in peer_groups.values()):
        lines.append("同口径估值横评需要至少两只有有效 PE 且估值日和财报期末相同的标的。")
    if len(supplied) > 25:
        lines.append(f"以上展示前 25 个有基本面或合同证据的标的，其余 {len(supplied) - 25} 只未逐项展示。")
    return lines
