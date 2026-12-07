"""Contract tests for firewatch_retry — the canonical retry loop (G004).

Pins the design contracts in firewatch_retry's module docstring: identity-preserving
exhaustion, injectable sleep delay sequences, predicate/tuple retry_on, and the
record-only breaker hook that never calls is_open().
"""

import unittest
from unittest.mock import patch

import httpx

import firewatch_retry
from firewatch_retry import with_retry, with_retry_sync


class FakeBreaker:
    def __init__(self):
        self.failures = 0
        self.successes = 0
        self.is_open_calls = 0

    def record_failure(self):
        self.failures += 1

    def record_success(self):
        self.successes += 1

    def is_open(self):
        self.is_open_calls += 1
        return False


class FakeSleep:
    """Injected async sleep that records the delay sequence."""

    def __init__(self):
        self.delays = []

    async def __call__(self, d):
        self.delays.append(d)


class SyncSleep:
    def __init__(self):
        self.delays = []

    def __call__(self, d):
        self.delays.append(d)


def _rst():
    return httpx.RemoteProtocolError("rst")


def _hse(status):
    request = httpx.Request("GET", "http://x")
    return httpx.HTTPStatusError("status", request=request, response=httpx.Response(status))


class WithRetryTests(unittest.IsolatedAsyncioTestCase):
    async def test_success_returns_value_and_calls_op_once(self):
        calls = []

        async def op():
            calls.append(1)
            return "ok"

        result = await with_retry(op)
        self.assertEqual(result, "ok")
        self.assertEqual(len(calls), 1)

    async def test_success_on_second_attempt_records_one_delay(self):
        state = {"n": 0}

        async def op():
            state["n"] += 1
            if state["n"] < 2:
                raise _rst()
            return "ok"

        sleep = FakeSleep()
        result = await with_retry(op, sleep=sleep)
        self.assertEqual(result, "ok")
        self.assertEqual(state["n"], 2)
        self.assertEqual(sleep.delays, [0.25])

    async def test_exhaustion_reraises_original_exception_by_identity(self):
        exc = _rst()

        async def op():
            raise exc

        sleep = FakeSleep()
        with self.assertRaises(httpx.RemoteProtocolError) as cm:
            await with_retry(op, attempts=2, sleep=sleep)
        self.assertIs(cm.exception, exc)
        self.assertEqual(sleep.delays, [0.25])

    async def test_fixed_delay_sequence(self):
        async def op():
            raise _rst()

        sleep = FakeSleep()
        with self.assertRaises(httpx.RemoteProtocolError):
            await with_retry(op, attempts=3, delay=0.25, sleep=sleep)
        self.assertEqual(sleep.delays, [0.25, 0.25])

    async def test_linear_delay_sequence(self):
        async def op():
            raise _rst()

        sleep = FakeSleep()
        with self.assertRaises(httpx.RemoteProtocolError):
            await with_retry(op, attempts=3, delay=0.5, backoff="linear", sleep=sleep)
        self.assertEqual(sleep.delays, [0.5, 1.0])

    async def test_exponential_delay_sequence(self):
        async def op():
            raise _rst()

        sleep = FakeSleep()
        with self.assertRaises(httpx.RemoteProtocolError):
            await with_retry(op, attempts=4, delay=0.1, backoff="exponential", sleep=sleep)
        self.assertEqual(sleep.delays, [0.1, 0.2, 0.4])

    async def test_non_retry_on_exception_propagates_without_sleep(self):
        async def op():
            raise ValueError("nope")

        sleep = FakeSleep()
        with self.assertRaises(ValueError):
            await with_retry(op, sleep=sleep)
        self.assertEqual(sleep.delays, [])

    async def test_predicate_retry_on_gates_4xx_but_retries_5xx(self):
        def retryable(exc):
            return isinstance(exc, httpx.RequestError) or (
                isinstance(exc, httpx.HTTPStatusError) and exc.response.status_code >= 500)

        calls = []

        async def op():
            calls.append(1)
            raise _hse(404)

        sleep = FakeSleep()
        with self.assertRaises(httpx.HTTPStatusError):
            await with_retry(op, retry_on=retryable, sleep=sleep)
        self.assertEqual(len(calls), 1)
        self.assertEqual(sleep.delays, [])

        calls.clear()

        async def op5():
            calls.append(1)
            if len(calls) < 2:
                raise _hse(503)
            return "ok"

        sleep5 = FakeSleep()
        result = await with_retry(op5, retry_on=retryable, sleep=sleep5)
        self.assertEqual(result, "ok")
        self.assertEqual(len(calls), 2)
        self.assertEqual(sleep5.delays, [0.25])

    async def test_breaker_records_failure_once_on_exhaustion_and_never_is_open(self):
        fake = FakeBreaker()

        async def op():
            raise _rst()

        with patch.object(firewatch_retry, "breaker_for", return_value=fake):
            with self.assertRaises(httpx.RemoteProtocolError):
                await with_retry(op, attempts=2, breaker="p", sleep=FakeSleep())
        self.assertEqual(fake.failures, 1)
        self.assertEqual(fake.successes, 0)
        self.assertEqual(fake.is_open_calls, 0)

    async def test_breaker_records_success_on_return(self):
        fake = FakeBreaker()

        async def op():
            return "ok"

        with patch.object(firewatch_retry, "breaker_for", return_value=fake):
            result = await with_retry(op, breaker="p")
        self.assertEqual(result, "ok")
        self.assertEqual(fake.successes, 1)
        self.assertEqual(fake.failures, 0)
        self.assertEqual(fake.is_open_calls, 0)


class WithRetrySyncTests(unittest.TestCase):
    def test_exhaustion_preserves_identity_and_records_one_delay(self):
        exc = OSError("conn")
        state = {"n": 0}

        def op():
            state["n"] += 1
            raise exc

        sleep = SyncSleep()
        with self.assertRaises(OSError) as cm:
            with_retry_sync(op, attempts=2, sleep=sleep)
        self.assertIs(cm.exception, exc)
        self.assertEqual(state["n"], 2)
        self.assertEqual(sleep.delays, [0.0])

    def test_sync_success_records_breaker_success(self):
        fake = FakeBreaker()

        def op():
            return "ok"

        with patch.object(firewatch_retry, "breaker_for", return_value=fake):
            result = with_retry_sync(op, breaker="p")
        self.assertEqual(result, "ok")
        self.assertEqual(fake.successes, 1)
        self.assertEqual(fake.failures, 0)
        self.assertEqual(fake.is_open_calls, 0)

    def test_sync_breaker_failure_on_exhaustion_never_is_open(self):
        fake = FakeBreaker()

        def op():
            raise OSError("x")

        with patch.object(firewatch_retry, "breaker_for", return_value=fake):
            with self.assertRaises(OSError):
                with_retry_sync(op, attempts=2, breaker="p", sleep=SyncSleep())
        self.assertEqual(fake.failures, 1)
        self.assertEqual(fake.is_open_calls, 0)

    def test_sync_non_retry_on_propagates_without_record(self):
        fake = FakeBreaker()

        def op():
            raise ValueError("server alive")

        with patch.object(firewatch_retry, "breaker_for", return_value=fake):
            with self.assertRaises(ValueError):
                with_retry_sync(op, attempts=2, breaker="p", sleep=SyncSleep())
        self.assertEqual(fake.failures, 0)
        self.assertEqual(fake.successes, 0)
