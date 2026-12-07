"""Canonical retry loop for transport-level attempt policies.

One loop shape with async + sync twins sharing the backoff internal. Complexity lives
inside (Ousterhout depth): callers pass a zero-arg ``op`` plus a few policy knobs; the
helper owns attempt counting, backoff arithmetic, exception filtering, and breaker
accounting.

Design contracts (pinned by test_firewatch_retry.py):

- Exhaustion re-raises the *original* exception via bare ``raise`` — identity preserved.
  Downstream ``isinstance`` checks (catalog's ``(httpx.HTTPError, ValueError)``, every
  chain loop's ValueError fall-through, ``CircuitOpenError`` subclasses) depend on exact
  exception shapes, so the helper never wraps.
- ``breaker`` records failure on exhaustion and success on return, but NEVER calls
  ``is_open()``: that has probe-ownership side effects (see CircuitBreaker.is_open). Call
  sites that need circuit-open short-circuits keep their own ``is_open()`` checks.
- ``retry_on`` is a tuple of exception classes, an exception class, or a predicate
  ``exc -> bool``; non-matching exceptions propagate untouched (no retry, no record).
- ``sleep`` is injectable so contract tests assert delay sequences without real time.

Placement: tier-0 foundational resilience layer (its only internal import is
``firewatch_breaker``), consumed by the domain modules that fetch over the network.
"""

from __future__ import annotations

import asyncio
import time
from collections.abc import Callable

import httpx

from firewatch_breaker import breaker_for


def _backoff_delay(backoff: str, delay: float, attempt: int) -> float:
    if backoff == "fixed":
        return delay
    if backoff == "linear":
        return delay * (attempt + 1)
    if backoff == "exponential":
        return delay * 2**attempt
    raise ValueError(f"unknown backoff policy {backoff!r}")


def _should_retry(exc: BaseException, retry_on) -> bool:
    if isinstance(retry_on, tuple):
        return isinstance(exc, retry_on)
    if isinstance(retry_on, type):
        return isinstance(exc, retry_on)
    return retry_on(exc)


async def with_retry(op: Callable[[], object], *, attempts: int = 2, delay: float = 0.25,
                     backoff: str = "fixed", retry_on=(httpx.RemoteProtocolError,),
                     breaker: str | None = None, sleep=asyncio.sleep):
    """Run ``op`` (a zero-arg awaitable factory) up to ``attempts`` times.

    ``op`` is called fresh each attempt. Returns ``op()``'s value on success. On
    exhaustion of a ``retry_on`` match, re-raises the original exception after recording
    one breaker failure.
    """
    cb = breaker_for(breaker) if breaker else None
    for attempt in range(attempts):
        try:
            result = await op()
        except Exception as exc:
            matched = _should_retry(exc, retry_on)
            last = attempt + 1 >= attempts
            if matched and last and cb is not None:
                cb.record_failure()
            if not matched or last:
                raise
            await sleep(_backoff_delay(backoff, delay, attempt))
        else:
            if cb is not None:
                cb.record_success()
            return result


def with_retry_sync(op: Callable[[], object], *, attempts: int = 2, delay: float = 0.0,
                    backoff: str = "fixed", retry_on=(OSError, ConnectionError),
                    breaker: str | None = None, sleep=time.sleep):
    """Synchronous twin of :func:`with_retry` for blocking transports (e.g. baostock TCP).

    Mirrors the async contract: identity-preserving exhaustion, record-only breaker hook,
    injectable sleep. ``op`` is a plain zero-arg callable.
    """
    cb = breaker_for(breaker) if breaker else None
    for attempt in range(attempts):
        try:
            result = op()
        except Exception as exc:
            matched = _should_retry(exc, retry_on)
            last = attempt + 1 >= attempts
            if matched and last and cb is not None:
                cb.record_failure()
            if not matched or last:
                raise
            sleep(_backoff_delay(backoff, delay, attempt))
        else:
            if cb is not None:
                cb.record_success()
            return result
