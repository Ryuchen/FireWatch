import os
import tempfile
import time
import unittest
from datetime import datetime
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

from fastapi import HTTPException
from fastapi.testclient import TestClient

from firewatch_tracking import TrackingStore, next_run
from server import app


def epoch(value):
    return int(datetime.fromisoformat(value + "+08:00").timestamp())


def body():
    return {"request_id": str(uuid4()), "question": "/选股 比较 PCB 板块",
            "symbols": ["sz002815"], "skill_version": "1.0", "trading_date": "2026-01-02",
            "frequency": "weekdays", "time": "15:30", "sources": {"quotes": False, "intraday": False}}


class TrackingTests(unittest.TestCase):
    def test_weekdays_and_weekly_slots_use_shanghai_time(self):
        friday = epoch("2026-01-02T15:30")
        self.assertEqual(next_run({"frequency": "weekdays", "time": "15:30"}, friday), epoch("2026-01-05T15:30"))
        weekly = {"frequency": "weekly", "weekday": 4, "time": "15:30"}
        self.assertEqual(next_run(weekly, friday - 60), friday)
        self.assertEqual(next_run(weekly, friday), epoch("2026-01-09T15:30"))

    def test_restart_claims_one_overdue_slot_and_records_interruption(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "tracking.db"
            store = TrackingStore(path)
            job = store.create("install", "account1", body(), epoch("2026-01-02T18:00"))
            store.close()
            other = TrackingStore(path)
            try:
                now = epoch("2026-01-08T18:00")
                run, _ = other.claim(now)
                self.assertIsNone(other.claim(now))
                active = other.history("install", "account1", job["id"], None)["runs"][0]
                self.assertEqual((active["id"], active["trigger"], active["due_at"]),
                                 (run, "scheduled", "2026-01-05T15:30:00+08:00"))
                next_slot = other.list("install", "account1")[0]["next_at"]
                self.assertEqual(next_slot, "2026-01-09T15:30:00+08:00")
                self.assertIsNone(other.claim(now + 121))
                self.assertEqual(other.history("install", "account1", job["id"], None)["runs"][0]["status"], "interrupted")
            finally:
                other.close()

    def test_queued_run_cannot_duplicate_and_another_account_is_isolated(self):
        store = TrackingStore(":memory:")
        try:
            job = store.create("install", "account1", body(), epoch("2026-01-02T18:00"))
            now = epoch("2026-01-03T12:00")
            store.enqueue("install", "account1", job["id"], now)
            with self.assertRaises(HTTPException) as duplicate:
                store.enqueue("install", "account1", job["id"], now)
            self.assertEqual(duplicate.exception.status_code, 409)
            self.assertEqual(store.list("other browser", "account1"), [])
            self.assertEqual(store.list("install", "account2"), [])
            store.delete_account("install", "account1")
            self.assertIsNone(store.claim(now))
        finally:
            store.close()

    def test_api_worker_keeps_original_scope_and_distinguishes_stale_data(self):
        queries = []

        async def evidence(research, client, symbols, sources):
            queries.append((symbols, sources))
            return [{"symbol": "sz002815", "daily_date": "2026-01-05", "daily_adjustment": "raw",
                     "daily_source": "https://ifzq.gtimg.cn/appstock/app/fqkline/get",
                     "breakout": {"latest": {"relative_volume": 1.5, "volume_confirmed": True,
                                             "close_breakout": True, "close": 11, "prior_high": 10}}}]

        headers = {"X-FireWatch-Client": str(uuid4())}
        path = "/api/tracking/tasks"
        with patch.dict(os.environ, {"FIREWATCH_TRACKING_DB": ":memory:"}), patch(
            "firewatch_chat.Research.evidence", evidence
        ), TestClient(app, headers=headers) as client:
            payload = body()
            payload["plan"] = {"depth": "light", "criteria": {"min_rvol": 1.6}}
            created = client.post(path, params={"account": "book"}, json=payload)
            self.assertEqual(created.status_code, 201, created.text)
            job = created.json()["id"]
            self.assertEqual(client.post(path, params={"account": "book"}, json=payload).json()["id"], job)
            self.assertEqual(client.get(path, params={"account": "other"}).json(), [])
            self.assertEqual(client.get(path, params={"account": "book"}, headers={"Origin": "https://example.test"}).status_code, 403)
            edited = client.patch(f"{path}/{job}", params={"account": "book"},
                                  json={"enabled": False, "frequency": "weekly", "time": "16:30", "weekday": 3})
            self.assertEqual(edited.json()["schedule"]["time"], "16:30")
            self.assertIsNone(edited.json()["next_at"])

            history = f"{path}/{job}/runs"
            for expected in ("done", "stale"):
                self.assertEqual(client.post(history, params={"account": "book"}, json={}).status_code, 202)
                for _ in range(80):
                    newest = client.get(history, params={"account": "book"}).json()["runs"][0]
                    if newest["status"] not in ("queued", "running"):
                        break
                    time.sleep(.01)
                self.assertEqual(newest["status"], expected, newest)
                self.assertTrue(newest["has_result"])
                result = client.get(f"{history}/{newest['id']}", params={"account": "book"}).json()["result"]
                self.assertEqual(result["artifact"]["rows"][0]["symbol"], "sz002815")
                self.assertEqual(result["artifact"]["plan"], payload["plan"])
                self.assertEqual(result["artifact"]["selection"]["fail"], 1)
                self.assertEqual(result["scope"], "跟踪原股票池")
            self.assertTrue(client.patch(f"{path}/{job}", params={"account": "book"}, json={"enabled": True}).json()["enabled"])
            self.assertEqual(client.request("DELETE", path, params={"account": "book"}, json={}).status_code, 200)
            self.assertEqual(client.get(history, params={"account": "book"}).status_code, 404)
        self.assertEqual([query[0] for query in queries], [["sz002815"], ["sz002815"]])
        self.assertTrue(all(query[1].daily and not query[1].quotes and not query[1].intraday for query in queries))
