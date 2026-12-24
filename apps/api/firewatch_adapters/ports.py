"""Adapter port protocol, context and standard dataset envelope for market data sources.

All adapters implement ``MarketDataAdapter`` capability methods and return normalized Python
structures keyed by canonical symbol (``AssetRef.symbol``). Adapters must never fake zeros for
missing fields and must preserve source traceability (``source``, ``as_of``, ``instrument``).
"""

from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any

import httpx

from firewatch_assets import AssetRef


class UnsupportedCapability(Exception):
    """Raised by an adapter when a capability or asset class is not implemented."""

    def __init__(self, adapter_id: str, capability: str):
        super().__init__(f"{adapter_id} does not support {capability}")
        self.adapter_id = adapter_id
        self.capability = capability


@dataclass
class ProviderContext:
    client: httpx.AsyncClient
    runtime: Any
    catalog_store: Any = None
    extra: dict[str, Any] = field(default_factory=dict)

    @property
    def facade(self):
        return self.extra.get("facade")


@dataclass
class DatasetEnvelope:
    """Standard result wrapper carrying provenance and partial-degradation metadata."""

    data: Any
    source: str | None = None
    sources: list[str] = field(default_factory=list)
    partial: bool = False
    stale: bool = False
    as_of: str | None = None
    fetched_at: str = field(default_factory=lambda: datetime.now(timezone.utc).isoformat())
    asset_class: str | None = None
    missing: list[str] = field(default_factory=list)
    degraded: list[dict[str, Any]] = field(default_factory=list)
    meta: dict[str, Any] = field(default_factory=dict)

    def to_dict(self, data_key: str = "data") -> dict[str, Any]:
        payload = {
            data_key: self.data,
            "asset_class": self.asset_class,
            "source": self.source,
            "sources": list(self.sources),
            "partial": self.partial,
            "stale": self.stale,
            "as_of": self.as_of,
            "fetched_at": self.fetched_at,
            "missing": list(self.missing),
            "degraded": list(self.degraded),
        }
        payload.update(self.meta)
        return payload


class AllSourcesFailedError(Exception):
    """Raised when every adapter in a chain failed and no usable stale cache exists."""

    def __init__(self, envelope: DatasetEnvelope):
        super().__init__("all provider adapters failed for this dataset")
        self.envelope = envelope


class MarketDataAdapter:
    """Base adapter port. Subclasses override only capabilities they declare in ``capabilities``."""

    id: str = ""
    name: str = ""
    asset_classes: frozenset[str] = frozenset()
    capabilities: frozenset[str] = frozenset()
    rate_limit: float = 4.0
    burst: int = 8
    default_timeout: float = 8.0

    def supports(self, asset_class: str, capability: str) -> bool:
        return capability in self.capabilities and (not self.asset_classes or asset_class in self.asset_classes)

    async def fetch_quotes(self, ctx: ProviderContext, refs: list[AssetRef]) -> dict[str, dict]:
        """Return {canonical_symbol: quote_dict}; quote must carry positive price and source."""
        raise UnsupportedCapability(self.id, "quotes")

    async def fetch_bars(self, ctx: ProviderContext, ref: AssetRef, period: str = "day",
                         adjustment: str = "raw") -> dict:
        """Return {"rows": [...OHLCV...], "basis": str, "currency": str, "source": id, "source_url": str|None}."""
        raise UnsupportedCapability(self.id, "bars")

    async def fetch_board_rank(self, ctx: ProviderContext, kind: str = "hy", direction: str = "down",
                               limit: int = 40) -> list[dict]:
        raise UnsupportedCapability(self.id, "board_rank")

    async def fetch_asset_list(self, ctx: ProviderContext, asset_class: str, category: str = "all",
                               market: str = "CN", sort: str = "", offset: int = 0, limit: int = 50) -> dict:
        """Return {"rows": [...], "total": int}; raise on upstream failure, never fabricate rows."""
        raise UnsupportedCapability(self.id, "asset_list")

    async def fetch_limit_pool(self, ctx: ProviderContext, kind: str, cutoff: Any = None) -> dict:
        """Return {"date": ..., "count": int, "rows": [...], "kind": kind} in existing pool shape."""
        raise UnsupportedCapability(self.id, "limit_pool")
