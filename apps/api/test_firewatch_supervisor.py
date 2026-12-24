"""Supervisor contract: daemon restart with backoff, oneshot completion, cancellation and health exposure."""

import asyncio
import unittest
from unittest.mock import patch

from fastapi.testclient import TestClient

from firewatch_supervisor import Supervisor


class DaemonRestartTest(unittest.TestCase):
    def test_daemon_crashes_then_fails_after_max_restarts(self):
        async def crash():
            raise RuntimeError("boom")

        sup = Supervisor(base_delay=0.01, max_restarts=2)
        sup.add("market", crash)

        async def run():
            await sup.start()
            await asyncio.sleep(0.5)

        asyncio.run(run())
        state = sup.status()[0]
        self.assertEqual(state["state"], "failed")
        self.assertEqual(state["restarts"], 3)
        self.assertIn("RuntimeError", state["last_error"])
        self.assertFalse(sup.healthy)

    def test_restarts_reset_after_stable_run(self):
        attempts = 0

        async def flaky():
            nonlocal attempts
            attempts += 1
            await asyncio.sleep(0.06)
            raise RuntimeError("transient after stable run")

        async def run():
            sup = Supervisor(base_delay=0.005, max_delay=0.01, max_restarts=1, stable_seconds=0.05)
            sup.add("worker", flaky)
            await sup.start()
            await asyncio.sleep(0.3)
            self.assertTrue(sup.healthy)
            self.assertNotEqual(sup.status()[0]["state"], "failed")
            self.assertGreaterEqual(attempts, 4)
            await sup.stop()

        asyncio.run(run())

    def test_daemon_returning_normally_is_treated_as_unexpected_exit(self):
        calls = []

        async def quiet():
            calls.append(1)
            return None

        sup = Supervisor(base_delay=0.01, max_restarts=1)
        sup.add("worker", quiet)

        async def run():
            await sup.start()
            await asyncio.sleep(0.2)

        asyncio.run(run())
        self.assertGreaterEqual(len(calls), 2)
        self.assertEqual(sup.status()[0]["state"], "failed")

    def test_oneshot_completion_is_success_not_restart(self):
        async def once():
            return "done"

        sup = Supervisor()
        sup.add("report-index", once, kind="oneshot")

        async def run():
            await sup.start()
            await asyncio.sleep(0.05)

        asyncio.run(run())
        state = sup.status()[0]
        self.assertEqual(state["state"], "completed")
        self.assertEqual(state["restarts"], 0)
        self.assertTrue(sup.healthy)


class StopTest(unittest.TestCase):
    def test_stop_cancels_daemons_and_is_idempotent(self):
        async def forever():
            await asyncio.sleep(60)

        sup = Supervisor(base_delay=0.01)
        sup.add("market", forever)

        async def run():
            await sup.start()
            await asyncio.sleep(0.05)
            await sup.stop()
            await sup.stop()

        asyncio.run(run())
        self.assertEqual(sup.status()[0]["state"], "stopped")

    def test_cancelled_daemon_is_stopped_not_restarted(self):
        async def forever():
            await asyncio.sleep(60)

        sup = Supervisor(base_delay=0.01, max_restarts=5)
        sup.add("market", forever)

        async def run():
            await sup.start()
            await asyncio.sleep(0.05)
            await sup.stop()

        asyncio.run(run())
        state = sup.status()[0]
        self.assertEqual(state["state"], "stopped")
        self.assertEqual(state["restarts"], 0)


class HealthEndpointTest(unittest.TestCase):
    def test_health_reports_failed_daemon_with_http_200(self):
        from server import app

        async def crash():
            raise RuntimeError("boom")

        sup = Supervisor(base_delay=0.01, max_restarts=1)
        sup.add("market", crash)

        async def settle():
            await sup.start()
            await asyncio.sleep(0.3)

        asyncio.run(settle())
        with TestClient(app) as client:
            app.state.supervisor = sup
            response = client.get("/health")
            self.assertEqual(response.status_code, 200)
            body = response.json()
            self.assertFalse(body["ok"])
            self.assertEqual(body["interval_seconds"], 1)
            self.assertIn("subscribers", body)
            self.assertIn("provider_errors", body)
            self.assertEqual([row["state"] for row in body["background"]], ["failed"])

    def test_health_is_ok_when_all_daemons_run(self):
        from server import app

        with TestClient(app) as client:
            response = client.get("/health")
            self.assertEqual(response.status_code, 200)
            self.assertTrue(response.json()["ok"])
            self.assertTrue(all(row["state"] == "running" for row in response.json()["background"]))


if __name__ == "__main__":
    unittest.main()