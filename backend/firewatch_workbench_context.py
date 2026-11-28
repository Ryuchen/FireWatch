"""Bounded page snapshots attached explicitly to a research request."""

from firewatch_sources import normalize

LABELS = {
    "station": ("市场观测台", "Market watchtower"),
    "watchlist": ("股票池", "Stock pool"),
    "portfolio": ("股票组合", "Portfolio"),
    "catalog": ("市场目录", "Market catalog"),
    "stock": ("个股详情", "Stock detail"),
    "report": ("研究空间", "Research space"),
    "mind": ("选股脑图", "Research map"),
    "paper": ("模拟盘", "Paper ledger"),
}


def page_context(value, symbols):
    if value is None:
        return None
    if not isinstance(value, dict) or value.keys() != {"kind", "title", "text", "symbols"}:
        raise ValueError("Invalid page snapshot")
    kind, title, text, attached = (value[key] for key in ("kind", "title", "text", "symbols"))
    if (not isinstance(kind, str) or kind not in LABELS or not isinstance(title, str) or not 1 <= len(title.strip()) <= 120
            or not isinstance(text, str) or len(text) > 3000 or not isinstance(attached, list) or len(attached) > 6):
        raise ValueError("Invalid page snapshot scope")
    normalized = [normalize(symbol) for symbol in attached]
    if normalized != [normalize(symbol) for symbol in symbols] or len(set(normalized)) != len(normalized):
        raise ValueError("Snapshot symbols do not match the research scope")
    if not normalized and (kind not in {"report", "mind"} or not text.strip()):
        raise ValueError("Snapshot needs selected material")
    return {"kind": kind, "title": title.strip(), "text": text.strip(), "symbols": normalized}


def page_report(context, locale):
    zh = locale == "zh"
    label = LABELS[context["kind"]][0 if zh else 1]
    scope = "、".join(context["symbols"]) if context["symbols"] else ("仅附带材料" if zh else "Attached material only")
    lines = [f"## {'页面研究范围' if zh else 'Attached page scope'}", f"{label} · {context['title']} · {scope}"]
    if context["text"]:
        excerpt = " ".join(context["text"].split())[:240]
        lines += [("材料摘要 · " if zh else "Material excerpt · ") + excerpt,
                  "本地规则保留材料摘录和行情核对，模型可进一步解读正文。"
                  if zh else "Local rules record the excerpt and check available quotes. A configured model can interpret the text."]
    return "\n\n".join(lines) + "\n\n"
