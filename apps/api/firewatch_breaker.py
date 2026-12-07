"""Per-provider circuit breakers for market data sources.

One sick provider used to be re-dialled on every round: Eastmoney's quote endpoint answers
curl but drops httpx connections, and the feed ledger accumulated 8474 protocol errors
before anyone looked. The breaker mirrors daily_stock_analysis' `_daily_source_health`
(`CircuitBreaker(failure_threshold=3, cooldown_seconds=300.0)`): after N consecutive
failures the provider is skipped for a cooldown window, then probed once (half-open).
A success closes the circuit; a failed probe re-opens it.

`CircuitOpenError` subclasses ValueError on purpose: every chain loop in firewatch_data,
firewatch_feed, firewatch_market and firewatch_chat already treats ValueError as "this
channel failed, fall through", so an open circuit degrades the chain with zero call-site
changes. Coverage: everything routed through `firewatch_data.call()` (eastmoney, sina,
yahoo and every other adapter sharing the HTTP entry), plus `Research._get`
(firewatch_chat) — the series/company/minute primary path — keyed per host by
`breaker_key_for_url`, because WAF blocks and protocol resets land per host: one sick
host must not skip its healthy siblings. Tencent's `fetch_quotes` in firewatch_sources
talks httpx directly and stays outside the breaker.
"""

import logging
import os
import time
from collections.abc import Callable
from urllib.parse import urlsplit

LOG = logging.getLogger("firewatch.breaker")

FAILURE_THRESHOLD = int(os.getenv("FIREWATCH_BREAKER_THRESHOLD", "3"))
COOLDOWN_SECONDS = float(os.getenv("FIREWATCH_BREAKER_COOLDOWN", "300"))


class CircuitOpenError(ValueError):
    """Raised before touching the network (or the rate gate) when a provider's circuit is open."""

    def __init__(self, provider: str):
        super().__init__(f"{provider} circuit open")
        self.provider = provider


class CircuitBreaker:
    """Consecutive-failure counter per provider; skips the provider while open.

    closed → open after `failure_threshold` consecutive failures → half-open once
    `cooldown_seconds` elapse (exactly one probe slips through, everyone else keeps
    skipping) → closed on probe success, re-opened on probe failure. All callers share
    one asyncio loop, so no lock is needed.
    """

    def __init__(self, name: str = "", failure_threshold: int = FAILURE_THRESHOLD,
                 cooldown_seconds: float = COOLDOWN_SECONDS,
                 clock: Callable[[], float] = time.monotonic):
        self.name = name
        self.failure_threshold = failure_threshold
        self.cooldown_seconds = cooldown_seconds
        self._clock = clock
        self._failures = 0
        self._opened_at = None
        self._probing = False

    @property
    def failures(self) -> int:
        return self._failures

    @property
    def opened(self) -> bool:
        return self._opened_at is not None

    def is_open(self) -> bool:
        if self._opened_at is not None:
            if self._clock() - self._opened_at < self.cooldown_seconds:
                return True
            self._opened_at = None
            self._probing = True  # cooldown elapsed: this caller owns the probe
            return False
        return self._probing  # a probe is in flight: everyone else keeps skipping

    def record_failure(self) -> None:
        self._failures += 1
        was_probing, self._probing = self._probing, False
        if self._opened_at is not None:
            self._opened_at = self._clock()  # defensive: a failure while open re-arms the cooldown
            LOG.warning("[data source health] %s re-opened (failure while open)", self.name)
        elif was_probing:
            self._opened_at = self._clock()
            LOG.warning("[data source health] %s probe failed; re-opened for %.0fs",
                        self.name, self.cooldown_seconds)
        elif self._failures >= self.failure_threshold:
            self._opened_at = self._clock()
            LOG.warning("[data source health] %s circuit open after %d consecutive failures; "
                        "skipping for %.0fs", self.name, self._failures, self.cooldown_seconds)

    def record_success(self) -> None:
        if self._opened_at is not None or self._failures:
            LOG.info("[data source health] %s circuit closed", self.name)
        self._failures = 0
        self._opened_at = None
        self._probing = False


BREAKERS = {}


def breaker_for(provider: str) -> CircuitBreaker:
    """Get-or-create the per-provider breaker; tests may retune threshold/cooldown on the instance."""
    breaker = BREAKERS.get(provider)
    if breaker is None:
        breaker = CircuitBreaker(name=provider)
        BREAKERS[provider] = breaker
    return breaker


def reset_breakers() -> None:
    """Drop every breaker (test isolation)."""
    BREAKERS.clear()


def breaker_key_for_url(url: str) -> str:
    """Host-level circuit key for URL-keyed fetch paths (the Research._get family).

    The evidence for per-host keying: web.ifzq.gtimg.cn was WAF-blocked (501) while bare
    ifzq.gtimg.cn and the mkline endpoint kept serving, and push2his RSTs fresh
    connections while datacenter/emweb stay healthy. Falling back to the raw url keeps
    keyless inputs (relative paths in tests) distinguishable.
    """
    return urlsplit(url).hostname or url
