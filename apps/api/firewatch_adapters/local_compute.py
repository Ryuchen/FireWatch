"""Local catalog compute fallback adapter: equal-weight board stats, price-limit pools and ETF lists."""

from datetime import datetime
from decimal import Decimal, ROUND_HALF_UP
from zoneinfo import ZoneInfo

from firewatch_adapters.eastmoney import classify_etf_category
from firewatch_adapters.ports import MarketDataAdapter, UnsupportedCapability
from firewatch_catalog import cn_directory_rows

SEED_ETFS = [
    ("sh510300", "沪深300ETF"), ("sh510500", "中证500ETF"), ("sh512100", "中证1000ETF"),
    ("sh510050", "上证50ETF"), ("sh588000", "科创50ETF"), ("sz159915", "创业板ETF"),
    ("sh510310", "沪深300ETF易方达"), ("sz159949", "创业板50ETF"), ("sz159338", "中证A500ETF"),
    ("sh512480", "半导体ETF"), ("sz159995", "芯片ETF"), ("sh512000", "券商ETF"),
    ("sh512800", "银行ETF"), ("sz159928", "消费ETF"), ("sh512690", "酒ETF"),
    ("sh512170", "医疗ETF"), ("sh512010", "医药ETF"), ("sh512660", "军工ETF"),
    ("sh515790", "光伏ETF"), ("sh515030", "新能源车ETF"), ("sh512400", "有色金属ETF"),
    ("sh515220", "煤炭ETF"), ("sh515210", "钢铁ETF"), ("sz159611", "电力ETF"),
    ("sh512720", "计算机ETF"), ("sh512980", "传媒ETF"), ("sh515050", "5G通信ETF"), ("sz159869", "游戏ETF"),
    ("sz159920", "恒生ETF"), ("sh513130", "恒生科技ETF"), ("sh513100", "纳指ETF"),
    ("sh513500", "标普500ETF"), ("sz159941", "纳指ETF广发"), ("sh513050", "中概互联网ETF"),
    ("sh513330", "恒生互联网ETF"), ("sh513880", "日经225ETF"), ("sh513080", "法国CAC40ETF"),
    ("sh518880", "黄金ETF"), ("sz159934", "黄金ETF易方达"), ("sh518800", "黄金基金ETF"),
    ("sz159985", "豆粕ETF"), ("sz159930", "能源ETF"),
    ("sh511010", "国债ETF"), ("sh511260", "十年国债ETF"), ("sh511380", "可转债ETF"), ("sh511220", "城投债ETF"),
    ("sh511880", "银华日利ETF"), ("sh511990", "华宝添益ETF"), ("sz159001", "货币ETF"),
]
POOL_RANK_URL = "https://proxy.finance.qq.com/cgi/cgi-bin/rank/hs/getBoardRankList"
POOL_RANK_HEADERS = {"Referer": "https://stockapp.finance.qq.com/mstats/", "User-Agent": "Mozilla/5.0 FireWatch/1.0"}


CN_TZ = ZoneInfo("Asia/Shanghai")
MAX_SYMBOLS = 3000


