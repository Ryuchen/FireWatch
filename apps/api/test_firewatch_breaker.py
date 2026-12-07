"""Unit tests for the per-provider circuit breakers (firewatch_breaker)."""

import unittest

from firewatch_breaker import (BREAKERS, CircuitBreaker, CircuitOpenError, breaker_for,
                               breaker_key_for_url, reset_breakers)


class FakeClock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now

    def advance(self, seconds):
        self.now += seconds


class CircuitBreakerTests(unittest.TestCase):
    def setUp(self):
        self.clock = FakeClock()

    def breaker(self, threshold=3, cooldown=300.0):
        return CircuitBreaker(name="test", failure_threshold=threshold,
                              cooldown_seconds=cooldown, clock=self.clock)

    def test_starts_closed(self):
        breaker = self.breaker()
        self.assertFalse(breaker.is_open())
        self.assertEqual(breaker.failures, 0)
        self.assertFalse(breaker.opened)

    def test_opens_at_threshold_after_consecutive_failures(self):
        breaker = self.breaker()
        breaker.record_failure()
        breaker.record_failure()
        self.assertFalse(breaker.is_open())
        breaker.record_failure()
        self.assertTrue(breaker.is_open())
        self.assertTrue(breaker.opened)

    def test_success_resets_the_streak(self):
        breaker = self.breaker()
        breaker.record_failure()
        breaker.record_failure()
        breaker.record_success()
        breaker.record_failure()
        breaker.record_failure()
        self.assertFalse(breaker.is_open())

    def test_open_until_cooldown_elapses(self):
        breaker = self.breaker(cooldown=30.0)
        for _ in range(3):
            breaker.record_failure()
        self.assertTrue(breaker.is_open())
        self.clock.advance(29.9)
        self.assertTrue(breaker.is_open())
        self.clock.advance(0.2)
        self.assertFalse(breaker.is_open())  # cooldown elapsed: probe allowed

    def test_only_one_probe_slips_through(self):
        breaker = self.breaker(cooldown=30.0)
        for _ in range(3):
            breaker.record_failure()
        self.clock.advance(30.0)
        self.assertFalse(breaker.is_open())  # probe owner
        self.assertTrue(breaker.is_open())   # everyone else waits while the probe is in flight
        breaker.record_failure()             # the probe failed
        self.assertTrue(breaker.is_open())   # re-opened for a full cooldown

    def test_failed_probe_reopens_for_full_cooldown(self):
        breaker = self.breaker(cooldown=30.0)
        for _ in range(3):
            breaker.record_failure()
        self.clock.advance(30.0)
        breaker.is_open()  # take the probe
        breaker.record_failure()
        self.assertTrue(breaker.is_open())
        self.clock.advance(29.9)
        self.assertTrue(breaker.is_open())
        self.clock.advance(0.2)
        self.assertFalse(breaker.is_open())  # second probe allowed

    def test_successful_probe_closes(self):
        breaker = self.breaker(cooldown=30.0)
        for _ in range(3):
            breaker.record_failure()
        self.clock.advance(30.0)
        self.assertFalse(breaker.is_open())  # take the probe
        breaker.record_success()
        self.assertFalse(breaker.is_open())
        self.assertFalse(breaker.opened)
        self.assertEqual(breaker.failures, 0)
        breaker.record_failure()
        breaker.record_failure()
        self.assertFalse(breaker.is_open())  # streak restarted from zero

    def test_circuit_open_error_is_a_value_error(self):
        # every chain loop falls through on ValueError, so an open circuit needs no call-site change
        exc = CircuitOpenError("eastmoney")
        self.assertIsInstance(exc, ValueError)
        self.assertEqual(exc.provider, "eastmoney")
        self.assertIn("eastmoney", str(exc))


class BreakerRegistryTests(unittest.TestCase):
    def setUp(self):
        reset_breakers()

    def tearDown(self):
        reset_breakers()

    def test_breaker_for_gets_or_creates(self):
        first = breaker_for("tencent")
        self.assertIs(breaker_for("tencent"), first)
        self.assertIsNot(breaker_for("sina"), first)
        self.assertEqual(first.name, "tencent")

    def test_reset_clears(self):
        breaker_for("eastmoney")
        self.assertTrue(BREAKERS)
        reset_breakers()
        self.assertFalse(BREAKERS)

    def test_defaults_match_daily_stock_analysis(self):
        breaker = breaker_for("sina")
        self.assertEqual(breaker.failure_threshold, 3)
        self.assertEqual(breaker.cooldown_seconds, 300.0)


class BreakerKeyTests(unittest.TestCase):
    def test_urls_key_their_circuits_by_host(self):
        self.assertEqual(
            breaker_key_for_url("https://web.ifzq.gtimg.cn/appstock/app/fqkline/get?param=sh600519,day,,,540,qfq"),
            "web.ifzq.gtimg.cn")
        self.assertEqual(
            breaker_key_for_url("https://push2his.eastmoney.com/api/qt/stock/fflow/daykline/get"),
            "push2his.eastmoney.com")

    def test_a_keyless_url_falls_back_to_the_url_itself(self):
        self.assertEqual(breaker_key_for_url("/relative/path"), "/relative/path")


if __name__ == "__main__":
    unittest.main()
