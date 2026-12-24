"""MarketDataFacade: adapter chain orchestration, cross-source merge and graceful degradation.

No concrete adapter imports live here; adapters are registered explicitly (``register``) or
assembled by ``registry.build_default_facade``. Chain tables can be overridden in tests. Async
caches never hold asyncio locks across event loops (safe for sequential TestClient lifespans).
"""

import asyncio
import copy
from datetime import datetime, timezone
import logging
import math
import time
from typing import Any

from firewatch_assets import (
    CN_MAIN_FUTURES,
    COMMODITY_CATALOG,
    CRYPTO_CATALOG,
    INTL_FUTURES_CATALOG,
    AssetClass,
    AssetRef,
    parse_asset_ref,
)
from firewatch_adapters.ports import AllSourcesFailedError, DatasetEnvelope, MarketDataAdapter, ProviderContext
from firewatch_adapters.runtime import ProviderRuntime

logger = logging.getLogger(__name__)

DEFAULT_CHAINS: dict[tuple[str, str], tuple[str, ...]] = {
    ("quotes", "stock"): ("tencent", "sina", "eastmoney", "yahoo"),
    ("quotes", "futures_cn"): ("sina_futures", "eastmoney"),
    ("quotes", "futures_global"): ("tencent", "sina_futures", "yahoo"),
    ("quotes", "crypto"): ("binance", "yahoo", "coingecko"),
    ("quotes", "commodity"): ("yahoo", "tencent", "sina_futures"),
    ("board_rank", "boards"): ("tencent", "eastmoney", "local_compute"),
    ("limit_pool", "pools"): ("eastmoney", "local_compute"),
    ("asset_list", "etf"): ("eastmoney", "local_compute"),
    ("asset_list", "futures"): ("eastmoney",),
    ("bars", "futures_cn"): ("sina_futures", "eastmoney"),
    ("bars", "futures_global"): ("yahoo", "sina_futures"),
    ("bars", "crypto"): ("binance", "coingecko", "yahoo"),
    ("bars", "commodity"): ("yahoo", "sina_futures"),
    ("bars", "etf"): ("yahoo", "tencent"),
}


def _quote_group(ref: AssetRef) -> str:
    if ref.asset_class in (AssetClass.EQUITY, AssetClass.INDEX, AssetClass.ETF):
        return "stock"
    if ref.asset_class == AssetClass.FUTURES:
        return "futures_cn" if ref.market == "CN" else "futures_global"
    return ref.asset_class


def _bar_group(ref: AssetRef) -> str:
    return _quote_group(ref)


def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


