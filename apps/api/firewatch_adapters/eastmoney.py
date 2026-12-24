"""Eastmoney adapter: ulist batch quotes, domestic futures clist quotes, board rankings and ETF pools."""

import re
from datetime import datetime, timezone

from firewatch_adapters.ports import MarketDataAdapter, UnsupportedCapability
from firewatch_data import EM_FIELDS, EM_KLINE, EM_LIST, EM_REFERER, EM_UA, EM_UT, em_secid, parse_em_quotes
from firewatch_pool import POOL_DPT, POOL_REFERER, POOL_UA, POOL_URLS, POOL_UT, parse_pool

CLIST_URL = "https://push2.eastmoney.com/api/qt/clist/get"
CLIST_HOSTS = ("https://push2.eastmoney.com", "https://31.push2.eastmoney.com", "https://push2delay.eastmoney.com")
CLIST_HEADERS = {"Referer": EM_REFERER, "User-Agent": EM_UA, "Accept": "application/json"}
FUT_FS = "m:113,m:114,m:115,m:142"
FUT_FIELDS = "f12,f13,f14,f2,f3,f4,f5,f6,f15,f16,f17,f18,f108,f124"
BOARD_FS = {"hy": "m:90+t:2", "gn": "m:90+t:3"}
BOARD_FIELDS = "f12,f13,f14,f2,f3,f4,f5,f6,f15,f16,f17,f18,f62,f104,f105,f128,f136,f140"
ETF_FS = "b:MK0021"
ETF_FIELDS = "f12,f13,f14,f2,f3,f4,f5,f6,f8,f15,f16,f17,f18,f62,f124"
FUT_CACHE_TTL = 10.0
ETF_CACHE_TTL = 20.0

_MONEY_RE = re.compile(r"货币|现金|添益|日利")
_BOND_RE = re.compile(r"债|国债|信用|利率")
_COMMODITY_RE = re.compile(r"黄金|白银|商品|豆粕|原油|油气|金ETF")
_CROSS_RE = re.compile(r"恒生|纳指|标普|日经|德国|法国|沙特|东南亚|中概|港股|美股|海外|全球|中韩|亚太|纳斯达克|道指")
_BROAD_RE = re.compile(r"300|500|1000|2000|50ETF|创业板ETF|科创50|科创100|上证|深证|中证A|A500|MSCI|沪深300|国证2000")


def classify_etf_category(name: str) -> tuple[str, str]:
    """Classify an ETF by display name into (category_key, category_label), priority order per spec."""
    text = str(name or "")
    if _MONEY_RE.search(text):
        return "money", "货币理财"
    if _BOND_RE.search(text):
        return "bond", "债券固收"
    if _COMMODITY_RE.search(text):
        return "commodity", "商品与黄金"
    if _CROSS_RE.search(text):
        return "cross_border", "跨境海外"
    if _BROAD_RE.search(text):
        return "broad", "宽基指数"
    return "industry", "行业主题"


def _to_float(value):
    try:
        result = float(value)
    except (TypeError, ValueError):
        return None
    return result


def _unix_to_iso(value):
    try:
        stamp = int(value)
    except (TypeError, ValueError):
        return None
    if stamp <= 0:
        return None
    return datetime.fromtimestamp(stamp, timezone.utc).isoformat()


def _lead_symbol(code):
    code = str(code or "").strip()
    if not code.isdigit():
        return None
    if code.startswith(("4", "8")) or code.startswith("92"):
        return "bj" + code
    if code.startswith(("6", "9")):
        return "sh" + code
    return "sz" + code


