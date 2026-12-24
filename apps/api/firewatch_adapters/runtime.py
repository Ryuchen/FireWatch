"""Shared execution runtime for adapters: host circuit breakers, dual rate gates and timeouts.

Circuit breaking is host-scoped (``breaker_key_for_url``): a failure on one host never skips a
sibling host. Aggregate per-provider breakers still record failure/success counts for health
reporting, but never block requests by themselves. Provider and host token buckets both apply
before any network IO, and total request wall time is bounded by ``asyncio.timeout``.
"""

import asyncio
from typing import Any

import httpx

from firewatch_breaker import BREAKERS, CircuitOpenError, breaker_for, breaker_key_for_url
from firewatch_data import GATES, PROVIDERS, RateGate, classify, request_with_retry

DEFAULT_HOST_RATES: dict[str, tuple[float, int]] = {
    "proxy.finance.qq.com": (4.0, 8),
    "hq.sinajs.cn": (3.0, 6),
    "api.binance.com": (8.0, 16),
    "query1.finance.yahoo.com": (2.0, 4),
    "qt.gtimg.cn": (6.0, 12),
}


class ProviderRuntime:
    def __init__(self, host_rates: dict[str, tuple[float, int]] | None = None):
        self.provider_gates: dict[str, RateGate] = {}
        self.host_gates: dict[str, RateGate] = {}
        self.host_rates = {**DEFAULT_HOST_RATES, **(host_rates or {})}
        self.adapter_timeouts: dict[str, float] = {}

    def _provider_gate(self, provider_id: str, rate_limit: float | None = None,
                       burst: int | None = None) -> RateGate | None:
        gate = self.provider_gates.get(provider_id)
        if gate is None:
            if provider_id in GATES and rate_limit is None:
                gate = GATES[provider_id]
            else:
                rate = rate_limit or getattr(PROVIDERS.get(provider_id), "rate_limit", 4.0)
                bst = burst or getattr(PROVIDERS.get(provider_id), "burst", 8)
                if rate and rate > 0:
                    gate = RateGate(rate, bst or 8)
            self.provider_gates[provider_id] = gate
        return gate

    def _host_gate(self, host_key: str) -> RateGate:
        gate = self.host_gates.get(host_key)
        if gate is None:
            rate, burst = self.host_rates.get(host_key, (8.0, 16))
            gate = RateGate(rate, burst)
            self.host_gates[host_key] = gate
        return gate

    async def request(self, client: httpx.AsyncClient, url: str, *, method: str = "GET",
                      params: dict | None = None, data=None, headers: dict | None = None,
                      adapter=None, provider_id: str | None = None, timeout: float = 10.0,
                      attempts: int = 2) -> httpx.Response:
        pid = provider_id or (adapter.id if adapter is not None else "generic")
        rate_limit = adapter.rate_limit if adapter is not None else None
        burst = adapter.burst if adapter is not None else None
        host_key = breaker_key_for_url(url)
        host_breaker = breaker_for(host_key)
        if host_breaker.is_open():
            raise CircuitOpenError(host_key)
        p_gate = self._provider_gate(pid, None if adapter is None else rate_limit, None if adapter is None else burst)
        if p_gate is not None:
            if not p_gate.ready():
                raise ValueError(f"{pid} cooling down")
            await p_gate.acquire()
        h_gate = self._host_gate(host_key)
        await h_gate.acquire()
        agg_breaker = breaker_for(pid) if pid and pid != "generic" else None
        try:
            async with asyncio.timeout(timeout):
                response = await request_with_retry(
                    client, method, url, params=params, data=data, headers=headers, timeout=timeout,
                    attempts=attempts,
                )
                response.raise_for_status()
                if "cf-mitigated" in response.headers:
                    raise httpx.HTTPStatusError("Cloudflare challenge", request=response.request, response=response)
        except Exception as exc:
            kind = classify(exc)
            if kind in ("retry", "blocked"):
                host_breaker.record_failure()
                if agg_breaker is not None:
                    agg_breaker.record_failure()
                if kind == "blocked" or (isinstance(exc, httpx.HTTPStatusError) and exc.response.status_code == 429):
                    penalty = 30 if kind == "blocked" else 10
                    h_gate.penalize(penalty)
                    if p_gate is not None:
                        p_gate.penalize(min(penalty, 15))
            raise
        host_breaker.record_success()
        if agg_breaker is not None:
            agg_breaker.record_success()
        return response

    async def get_text(self, client: httpx.AsyncClient, url: str, *, encoding: str = "utf-8",
                       params: dict | None = None, headers: dict | None = None, adapter=None,
                       provider_id: str | None = None, timeout: float = 10.0, attempts: int = 2) -> str:
        response = await self.request(client, url, method="GET", params=params, headers=headers, adapter=adapter,
                                      provider_id=provider_id, timeout=timeout, attempts=attempts)
        return response.content.decode(encoding, errors="replace")

    async def get_json(self, client: httpx.AsyncClient, url: str, *, params: dict | None = None,
                       headers: dict | None = None, adapter=None, provider_id: str | None = None,
                       timeout: float = 10.0, attempts: int = 2) -> Any:
        response = await self.request(client, url, method="GET", params=params, headers=headers, adapter=adapter,
                                      provider_id=provider_id, timeout=timeout, attempts=attempts)
        return response.json()

    def health_snapshot(self) -> dict[str, Any]:
        open_hosts = sorted(name for name, breaker in BREAKERS.items()
                            if ("." in name or name.startswith("localhost")) and breaker.is_open())
        providers = {}
        for pid in PROVIDERS:
            breaker = breaker_for(pid)
            gate = self.provider_gates.get(pid) or GATES.get(pid)
            providers[pid] = {
                "breaker_open": breaker.opened,
                "failures": breaker.failures,
                "cooling_down": bool(gate is not None and not gate.ready()),
            }
        return {"open_host_circuits": open_hosts, "providers": providers}