class MarketDataFacade:
    def __init__(self, adapters: dict[str, MarketDataAdapter] | None = None,
                 runtime: ProviderRuntime | None = None, catalog_store=None,
                 chains: dict[tuple[str, str], tuple[str, ...]] | None = None):
        self.adapters: dict[str, MarketDataAdapter] = dict(adapters or {})
        self.runtime = runtime or ProviderRuntime()
        self.catalog_store = catalog_store
        self.chains: dict[tuple[str, str], tuple[str, ...]] = {**DEFAULT_CHAINS, **(chains or {})}
        self._cache: dict[Any, tuple[float, dict]] = {}

    def register(self, adapter: MarketDataAdapter) -> None:
        self.adapters[adapter.id] = adapter

    def _ctx(self, client) -> ProviderContext:
        return ProviderContext(client=client, runtime=self.runtime, catalog_store=self.catalog_store,
                               extra={"facade": self})

    def _chain(self, capability: str, group: str) -> list[MarketDataAdapter]:
        ids = self.chains.get((capability, group), ())
        return [self.adapters[i] for i in ids if i in self.adapters and capability in self.adapters[i].capabilities]

    def _cache_get(self, key, ttl: float):
        entry = self._cache.get(key)
        if entry and time.monotonic() - entry[0] < ttl:
            return copy.deepcopy(entry[1])
        return None

    def _cache_put(self, key, payload: dict) -> None:
        self._cache[key] = (time.monotonic(), copy.deepcopy(payload))

    async def quote_dataset(self, client, symbols: list[str], *, asset_class: str | None = None,
                            asset_classes: dict[str, str] | None = None,
                            preferred: str | None = None, chunk_size: int = 50) -> DatasetEnvelope:
        """Fetch quotes for mixed symbols via per-asset-class provider chains with per-symbol merge.

        A failing or slow adapter only degrades its own attempt; remaining symbols fall through
        to the next chain provider. Returns canonical symbol keys and never fabricates zeros.
        """
        refs: dict[str, AssetRef] = {}
        invalid: list[str] = []
        for raw in symbols or []:
            if not isinstance(raw, str) or not raw.strip():
                continue
            hint = (asset_classes or {}).get(raw) or (asset_classes or {}).get(raw.strip().upper()) or asset_class
            try:
                ref = parse_asset_ref(raw, hint)
            except ValueError:
                invalid.append(raw.strip())
                continue
            refs.setdefault(ref.symbol, ref)
        all_refs = list(refs.values())
        found: dict[str, dict] = {}
        contributions: dict[str, int] = {}
        degraded_map: dict[tuple[str, str, str], dict[str, Any]] = {}
        sem = asyncio.Semaphore(4)
        ctx = self._ctx(client)

        async def fetch_chunk(group_key: str, chain: list[MarketDataAdapter], chunk: list[AssetRef]) -> None:
            remaining = list(chunk)
            async with sem:
                chain_order = list(chain)
                if preferred:
                    pref = [a for a in chain_order if a.id == preferred]
                    chain_order = pref + [a for a in chain_order if a.id != preferred]
                for adapter in chain_order:
                    if not remaining:
                        break
                    supported = [r for r in remaining if adapter.supports(r.asset_class, "quotes")]
                    if not supported:
                        continue
                    timeout = adapter.default_timeout or 6.0
                    try:
                        async with asyncio.timeout(timeout):
                            result = await adapter.fetch_quotes(ctx, supported)
                        if not isinstance(result, dict):
                            raise ValueError("Adapter returned non-dict quote map")
                    except Exception as exc:
                        key = (adapter.id, type(exc).__name__, group_key)
                        entry = degraded_map.setdefault(key, {
                            "adapter": adapter.id, "reason": type(exc).__name__, "scope": group_key, "batches": 0,
                        })
                        entry["batches"] += 1
                        continue
                    accepted = 0
                    for ref in list(remaining):
                        q = result.get(ref.symbol)
                        if not isinstance(q, dict):
                            continue
                        price = q.get("price")
                        if not isinstance(price, (int, float)) or isinstance(price, bool) or not math.isfinite(price) or price <= 0:
                            continue
                        row = dict(q)
                        row["symbol"] = ref.symbol
                        row["source"] = row.get("source") or adapter.id
                        row.setdefault("asset_class", ref.asset_class)
                        row.setdefault("instrument", ref.instrument)
                        if ref.unit_label and not row.get("unit_label"):
                            row["unit_label"] = ref.unit_label
                        if ref.name and not row.get("name"):
                            row["name"] = ref.name
                        found[ref.symbol] = row
                        remaining.remove(ref)
                        accepted += 1
                    if accepted:
                        contributions[adapter.id] = contributions.get(adapter.id, 0) + accepted

        tasks = []
        for group_key in dict.fromkeys(_quote_group(r) for r in all_refs):
            chain = self._chain("quotes", group_key)
            group_refs = [r for r in all_refs if _quote_group(r) == group_key]
            for start in range(0, len(group_refs), chunk_size):
                tasks.append(fetch_chunk(group_key, chain, group_refs[start:start + chunk_size]))
        if tasks:
            await asyncio.gather(*tasks)

        missing = [r.symbol for r in all_refs if r.symbol not in found] + invalid
        sources = sorted(contributions, key=lambda k: -contributions[k])
        dominant = sources[0] if sources else None
        timestamps = sorted(q["as_of"] for q in found.values() if isinstance(q.get("as_of"), str) and q.get("as_of"))
        return DatasetEnvelope(
            data=found,
            source=dominant,
            sources=sources,
            partial=bool(missing) or bool(degraded_map),
            stale=False,
            as_of=timestamps[-1] if timestamps else _now_iso(),
            asset_class=asset_class,
            missing=missing,
            degraded=list(degraded_map.values()),
            meta={"requested": len(all_refs) + len(invalid), "received": len(found)},
        )

    async def quotes(self, client, symbols: list[str], **kwargs) -> dict[str, dict]:
        return (await self.quote_dataset(client, symbols, **kwargs)).data

    async def _enriched_boards(self, rows: list[dict], kind: str) -> list[dict]:
        if not rows or self.catalog_store is None or not hasattr(self.catalog_store, "board_ids_by_name"):
            return rows
        names = [r.get("name") for r in rows if isinstance(r.get("name"), str)]
        try:
            id_map = await asyncio.to_thread(self.catalog_store.board_ids_by_name, names, kind)
        except Exception:
            return rows
        for r in rows:
            local_id = id_map.get(r.get("name"))
            r["canonical_board_id"] = local_id or r.get("canonical_board_id") or r.get("board_id")
        return rows

    async def board_rank(self, client, kind: str = "hy", direction: str = "down",
                         limit: int | None = None) -> DatasetEnvelope:
        eff_limit = limit or (31 if kind == "hy" else 12)
        cache_key = ("board_rank", kind, direction, eff_limit)
        cached = self._cache_get(cache_key, ttl=15.0)
        if cached is not None:
            cached["stale"] = False
            return self._envelope_from_dict(cached)

        ctx = self._ctx(client)
        degraded_map = {}
        tried_ids = []
        for adapter in self._chain("board_rank", "boards"):
            tried_ids.append(adapter.id)
            try:
                async with asyncio.timeout(adapter.default_timeout or 8.0):
                    rows = await adapter.fetch_board_rank(ctx, kind=kind, direction=direction, limit=eff_limit)
                if not isinstance(rows, list) or not rows:
                    raise ValueError("Empty board rank from adapter")
                rows = await self._enriched_boards(rows, kind)
                payload = DatasetEnvelope(
                    data=rows, source=adapter.id, sources=[adapter.id],
                    partial=bool(degraded_map), stale=False, as_of=_now_iso(),
                    degraded=list(degraded_map.values()),
                    meta={"board_kind": kind, "direction": direction},
                ).to_dict("data")
                self._cache_put(cache_key, payload)
                return self._envelope_from_dict(payload)
            except Exception as exc:
                degraded_map[(adapter.id, type(exc).__name__)] = {
                    "adapter": adapter.id, "reason": type(exc).__name__, "scope": "board_rank", "batches": 1,
                }

        envelope = DatasetEnvelope(
            data=[], source=None, sources=[], partial=True, stale=False, as_of=_now_iso(),
            degraded=list(degraded_map.values()), meta={"board_kind": kind, "direction": direction},
        )
        if cache_key in self._cache:
            stale_payload = self._cache[cache_key][1]
            return self._envelope_from_dict({**stale_payload, "stale": True, "degraded": envelope.degraded})
        raise AllSourcesFailedError(envelope)

    @staticmethod
    def _envelope_from_dict(payload: dict) -> DatasetEnvelope:
        data_key = next((k for k in ("data", "rows", "quotes") if k in payload), "data")
        known = {k: v for k, v in payload.items() if k in DatasetEnvelope.__dataclass_fields__ and k != "data"}
        meta = {k: v for k, v in payload.items()
                if k not in DatasetEnvelope.__dataclass_fields__ and k != data_key}
        return DatasetEnvelope(data=payload.get(data_key), meta=meta, **known)

    async def limit_pool(self, client, kind: str, cutoff=None) -> DatasetEnvelope:
        if kind not in ("zt", "dt"):
            raise ValueError("limit pool kind must be zt or dt")
        cache_key = ("limit_pool", kind)
        cached = self._cache_get(cache_key, ttl=15.0)
        if cached is not None:
            return self._envelope_from_dict({**cached, "stale": False})
        ctx = self._ctx(client)
        degraded = []
        for adapter in self._chain("limit_pool", "pools"):
            try:
                async with asyncio.timeout(adapter.default_timeout or 8.0):
                    result = await adapter.fetch_limit_pool(ctx, kind, cutoff)
                if not isinstance(result, dict) or not isinstance(result.get("rows"), list):
                    raise ValueError("Malformed pool payload")
                if result["count"] == 0 and result["rows"]:
                    result["count"] = len(result["rows"])
                payload = DatasetEnvelope(
                    data=result["rows"], source=adapter.id, sources=[adapter.id],
                    partial=bool(degraded), stale=False, as_of=_now_iso(), degraded=degraded,
                    meta={"pool_kind": kind, "date": result.get("date"), "count": result.get("count") or len(result["rows"]),
                          "basis": result.get("basis", "provider_pool")},
                ).to_dict("data")
                self._cache_put(cache_key, payload)
                return self._envelope_from_dict(payload)
            except Exception as exc:
                degraded.append({"adapter": adapter.id, "reason": type(exc).__name__, "scope": "limit_pool"})
        envelope = DatasetEnvelope(data=[], partial=True, degraded=degraded, meta={"pool_kind": kind})
        if cache_key in self._cache:
            return self._envelope_from_dict({**self._cache[cache_key][1], "stale": True, "degraded": degraded})
        raise AllSourcesFailedError(envelope)

    async def asset_list(self, client, asset_class: str, category: str = "all", market: str = "CN",
                         sort: str = "change_pct", direction: str = "desc", offset: int = 0,
                         limit: int = 50) -> DatasetEnvelope:
        """List adapter chain (ETF) or catalog-driven quote list (futures/crypto/commodity)."""
        if asset_class == AssetClass.ETF:
            return await self._etf_asset_list(client, category, sort, direction, offset, limit)
        if asset_class == AssetClass.FUTURES and category == "contracts":
            return await self._futures_contracts(client, sort, direction, offset, limit)
        if asset_class == AssetClass.FUTURES and category == "main":
            category = "all"
        return await self.catalog_asset_list(client, asset_class, category=category, sort=sort,
                                            direction=direction, offset=offset, limit=limit)

    async def _futures_contracts(self, client, sort: str, direction: str, offset: int, limit: int) -> DatasetEnvelope:
        """Specific futures contracts list via list adapters; graceful fallback to main continuous."""
        ctx = self._ctx(client)
        degraded = []
        for adapter in self._chain("asset_list", "futures"):
            try:
                async with asyncio.timeout(adapter.default_timeout or 8.0):
                    result = await adapter.fetch_asset_list(
                        ctx, AssetClass.FUTURES, category="contracts", market="CN",
                        sort=f"{'-' if direction == 'desc' else ''}{sort}", offset=offset, limit=limit,
                    )
                if not isinstance(result, dict) or not isinstance(result.get("rows"), list):
                    raise ValueError("Malformed futures contracts payload")
                if not result["rows"]:
                    raise ValueError("Empty futures contracts list")
                return DatasetEnvelope(
                    data=result["rows"], source=adapter.id, sources=[adapter.id],
                    partial=bool(degraded), asset_class=AssetClass.FUTURES, degraded=degraded,
                    meta={"total": int(result.get("total") or len(result["rows"])), "category": "contracts",
                          "offset": offset, "limit": limit},
                )
            except Exception as exc:
                degraded.append({"adapter": adapter.id, "reason": type(exc).__name__, "scope": "futures_contracts"})
        fallback = await self.catalog_asset_list(client, AssetClass.FUTURES, category="all",
                                                sort=sort, direction=direction, offset=offset, limit=limit)
        fallback.partial = True
        fallback.degraded = degraded + fallback.degraded
        fallback.meta["category"] = "main_fallback"
        fallback.meta["note"] = "具体合约列表源暂不可用，已回退展示主力连续合约"
        return fallback

    async def multi_source_quotes(self, client, symbol: str, asset_class: str | None = None,
                                  adapter_ids: tuple[str, ...] = ("binance", "yahoo", "coingecko")) -> list[dict[str, Any]]:
        """Query each named adapter independently so a dead source only fails its own row."""
        ref = parse_asset_ref(symbol, asset_class)
        ctx = self._ctx(client)
        ids = list(dict.fromkeys(adapter_ids))
        adapters = [self.adapters[i] for i in ids if i in self.adapters and self.adapters[i].supports(ref.asset_class, "quotes")]

        async def probe(adapter):
            base = {"adapter": adapter.id, "name": adapter.name, "available": False, "price": None,
                    "currency": None, "quote_currency": None, "change_pct": None, "as_of": None, "reason": None}
            try:
                async with asyncio.timeout(adapter.default_timeout or 6.0):
                    result = await adapter.fetch_quotes(ctx, [ref])
                q = (result or {}).get(ref.symbol)
                price = (q or {}).get("price")
                valid_price = isinstance(price, (int, float)) and not isinstance(price, bool) and math.isfinite(price) and price > 0
                if isinstance(q, dict) and valid_price:
                    return {**base, "available": True, "price": price, "currency": q.get("currency") or ref.currency,
                            "quote_currency": q.get("quote_currency") or q.get("currency"), "change_pct": q.get("change_pct"),
                            "as_of": q.get("as_of"), "source_label": q.get("source") or adapter.id}
                return {**base, "reason": "无可用报价"}
            except Exception as exc:
                return {**base, "reason": type(exc).__name__}

        return await asyncio.gather(*(probe(a) for a in adapters))

    async def _etf_asset_list(self, client, category: str, sort: str, direction: str,
                              offset: int, limit: int) -> DatasetEnvelope:
        cache_key = ("etf_list", category, sort, direction, offset, limit)
        cached = self._cache_get(cache_key, ttl=10.0)
        if cached is not None:
            return self._envelope_from_dict({**cached, "stale": False})
        ctx = self._ctx(client)
        degraded = []
        for adapter in self._chain("asset_list", "etf"):
            try:
                async with asyncio.timeout(adapter.default_timeout or 8.0):
                    result = await adapter.fetch_asset_list(
                        ctx, AssetClass.ETF, category=category, market="CN",
                        sort=f"{'-' if direction == 'desc' else ''}{sort}", offset=offset, limit=limit,
                    )
                if not isinstance(result, dict) or not isinstance(result.get("rows"), list):
                    raise ValueError("Malformed ETF list")
                if not result["rows"] and (result.get("total") or 0) > 0:
                    raise ValueError("Empty ETF page despite positive total")
                payload = DatasetEnvelope(
                    data=result["rows"], source=adapter.id, sources=[adapter.id],
                    partial=bool(degraded), stale=False, as_of=_now_iso(), asset_class=AssetClass.ETF,
                    degraded=degraded,
                    meta={"total": int(result.get("total") or len(result["rows"])), "category": category,
                          "offset": offset, "limit": limit},
                ).to_dict("rows")
                self._cache_put(cache_key, payload)
                return self._envelope_from_dict(payload)
            except Exception as exc:
                degraded.append({"adapter": adapter.id, "reason": type(exc).__name__, "scope": "asset_list"})
        envelope = DatasetEnvelope(data=[], partial=True, asset_class=AssetClass.ETF, degraded=degraded)
        if cache_key in self._cache:
            return self._envelope_from_dict({**self._cache[cache_key][1], "stale": True, "degraded": degraded})
        raise AllSourcesFailedError(envelope)

    async def catalog_asset_list(self, client, asset_class: str, category: str = "all", sort: str = "change_pct",
                                 direction: str = "desc", offset: int = 0, limit: int = 50) -> DatasetEnvelope:
        """Build candidate AssetRefs from curated catalogs and run resilient quote_dataset."""
        refs: list[AssetRef] = []
        hints: dict[str, str] = {}
        if asset_class == AssetClass.CRYPTO:
            bases = [c["base"] for c in CRYPTO_CATALOG]
            if category and category != "all" and category.upper() in CRYPTO_CATALOG_MAP:
                bases = [category.upper()]
            refs = [parse_asset_ref(f"CRYPTO:{b}") for b in bases]
        elif asset_class == AssetClass.COMMODITY:
            refs = [parse_asset_ref(f"CMDTY:{c['key']}") for c in COMMODITY_CATALOG]
        elif asset_class == AssetClass.FUTURES:
            if category in ("international", "global", "intl"):
                refs = [parse_asset_ref(f"FUT:{c['key']}") for c in INTL_FUTURES_CATALOG]
            else:
                refs = [parse_asset_ref(f"FUT:{code}") for code in CN_MAIN_FUTURES]
        else:
            raise ValueError(f"asset_class {asset_class} has no curated catalog list")
        for r in refs:
            hints[r.symbol] = r.asset_class
        env = await self.quote_dataset(client, [r.symbol for r in refs], asset_classes=hints)
        rows = [dict(env.data[s]) for s in [r.symbol for r in refs] if s in env.data]
        # Merge static display metadata that adapters might not know (e.g. unit labels, Chinese names).
        by_symbol = {r.symbol: r for r in refs}
        for row in rows:
            ref = by_symbol[row["symbol"]]
            row.setdefault("name", ref.name)
            row["instrument"] = ref.instrument
            if ref.unit_label and not row.get("unit_label"):
                row["unit_label"] = ref.unit_label
            row["asset_class"] = ref.asset_class
            if ref.asset_class == AssetClass.COMMODITY:
                row["catalog"] = {k: ref.meta["catalog"].get(k) for k in
                                  ("cn_futures", "cn_name", "etf", "etf_name", "etf_kind")}
        key_map = {
            "change_pct": "change_pct", "price": "price", "turnover_amount": "turnover_amount",
            "volume": "volume", "main_inflow": "main_inflow", "name": "name",
        }
        sort_key = key_map.get(sort, "change_pct")
        reverse = direction != "asc"
        if sort_key == "name":
            rows.sort(key=lambda r: (r.get("name") is None, r.get("name") or ""), reverse=reverse)
        else:
            def sort_tuple(r):
                val = r.get(sort_key)
                valid = isinstance(val, (int, float)) and not isinstance(val, bool) and math.isfinite(val)
                num = float(val) if valid else 0.0
                return (not valid, -num if reverse else num)
            rows.sort(key=sort_tuple)
        total = len(rows)
        page_rows = rows[offset:offset + limit] if limit > 0 else rows[offset:]
        return DatasetEnvelope(
            data=page_rows, source=env.source, sources=env.sources, partial=env.partial,
            stale=env.stale, as_of=env.as_of, asset_class=asset_class, missing=env.missing,
            degraded=env.degraded,
            meta={"total": total, "category": category, "offset": offset, "limit": limit},
        )

    async def bars(self, client, symbol: str, period: str = "day", adjustment: str = "raw",
                   asset_class: str | None = None) -> DatasetEnvelope:
        ref = parse_asset_ref(symbol, asset_class)
        group = _bar_group(ref)
        chain = self._chain("bars", group)
        if not chain:
            raise ValueError(f"No bar adapters configured for {ref.asset_class} ({group})")
        ctx = self._ctx(client)
        degraded = []
        for adapter in chain:
            try:
                async with asyncio.timeout(adapter.default_timeout or 12.0):
                    result = await adapter.fetch_bars(ctx, ref, period=period, adjustment=adjustment)
                rows = (result or {}).get("rows") or []
                if not rows:
                    raise ValueError("Empty bars from adapter")
                return DatasetEnvelope(
                    data=rows, source=adapter.id, sources=[adapter.id], partial=bool(degraded),
                    stale=False, as_of=_now_iso(), asset_class=ref.asset_class, degraded=degraded,
                    meta={
                        "basis": result.get("basis", "raw"), "adjustment": result.get("adjustment", adjustment),
                        "currency": result.get("currency") or ref.currency, "symbol": ref.symbol,
                        "instrument": ref.instrument, "source_url": result.get("source_url"),
                    },
                )
            except Exception as exc:
                degraded.append({"adapter": adapter.id, "reason": type(exc).__name__, "scope": f"bars:{period}"})
        raise AllSourcesFailedError(DatasetEnvelope(
            data=[], partial=True, asset_class=ref.asset_class, degraded=degraded,
            meta={"symbol": ref.symbol, "period": period},
        ))


CRYPTO_CATALOG_MAP = {c["base"]: c for c in CRYPTO_CATALOG}