def limit_prices(symbol, name, pre_close):
    """Exchange price-limit pair (up, down) rounded to cents: bj 30%, sh68/sz30 20%, ST 5%, else 10%."""
    base = Decimal(str(pre_close))
    if symbol.startswith("bj"):
        pct = Decimal("0.30")
    elif symbol.startswith(("sh68", "sz30")):
        pct = Decimal("0.20")
    elif "ST" in str(name).upper():
        pct = Decimal("0.05")
    else:
        pct = Decimal("0.10")
    up = (base * (1 + pct)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    down = (base * (1 - pct)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    return float(up), float(down)


def _to_float(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


class LocalComputeAdapter(MarketDataAdapter):
    id = "local_compute"
    name = "本地目录计算兜底"
    rate_limit = 10.0
    burst = 20
    default_timeout = 25.0
    asset_classes = frozenset({"equity", "etf"})
    capabilities = frozenset({"board_rank", "limit_pool", "asset_list"})

    async def fetch_board_rank(self, ctx, kind="hy", direction="down", limit=40):
        if kind not in ("hy", "hy2", "gn"):
            raise ValueError(f"Unsupported local board kind: {kind}")
        boards = ctx.catalog_store.active_boards(kind, limit=80)
        if not boards:
            raise ValueError("No active local boards available")
        members_by_board = {}
        symbols = set()
        for board in boards:
            _, total, rows = ctx.catalog_store.board_members_page(board["id"], 0, 80)
            if not rows:
                continue
            members_by_board[board["id"]] = (board, rows, total)
            symbols.update(row["symbol"] for row in rows)
        if not symbols:
            raise ValueError("No local board members available")
        envelope = await ctx.facade.quote_dataset(ctx.client, sorted(symbols)[:MAX_SYMBOLS], asset_class="equity")
        quotes = envelope.data or {}
        if not quotes:
            raise ValueError("No quotes available for local board compute")
        results = []
        for board_id, (board, rows, total) in members_by_board.items():
            member_quotes = [quotes.get(row["symbol"]) for row in rows]
            pcts = [q["change_pct"] for q in member_quotes
                    if isinstance(q, dict) and isinstance(q.get("change_pct"), (int, float))]
            if not pcts:
                continue
            amounts = [q.get("turnover_amount") for q in member_quotes if isinstance(q, dict)]
            valid_amounts = [a for a in amounts if isinstance(a, (int, float))]
            lead = max((q for q in member_quotes if isinstance(q, dict)
                        and isinstance(q.get("change_pct"), (int, float))),
                       key=lambda q: q["change_pct"], default=None)
            results.append({
                "board_id": board_id, "canonical_board_id": board_id, "name": board["name"],
                "change_pct": sum(pcts) / len(pcts), "up_count": sum(1 for p in pcts if p > 0),
                "member_count": len(pcts), "catalog_member_count": total,
                "turnover_amount": sum(valid_amounts) if valid_amounts else None, "main_inflow": None,
                "pct_5d": None, "pct_20d": None, "turnover_pct": None,
                "lead": ({"symbol": lead["symbol"], "name": lead.get("name"), "price": lead.get("price"),
                          "change_pct": lead.get("change_pct")} if lead else None),
                "basis": "sampled_equal_weight" if total > len(rows) else "equal_weight",
                "source": "local_compute",
            })
        reverse = direction != "asc"
        results.sort(key=lambda r: (r["change_pct"] is None,
                                    -(r["change_pct"] or 0) if reverse else (r["change_pct"] or 0)))
        return results[:limit]

    async def _limit_pool_from_rank(self, ctx, kind):
        """Compute limit-up/down list from top/bottom 5 pages (1000 stocks) of Tencent rank."""
        items = []
        try:
            for offset in range(0, 1000, 200):
                payload = await ctx.runtime.get_json(
                    ctx.client, POOL_RANK_URL, adapter=self, timeout=8, attempts=1,
                    headers=POOL_RANK_HEADERS,
                    params={"board_code": "aStock", "sort_type": "priceRatio",
                            "direct": "down" if kind == "zt" else "up",
                            "offset": offset, "count": 200, "_appver": "11.17.0"})
                data = (payload or {}).get("data") or {}
                page = data.get("rank_list") or []
                items.extend(page)
                if len(page) < 200:
                    break
        except Exception:
            return None
        rows = []
        for item in items:
            code = str(item.get("code") or "")
            if not (code.startswith(("sh", "sz", "bj")) and len(code) == 8):
                continue
            name = str(item.get("name") or code)
            try:
                price = float(item.get("zxj"))
                zd = float(item.get("zd"))
            except (TypeError, ValueError):
                continue
            if price <= 0:
                continue
            pre_close = round(price - zd, 2)
            if pre_close <= 0:
                continue
            up, down = limit_prices(code, name, pre_close)
            if (kind == "zt" and round(price, 2) == up) or (kind == "dt" and round(price, 2) == down):
                pct = (price - pre_close) / pre_close * 100
                turnover = _to_float(item.get("turnover"))
                rows.append({
                    "symbol": code, "name": name, "price": price, "percent": pct,
                    "streak": None, "turnover_amount": turnover * 10000 if turnover is not None else None,
                    "first_limit_time": None, "final_limit_time": None, "industry": "",
                    "provider": "tencent-rank",
                })
        rows.sort(key=lambda r: (-(r["percent"] or 0), r["symbol"]))
        return rows

    async def fetch_limit_pool(self, ctx, kind, cutoff=None):
        if kind not in ("zt", "dt"):
            raise ValueError("limit pool kind must be zt or dt")
        rows = await self._limit_pool_from_rank(ctx, kind)
        if rows is not None:
            return {"date": datetime.now(CN_TZ).strftime("%Y-%m-%d"), "count": len(rows), "rows": rows,
                    "kind": kind, "basis": "price-limit-derived", "source": "local_compute"}
        directory = cn_directory_rows(ctx.catalog_store.db)[:MAX_SYMBOLS]
        quotes = await ctx.facade.quotes(ctx.client, [row["symbol"] for row in directory])
        if not quotes:
            raise ValueError("No quotes available for local limit pool")
        rows = []
        for item in directory:
            quote = quotes.get(item["symbol"])
            pre_close = quote.get("previous_close") if isinstance(quote, dict) else None
            price = quote.get("price") if isinstance(quote, dict) else None
            if not isinstance(pre_close, (int, float)) or pre_close <= 0 or not isinstance(price, (int, float)):
                continue
            up, down = limit_prices(item["symbol"], item["name"], pre_close)
            if (kind == "zt" and round(price, 2) == up) or (kind == "dt" and round(price, 2) == down):
                rows.append({
                    "symbol": item["symbol"], "name": item["name"], "price": price,
                    "percent": quote.get("change_pct"), "change_pct": quote.get("change_pct"), "streak": None,
                    "turnover_amount": quote.get("turnover_amount"),
                    "first_limit_time": None, "final_limit_time": None, "industry": "",
                    "provider": quote.get("source"),
                })
        rows.sort(key=lambda r: -(r["percent"] or 0))
        return {"date": datetime.now(CN_TZ).strftime("%Y-%m-%d"), "count": len(rows), "rows": rows,
                "kind": kind, "basis": "price-limit-derived", "source": "local_compute"}

    async def fetch_asset_list(self, ctx, asset_class, category="all", market="CN", sort="", offset=0, limit=50):
        if asset_class != "etf":
            raise UnsupportedCapability(self.id, "asset_list")
        local_rows = ctx.catalog_store.local_etf_securities(limit=1500)
        by_symbol = {s["symbol"]: s for s in local_rows}
        for sym, name in SEED_ETFS:
            by_symbol.setdefault(sym, {"symbol": sym, "name": name})
        securities = sorted(by_symbol.values(), key=lambda s: s["symbol"])
        if not securities:
            raise ValueError("No local ETF securities available")
        envelope = await ctx.facade.quote_dataset(ctx.client, [s["symbol"] for s in securities], asset_class="etf")
        quotes = envelope.data or {}
        rows = []
        for item in securities:
            quote = quotes.get(item["symbol"])
            if not isinstance(quote, dict):
                continue
            category_key, category_label = classify_etf_category(item["name"])
            rows.append({
                "symbol": item["symbol"], "name": item["name"], "category": category_key,
                "category_label": category_label, "price": quote.get("price"),
                "change_pct": quote.get("change_pct"), "change_amount": None,
                "volume": quote.get("volume"), "turnover_amount": quote.get("turnover_amount"),
                "turnover_pct": quote.get("turnover_pct"),
                "high": quote.get("high"), "low": quote.get("low"), "open": quote.get("open"),
                "previous_close": quote.get("previous_close"), "main_inflow": None,
                "currency": quote.get("currency") or "CNY", "asset_class": "etf",
                "source": quote.get("source") or "local_compute", "as_of": quote.get("as_of"),
                "instrument": item["symbol"],
            })
        if category != "all":
            rows = [r for r in rows if r["category"] == category]
        sort_key = sort.lstrip("-") or "change_pct"
        descending = not sort.startswith("-")
        rows.sort(key=lambda r: (r.get(sort_key) is None,
                                 -(r.get(sort_key) or 0) if descending else (r.get(sort_key) or 0)))
        return {"rows": rows[offset:offset + limit], "total": len(rows)}