class EastmoneyAdapter(MarketDataAdapter):
    id = "eastmoney"
    name = "东方财富"
    rate_limit = 3.0
    burst = 3
    default_timeout = 8.0
    asset_classes = frozenset({"equity", "index", "etf", "futures"})
    capabilities = frozenset({"quotes", "bars", "board_rank", "asset_list", "limit_pool"})

    def __init__(self):
        self._fut_cache = None
        self._fut_cache_at = 0.0
        self._etf_cache = None
        self._etf_cache_at = 0.0

    async def _clist(self, ctx, params):
        last_exc = None
        for host in CLIST_HOSTS:
            try:
                merged = {"ut": EM_UT, **params}
                return await ctx.runtime.get_json(ctx.client, host + "/api/qt/clist/get", params=merged,
                                                  headers=CLIST_HEADERS, adapter=self,
                                                  timeout=self.default_timeout, attempts=3)
            except Exception as exc:
                last_exc = exc
                continue
        raise last_exc or ValueError("All Eastmoney clist mirrors failed")

    async def _fetch_futures_rows(self, ctx):
        import time
        now = time.monotonic()
        if self._fut_cache is not None and now - self._fut_cache_at < FUT_CACHE_TTL:
            return self._fut_cache
        rows = []
        for page in range(1, 7):
            payload = await self._clist(ctx, {"pn": page, "pz": 500, "po": 1, "np": 1, "fltt": 2, "invt": 2,
                                              "fid": "f6", "fs": FUT_FS, "fields": FUT_FIELDS})
            data = payload.get("data") or {}
            diff = data.get("diff") or []
            rows.extend(diff)
            total = _to_float(data.get("total")) or 0
            if not diff or len(rows) >= total:
                break
        self._fut_cache = rows
        self._fut_cache_at = now
        return rows

    async def fetch_quotes(self, ctx, refs):
        out = {}
        stock_refs = [r for r in refs if r.asset_class in ("equity", "index", "etf")]
        if stock_refs:
            secids = [secid for secid in (em_secid(r.symbol) for r in stock_refs) if secid]
            wanted = list(dict.fromkeys(r.symbol for r in stock_refs))
            for start in range(0, len(secids), 60):
                payload = await ctx.runtime.get_json(ctx.client, EM_LIST, adapter=self, timeout=self.default_timeout,
                                                     params={"ut": EM_UT, "fltt": 2, "invt": 2,
                                                             "secids": ",".join(secids[start:start + 60]),
                                                             "fields": EM_FIELDS},
                                                     headers={"Referer": EM_REFERER, "User-Agent": EM_UA,
                                                              "Accept": "application/json"})
                for symbol, quote in parse_em_quotes(payload, wanted).items():
                    quote["asset_class"] = next(r.asset_class for r in stock_refs if r.symbol == symbol)
                    quote["change_basis"] = "prev_close"
                    out[symbol] = quote
        futures_refs = [r for r in refs if r.asset_class == "futures" and r.market == "CN"
                        and r.meta.get("em_code")]
        if futures_refs:
            rows = await self._fetch_futures_rows(ctx)
            lookup = {str(row.get("f12") or "").lower(): row for row in rows}
            for ref in futures_refs:
                row = lookup.get(str(ref.meta["em_code"]).lower())
                if row is None:
                    continue
                price = _to_float(row.get("f2"))
                change_amount = _to_float(row.get("f4"))
                previous_close = round(price - change_amount, 6) if price is not None and change_amount is not None else None
                out[ref.symbol] = {
                    "symbol": ref.symbol, "name": row.get("f14") or ref.name,
                    "price": price, "previous_close": previous_close, "prev_settle": previous_close,
                    "prev_close": _to_float(row.get("f18")),
                    "change_pct": _to_float(row.get("f3")), "change_basis": "prev_settle",
                    "volume": _to_float(row.get("f5")), "turnover_amount": _to_float(row.get("f6")),
                    "open_interest": _to_float(row.get("f108")),
                    "open": _to_float(row.get("f17")), "high": _to_float(row.get("f15")), "low": _to_float(row.get("f16")),
                    "currency": "CNY", "quote_currency": "CNY",
                    "unit_label": ref.unit_label or None,
                    "source": "eastmoney", "as_of": _unix_to_iso(row.get("f124")),
                }
        return out

    async def fetch_board_rank(self, ctx, kind="hy", direction="down", limit=40):
        fs = BOARD_FS.get(kind)
        if fs is None:
            raise ValueError(f"Unsupported Eastmoney board kind: {kind}")
        payload = await self._clist(ctx, {"pn": 1, "pz": max(20, min(limit, 100)),
                                          "po": 0 if direction == "asc" else 1, "np": 1, "fltt": 2, "invt": 2,
                                          "fid": "f3", "fs": fs, "fields": BOARD_FIELDS})
        rows = []
        for item in (payload.get("data") or {}).get("diff") or []:
            code = str(item.get("f12") or "")
            board_id = code if code.startswith("BK") else f"BK{code}"
            lead_code = _lead_symbol(item.get("f140"))
            lead = None
            if lead_code:
                lead = {"symbol": lead_code, "name": item.get("f128"), "price": None,
                        "change_pct": _to_float(item.get("f136"))}
            rows.append({
                "board_id": board_id, "source_board_id": board_id, "name": item.get("f14"),
                "change_pct": _to_float(item.get("f3")), "pct_5d": None, "pct_20d": None,
                "up_count": _to_float(item.get("f104")), "member_count": None,
                "turnover_amount": _to_float(item.get("f6")), "main_inflow": _to_float(item.get("f62")),
                "turnover_pct": None, "lead": lead, "source": "eastmoney",
            })
        reverse = direction != "asc"
        rows.sort(key=lambda r: (r["change_pct"] is None,
                                 -(r["change_pct"] or 0) if reverse else (r["change_pct"] or 0)))
        return rows[:limit]

    async def fetch_asset_list(self, ctx, asset_class, category="all", market="CN", sort="", offset=0, limit=50):
        if asset_class == "futures":
            return await self._futures_contract_list(ctx, sort, offset, limit)
        if asset_class != "etf":
            raise UnsupportedCapability(self.id, "asset_list")
        import time
        now = time.monotonic()
        sort_key = sort.lstrip("-") or "change_pct"
        descending = not sort.startswith("-") if sort else True
        fid_map = {"change_pct": "f3", "turnover_amount": "f6", "price": "f2", "main_inflow": "f62"}
        fid = fid_map.get(sort_key, "f3")
        po = 0 if not descending else 1
        if category == "all":
            needed = max(offset + limit, limit, 20)
            collected, total = [], 0
            page_size = 200
            for page in range(1, (needed // page_size) + 3):
                payload = await self._clist(ctx, {"pn": page, "pz": page_size, "po": po, "np": 1, "fltt": 2,
                                                  "invt": 2, "fid": fid, "fs": ETF_FS, "fields": ETF_FIELDS})
                data = payload.get("data") or {}
                diff = data.get("diff") or []
                collected.extend(self._etf_row(item) for item in diff)
                total = int(_to_float(data.get("total")) or len(collected))
                if not diff or len(diff) < page_size or len(collected) >= needed:
                    break
            return {"rows": collected[offset:offset + limit], "total": total}
        if self._etf_cache is None or now - self._etf_cache_at >= ETF_CACHE_TTL:
            collected = []
            seen_first = set()
            total = 0
            for page in range(1, 11):
                payload = await self._clist(ctx, {"pn": page, "pz": 200, "po": 1, "np": 1, "fltt": 2, "invt": 2,
                                                  "fid": "f3", "fs": ETF_FS, "fields": ETF_FIELDS})
                data = payload.get("data") or {}
                diff = data.get("diff") or []
                if not diff:
                    break
                first_key = str(diff[0].get("f12"))
                if first_key in seen_first and len(collected) > 0 and len(diff) < 200:
                    break
                seen_first.add(first_key)
                collected.extend(self._etf_row(item) for item in diff)
                total = int(_to_float(data.get("total")) or len(collected))
                if len(collected) >= total:
                    break
            if len(collected) < min(total or len(collected), 200):
                raise ValueError("Incomplete ETF pool page from Eastmoney")
            self._etf_cache = collected
            self._etf_cache_at = now
        rows = [r for r in self._etf_cache if r["category"] == category]
        rows.sort(key=lambda r: (r.get(sort_key) is None,
                                 -(r.get(sort_key) or 0) if descending else (r.get(sort_key) or 0)))
        return {"rows": rows[offset:offset + limit], "total": len(rows)}

    async def _futures_contract_list(self, ctx, sort, offset, limit):
        import time
        now = time.monotonic()
        cache = getattr(self, "_fut_contract_cache", None)
        cache_at = getattr(self, "_fut_contract_cache_at", 0.0)
        if cache is None or now - cache_at >= 15.0:
            collected = []
            total = None
            for page in range(1, 12):
                payload = await self._clist(ctx, {"pn": page, "pz": 200, "po": 1, "np": 1, "fltt": 2,
                                                  "invt": 2, "fid": "f6", "fs": FUT_FS, "fields": FUT_FIELDS})
                data = payload.get("data") or {}
                diff = data.get("diff") or []
                total = int(_to_float(data.get("total")) or 0)
                collected.extend(diff)
                if not diff or (total and len(collected) >= total):
                    break
            rows = []
            for item in collected:
                f12 = str(item.get("f12") or "")
                if f12.endswith("m") and not any(ch.isdigit() for ch in f12):
                    continue
                rows.append(self._futures_contract_row(item))
            self._fut_contract_cache = rows
            self._fut_contract_cache_at = now
        rows = list(self._fut_contract_cache)
        sort_key = sort.lstrip("-") or "turnover_amount"
        descending = not sort.startswith("-") if sort else True
        rows.sort(key=lambda r: (r.get(sort_key) is None,
                                 -(r.get(sort_key) or 0) if descending else (r.get(sort_key) or 0)))
        return {"rows": rows[offset:offset + limit], "total": len(rows)}

    @staticmethod
    def _futures_contract_row(item):
        from firewatch_assets import domestic_futures_ref
        code = str(item.get("f12") or "")
        try:
            ref = domestic_futures_ref(code)
            canonical = ref.symbol
            name = item.get("f14") or ref.name
            unit_label = ref.unit_label or None
            instrument = ref.instrument
        except ValueError:
            canonical = f"FUT:{code.upper()}"
            name = item.get("f14") or code
            unit_label = None
            instrument = code
        price = _to_float(item.get("f2"))
        change_amount = _to_float(item.get("f4"))
        prev_settle = round(price - change_amount, 6) if price is not None and change_amount is not None else None
        return {
            "symbol": canonical, "name": name, "price": price, "change_pct": _to_float(item.get("f3")),
            "previous_close": prev_settle, "prev_settle": prev_settle, "prev_close": _to_float(item.get("f18")),
            "change_basis": "prev_settle", "volume": _to_float(item.get("f5")),
            "turnover_amount": _to_float(item.get("f6")), "open_interest": _to_float(item.get("f108")),
            "open": _to_float(item.get("f17")), "high": _to_float(item.get("f15")), "low": _to_float(item.get("f16")),
            "unit_label": unit_label, "currency": "CNY", "quote_currency": "CNY", "asset_class": "futures",
            "source": "eastmoney", "as_of": _unix_to_iso(item.get("f124")), "instrument": instrument,
        }

    @staticmethod
    def _etf_row(item):
        market_prefix = {1: "sh", 0: "sz"}.get(item.get("f13"))
        code = str(item.get("f12") or "")
        symbol = f"{market_prefix}{code}" if market_prefix and code.isdigit() else code
        category, label = classify_etf_category(item.get("f14"))
        return {
            "symbol": symbol, "name": item.get("f14"), "category": category, "category_label": label,
            "price": _to_float(item.get("f2")), "change_pct": _to_float(item.get("f3")),
            "change_amount": _to_float(item.get("f4")), "volume": _to_float(item.get("f5")),
            "turnover_amount": _to_float(item.get("f6")), "turnover_pct": _to_float(item.get("f8")),
            "high": _to_float(item.get("f15")), "low": _to_float(item.get("f16")), "open": _to_float(item.get("f17")),
            "previous_close": _to_float(item.get("f18")), "main_inflow": _to_float(item.get("f62")),
            "currency": "CNY", "asset_class": "etf", "source": "eastmoney",
            "as_of": _unix_to_iso(item.get("f124")), "instrument": symbol,
        }

    async def fetch_bars(self, ctx, ref, period="day", adjustment="raw"):
        if ref.asset_class != "futures" or ref.market != "CN":
            raise UnsupportedCapability(self.id, "bars")
        klt_map = {"day": 101, "1d": 101, "week": 102, "month": 103, "m5": 5, "5m": 5,
                   "m15": 15, "15m": 15, "m30": 30, "30m": 30, "m60": 60, "60m": 60, "1h": 60}
        klt = klt_map.get(period)
        if klt is None:
            raise ValueError(f"Unsupported futures bar period: {period}")
        fut_rows = await self._fetch_futures_rows(ctx)
        code_key = (ref.meta.get("product", "") + "m").lower() if ref.meta.get("is_main") else ref.meta.get("em_code", "").lower()
        match = next((r for r in fut_rows if str(r.get("f12") or "").lower() == code_key), None)
        if match is None or not match.get("f13"):
            raise ValueError("Futures contract not found in Eastmoney list")
        secid = f"{match['f13']}.{match['f12']}"
        payload = await ctx.runtime.get_json(
            ctx.client, EM_KLINE, adapter=self, timeout=self.default_timeout,
            headers={"Referer": EM_REFERER, "User-Agent": EM_UA, "Accept": "application/json"},
            params={"secid": secid, "klt": klt, "fqt": 0, "beg": 0, "end": datetime.now().strftime("%Y%m%d"),
                    "limit": 3000, "fields1": "f1,f2,f3,f4,f5,f6", "fields2": "f51,f52,f53,f54,f55,f56,f57,f58"},
        )
        bars = []
        for line in ((payload.get("data") or {}).get("klines") or []):
            parts = str(line).split(",")
            if len(parts) < 6:
                continue
            try:
                opening, close, high, low = (float(parts[i]) for i in (1, 2, 3, 4))
                vol = float(parts[5])
            except ValueError:
                continue
            if min(opening, close, low, high) <= 0:
                continue
            is_day = len(parts[0]) == 10
            bars.append({"time": parts[0][:10] if is_day else parts[0][:16].replace(" ", "T"),
                         "open": opening, "high": high, "low": low, "close": close, "volume": vol})
        if not bars:
            raise ValueError("Empty Eastmoney futures klines")
        return {"rows": bars[-500:], "basis": "raw", "adjustment": "raw", "currency": "CNY",
                "source": self.id, "source_url": EM_KLINE}

    async def fetch_limit_pool(self, ctx, kind, cutoff=None):
        if kind not in POOL_URLS:
            raise ValueError(f"Unsupported limit pool kind: {kind}")
        payload = await ctx.runtime.get_json(ctx.client, POOL_URLS[kind], adapter=self, timeout=self.default_timeout,
                                             params={"ut": POOL_UT, "dpt": POOL_DPT, "Pageindex": 0, "pagesize": 80,
                                                     "sort": "percent:desc" if kind == "zt" else "fund:asc",
                                                     "first": 1, "last": 1},
                                             headers={"Referer": POOL_REFERER, "User-Agent": POOL_UA,
                                                      "Accept": "application/json"})
        if not isinstance(payload, dict) or payload.get("rc") not in (0, None) or payload.get("data") is None:
            raise ValueError(f"Eastmoney limit pool rejected: rc={payload.get('rc') if isinstance(payload, dict) else None}")
        result = parse_pool(payload, cutoff or datetime.now(timezone.utc))
        result["kind"] = kind
        result["basis"] = "provider_pool"
        return result
