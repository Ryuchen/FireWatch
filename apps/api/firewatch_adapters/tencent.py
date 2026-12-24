"""Tencent Finance adapter: batch quotes for A-share stocks/ETFs/indices, international futures and board rankings."""

import re
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from firewatch_adapters.ports import MarketDataAdapter
from firewatch_sources import QUOTE_URL, parse_tencent, tencent_code

RANK_URL = "https://proxy.finance.qq.com/cgi/cgi-bin/rank/pt/getRank"
RANK_HEADERS = {"Referer": "https://stockapp.finance.qq.com/mstats/", "User-Agent": "Mozilla/5.0 FireWatch/1.0"}
HF_FIELD_RE = re.compile(r'v_(hf_[A-Za-z0-9]+)="([^"]*)"')
CN_TZ = ZoneInfo("Asia/Shanghai")


def _to_float(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


class TencentAdapter(MarketDataAdapter):
    id = "tencent"
    name = "腾讯财经"
    rate_limit = 6.0
    burst = 12
    default_timeout = 8.0
    asset_classes = frozenset({"equity", "index", "etf", "futures", "commodity"})
    capabilities = frozenset({"quotes", "board_rank"})

    async def fetch_quotes(self, ctx, refs):
        out = {}
        stock_refs = [r for r in refs if r.asset_class in ("equity", "index", "etf")]
        hf_refs = [r for r in refs if (r.asset_class == "futures" and r.meta.get("tencent"))
                   or (r.asset_class == "commodity" and r.meta.get("tencent_hf"))]
        if stock_refs:
            codes = sorted({c for c in (tencent_code(r.symbol) for r in stock_refs) if c})
            wanted = list(dict.fromkeys(r.symbol for r in stock_refs))
            for start in range(0, len(codes), 50):
                raw = await ctx.runtime.get_text(ctx.client, QUOTE_URL + ",".join(codes[start:start + 50]),
                                                 encoding="gb18030", adapter=self, timeout=self.default_timeout)
                out.update(parse_tencent(raw, wanted))
        if hf_refs:
            code_to_refs = {}
            for ref in hf_refs:
                code = ref.meta.get("tencent") if ref.asset_class == "futures" else ref.meta.get("tencent_hf")
                if code:
                    code_to_refs.setdefault(code, []).append(ref)
            codes = sorted(code_to_refs)
            for start in range(0, len(codes), 30):
                raw = await ctx.runtime.get_text(ctx.client, QUOTE_URL + ",".join(codes[start:start + 30]),
                                                 encoding="gb18030", adapter=self, timeout=self.default_timeout)
                for code, payload in HF_FIELD_RE.findall(raw):
                    targets = code_to_refs.get(code)
                    fields = payload.split(",")
                    if not targets or len(fields) < 14:
                        continue
                    price = _to_float(fields[0])
                    if not price or price <= 0:
                        continue
                    prev_settle = _to_float(fields[7])
                    change_pct = _to_float(fields[1])
                    if change_pct is None and prev_settle:
                        change_pct = (price - prev_settle) / prev_settle * 100
                    as_of = None
                    try:
                        as_of = datetime.strptime(f"{fields[12]} {fields[6]}", "%Y-%m-%d %H:%M:%S") \
                            .replace(tzinfo=CN_TZ).astimezone(timezone.utc).isoformat()
                    except ValueError:
                        pass
                    for ref in targets:
                        quote = {
                            "symbol": ref.symbol, "name": fields[13] or ref.name,
                            "price": price, "previous_close": prev_settle, "prev_settle": prev_settle,
                            "change_pct": change_pct, "change_basis": "prev_settle",
                            "volume": None, "turnover_amount": None,
                            "currency": "USD", "quote_currency": "USD",
                            "open": _to_float(fields[8]), "high": _to_float(fields[4]), "low": _to_float(fields[5]),
                            "bid": _to_float(fields[2]), "ask": _to_float(fields[3]),
                            "source": "tencent", "as_of": as_of,
                        }
                        if ref.unit_label:
                            quote["unit_label"] = ref.unit_label
                        out[ref.symbol] = quote
        for ref in stock_refs:
            quote = out.get(ref.symbol)
            if quote is None:
                continue
            quote["asset_class"] = ref.asset_class
            quote["change_basis"] = "prev_close"
            if ref.unit_label and not quote.get("unit_label"):
                quote["unit_label"] = ref.unit_label
        return out

    async def fetch_board_rank(self, ctx, kind="hy", direction="down", limit=40):
        board_type = {"hy": "hy", "gn": "gn", "hy2": "hy2"}.get(kind)
        if board_type is None:
            raise ValueError(f"Unsupported Tencent board kind: {kind}")
        payload = await ctx.runtime.get_json(ctx.client, RANK_URL, adapter=self, timeout=self.default_timeout,
                                             headers=RANK_HEADERS, params={
                                                 "board_type": board_type, "sort_type": "priceRatio",
                                                 "direct": "up" if direction == "asc" else "down",
                                                 "offset": 0, "count": 100})
        rank_list = (payload.get("data") or {}).get("rank_list")
        if payload.get("code") != 0 or not isinstance(rank_list, list):
            raise ValueError("Malformed Tencent rank payload")
        rows = []
        for item in rank_list:
            zgb_parts = str(item.get("zgb") or "").split("/")
            up_count = member_count = None
            if len(zgb_parts) == 2:
                up_count, member_count = _to_float(zgb_parts[0]), _to_float(zgb_parts[1])
            turnover = _to_float(item.get("turnover"))
            main_inflow = _to_float(item.get("zljlr"))
            lead = item.get("lzg") or {}
            lead_info = None
            if isinstance(lead, dict) and lead.get("code"):
                lead_info = {"symbol": lead["code"], "name": lead.get("name"),
                             "price": _to_float(lead.get("zxj")), "change_pct": _to_float(lead.get("zdf"))}
            rows.append({
                "board_id": item.get("code"), "source_board_id": item.get("code"), "name": item.get("name"),
                "price": _to_float(item.get("zxj")), "change_pct": _to_float(item.get("zdf")),
                "pct_5d": _to_float(item.get("zdf_d5")), "pct_20d": _to_float(item.get("zdf_d20")),
                "up_count": up_count, "member_count": member_count,
                "turnover_amount": turnover * 10000 if turnover is not None else None,
                "main_inflow": main_inflow * 10000 if main_inflow is not None else None,
                "turnover_pct": _to_float(item.get("hsl")), "lead": lead_info, "source": "tencent",
            })
        reverse = direction != "asc"
        rows.sort(key=lambda r: (r["change_pct"] is None,
                                 -(r["change_pct"] or 0) if reverse else (r["change_pct"] or 0)))
        return rows[:limit]
