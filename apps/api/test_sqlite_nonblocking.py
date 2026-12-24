"""Event-loop non-blocking SQLite route tests and cross-thread transaction stress tests."""

import os

os.environ.setdefault("FIREWATCH_TRACKING_DB", ":memory:")

import tempfile
import threading
import time
import unittest
from uuid import uuid4

from fastapi.testclient import TestClient

from firewatch_migrations import TRACKING_MIGRATIONS, apply_migrations
from firewatch_sqlite import SharedConnection
from server import app


class RealEventLoopIsolationTests(unittest.TestCase):
    def test_tracking_list_db_call_off_event_loop(self):
        with TestClient(app) as client:
            store = client.app.state.tracking.store
            original = store.list
            entered = threading.Event()
            failures = []

            def slow_list(*args, **kwargs):
                entered.set()
                time.sleep(0.6)
                return original(*args, **kwargs)

            def call_slow():
                try:
                    r = client.get("/api/tracking/tasks", headers={"x-firewatch-client": str(uuid4())},
                                   params={"account": "nonblocking-probe"})
                    if r.status_code != 200:
                        failures.append(r.text[:200])
                except Exception as exc:
                    failures.append(str(exc))

            store.list = slow_list
            thread = threading.Thread(target=call_slow)
            try:
                thread.start()
                self.assertTrue(entered.wait(timeout=2), "slow route never entered store.list")
                start = time.perf_counter()
                health = client.get("/health", timeout=3)
                elapsed = time.perf_counter() - start
                thread.join(timeout=5)
                self.assertEqual(health.status_code, 200)
                self.assertEqual(failures, [], str(failures))
                self.assertLess(elapsed, 0.4, f"/health took {elapsed:.3f}s during 0.6s DB sleep")
            finally:
                store.list = original

    def test_paper_snapshot_db_call_off_event_loop(self):
        with TestClient(app) as client:
            paper = client.app.state.paper
            original = paper.snapshot
            entered = threading.Event()
            failures = []

            def slow_snapshot(*args, **kwargs):
                entered.set()
                time.sleep(0.6)
                return original(*args, **kwargs)

            def call_slow():
                try:
                    r = client.get("/api/paper", headers={"x-firewatch-client": str(uuid4())},
                                   params={"account": "nonblocking-probe"})
                    if r.status_code != 200:
                        failures.append(r.text[:200])
                except Exception as exc:
                    failures.append(str(exc))

            paper.snapshot = slow_snapshot
            thread = threading.Thread(target=call_slow)
            try:
                thread.start()
                self.assertTrue(entered.wait(timeout=2), "paper snapshot slow wrapper never entered")
                start = time.perf_counter()
                health = client.get("/health", timeout=3)
                elapsed = time.perf_counter() - start
                thread.join(timeout=5)
                self.assertEqual(health.status_code, 200)
                self.assertEqual(failures, [], str(failures))
                self.assertLess(elapsed, 0.4, f"/health took {elapsed:.3f}s during paper 0.6s DB sleep")
            finally:
                paper.snapshot = original


class TransactionStressTests(unittest.TestCase):
    def _run_stress(self, path):
        db = SharedConnection(path)
        db.executescript("CREATE TABLE stress_t(id INTEGER PRIMARY KEY, tag TEXT NOT NULL);")
        errors = []
        threads_n, rounds = 12, 40
        expected = threads_n * rounds

        def worker(wid):
            for r in range(rounds):
                mode = r % 4
                try:
                    if mode == 0:
                        with db:
                            db.execute("INSERT INTO stress_t(tag) VALUES(?)", (f"w{wid}",))
                            db.execute("INSERT INTO stress_t(tag) VALUES(?)", (f"w{wid}_extra",))
                            db.execute("DELETE FROM stress_t WHERE tag=?", (f"w{wid}_extra",))
                    elif mode == 1:
                        with db:
                            db.execute("INSERT INTO stress_t(tag) VALUES(?)", (f"w{wid}",))
                    elif mode == 2:
                        with db:
                            db.execute("BEGIN IMMEDIATE")
                            db.execute("INSERT INTO stress_t(tag) VALUES(?)", (f"w{wid}",))
                    else:
                        with db:
                            db.execute("INSERT INTO stress_t(tag) VALUES(?)", (f"w{wid}_rollback",))
                            db.rollback()
                        with db:
                            db.execute("INSERT INTO stress_t(tag) VALUES(?)", (f"w{wid}",))
                    row = db.execute("SELECT count(*) FROM stress_t WHERE tag=?", (f"w{wid}",)).fetchone()
                    assert row is not None
                except Exception as exc:
                    errors.append(f"{wid}:{r}:{type(exc).__name__}:{exc}")
                    try:
                        db.rollback()
                    except Exception:
                        pass

        threads = [threading.Thread(target=worker, args=(i,)) for i in range(threads_n)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=20)
        alive = sum(1 for t in threads if t.is_alive())
        total = db.execute("SELECT count(*) FROM stress_t").fetchone()[0]
        self.assertEqual(alive, 0, "worker thread deadlocked")
        self.assertEqual(errors, [], "\n".join(errors[:5]))
        self.assertEqual(total, expected)
        db.close()

    def test_memory_database_concurrent_transactions(self):
        self._run_stress(":memory:")

    def test_file_wal_database_concurrent_transactions(self):
        with tempfile.TemporaryDirectory() as directory:
            self._run_stress(os.path.join(directory, "stress.sqlite3"))

    def test_migration_runner_bare_begin_commit_does_not_leak_lock(self):
        db = SharedConnection(":memory:")
        apply_migrations(db, TRACKING_MIGRATIONS)
        # Immediately exercise cross-thread acquisition with a hard timeout to detect leaked holds.
        outcome = {}

        def other_thread_read():
            outcome["count"] = db.execute("SELECT count(*) FROM schema_migrations").fetchone()[0]

        t = threading.Thread(target=other_thread_read)
        t.start()
        t.join(timeout=2)
        self.assertFalse(t.is_alive(), "migration BEGIN+commit leaked connection lock")
        self.assertEqual(outcome.get("count"), 1)
        db.close()


if __name__ == "__main__":
    unittest.main()
