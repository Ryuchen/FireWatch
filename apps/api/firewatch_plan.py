"""Explicit screening options shared by live, imported, and recurring research."""

from dataclasses import replace
from math import isfinite

DEPTHS = {"light": "轻量", "standard": "标准", "deep": "深度"}
SELECTIONS = {"pass": "满足条件", "fail": "不符条件", "unknown": "待验证"}
DEFAULT_PLAN = {"depth": "standard", "criteria": {}}
CRITERIA = ("breakout", "min_rvol", "min_excess_5", "min_bullish")


def parse_plan(raw):
    if raw is None:
        return DEFAULT_PLAN
    if not isinstance(raw, dict) or raw.keys() - {"depth", "criteria"}:
        raise ValueError("研究方案结构无效")
    depth, raw_criteria = raw.get("depth", "standard"), raw.get("criteria", {})
    if not isinstance(depth, str) or depth not in DEPTHS:
        raise ValueError("请选择有效的研究深度")
    if not isinstance(raw_criteria, dict) or raw_criteria.keys() - set(CRITERIA):
        raise ValueError("筛选条件包含未知字段")
    criteria = {}
    for key in CRITERIA:
        if key not in raw_criteria:
            continue
        value = raw_criteria[key]
        if key == "breakout":
            if value not in ("close", "confirmed"):
                raise ValueError("突破条件无效")
        elif key == "min_bullish":
            if type(value) is not int or not 1 <= value <= 3 or depth == "light":
                raise ValueError("多头周期条件需要标准或深度方案，填写 1 至 3")
        else:
            if type(value) not in (int, float) or not isfinite(value):
                raise ValueError("量比和相对表现阈值须为有效数字")
            if key == "min_rvol" and value < 0:
                raise ValueError("最低量比不能低于 0")
            value = float(value)
        criteria[key] = value
    return {"depth": depth, "criteria": criteria}


def apply_depth(sources, plan):
    return replace(sources, intraday=False) if plan["depth"] == "light" else sources


def criteria_labels(criteria):
    labels = []
    if criteria.get("breakout"):
        labels.append("须放量确认" if criteria["breakout"] == "confirmed" else "须收盘突破")
    for key, title, unit in (("min_rvol", "量比", "倍"), ("min_excess_5", "近 5 期超额", "个百分点"),
                             ("min_bullish", "严格多头", "个周期")):
        if key in criteria:
            labels.append(f"{title} ≥ {criteria[key]:g} {unit}")
    return labels


def assess(row, criteria):
    if row["state"] == "excluded":
        return "unknown", [row["reason"]]
    failed, unknown = [], []
    breakout = criteria.get("breakout")
    if breakout == "confirmed" and row["state"] != "confirmed":
        failed.append("未达放量收盘突破")
    elif breakout == "close" and row["state"] not in ("breakout", "confirmed"):
        failed.append("尚未收盘突破")
    for key, metric, title in (("min_rvol", "rvol", "量比"), ("min_excess_5", "excess_5", "近 5 期超额")):
        if key in criteria:
            if row[metric] is None:
                unknown.append(title + "资料不足")
            elif row[metric] < criteria[key]:
                failed.append(f"{title}低于 {criteria[key]:g}")
    requested = criteria.get("min_bullish")
    if requested is not None and row["bullish"] < requested:
        possible = row["bullish"] + 3 - row["comparable"]
        if possible < requested:
            failed.append(f"严格多头少于 {requested} 个周期")
        else:
            unknown.append("缺少足够分钟周期证据")
    return ("fail", failed + unknown) if failed else ("unknown", unknown) if unknown else ("pass", [])
