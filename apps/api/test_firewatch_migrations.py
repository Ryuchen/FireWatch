"""Migration runner contract: baseline recording, idempotency, transactional rollback and version validation."""

import sqlite3
import unittest

from firewatch_migrations import TRACKING_MIGRATIONS, Migration, apply_migrations


def fresh_db():
    db = sqlite3.connect(":memory:")
    db.execute("CREATE TABLE quotes (symbol TEXT PRIMARY KEY, price REAL)")
    return db


class BaselineTest(unittest.TestCase):
    def test_fresh_db_records_baseline_and_syncs_user_version(self):
        db = fresh_db()
        applied = apply_migrations(db, TRACKING_MIGRATIONS)
        self.assertEqual(applied, [1])
        self.assertEqual(db.execute("SELECT version, name FROM schema_migrations").fetchall(), [(1, "baseline-schema")])
        self.assertEqual(db.execute("PRAGMA user_version").fetchone()[0], 1)

    def test_existing_old_db_keeps_data_and_records_baseline(self):
        db = fresh_db()
        db.execute("INSERT INTO quotes VALUES ('sh600519', 1700.0)")
        db.commit()
        apply_migrations(db, TRACKING_MIGRATIONS)
        self.assertEqual(db.execute("SELECT symbol, price FROM quotes").fetchall(), [("sh600519", 1700.0)])
        self.assertEqual(db.execute("SELECT version FROM schema_migrations").fetchall(), [(1,)])
        self.assertEqual(db.execute("PRAGMA user_version").fetchone()[0], 1)

    def test_rerun_is_idempotent(self):
        db = fresh_db()
        apply_migrations(db, TRACKING_MIGRATIONS)
        self.assertEqual(apply_migrations(db, TRACKING_MIGRATIONS), [])
        self.assertEqual(db.execute("SELECT COUNT(*) FROM schema_migrations").fetchone()[0], 1)


class RollbackTest(unittest.TestCase):
    def test_failed_migration_rolls_back_ddl_and_version_record(self):
        db = fresh_db()

        def failing(db):
            db.execute("ALTER TABLE quotes ADD COLUMN volume INTEGER")
            raise RuntimeError("boom")

        migrations = [Migration(version=1, name="baseline", apply=lambda db: None),
                      Migration(version=2, name="add-volume", apply=failing)]
        with self.assertRaises(RuntimeError):
            apply_migrations(db, migrations)
        columns = [row[1] for row in db.execute("PRAGMA table_info(quotes)")]
        self.assertNotIn("volume", columns)
        self.assertEqual(db.execute("SELECT version FROM schema_migrations").fetchall(), [(1,)])

    def test_rerun_after_fix_applies_pending_migration(self):
        db = fresh_db()

        def failing(db):
            raise RuntimeError("boom")

        migrations = [Migration(version=1, name="baseline", apply=lambda db: None),
                      Migration(version=2, name="add-volume", apply=failing)]
        with self.assertRaises(RuntimeError):
            apply_migrations(db, migrations)
        fixed = [Migration(version=2, name="add-volume", apply=lambda db: db.execute("ALTER TABLE quotes ADD COLUMN volume INTEGER"))]
        applied = apply_migrations(db, fixed)
        self.assertEqual(applied, [2])
        self.assertEqual(db.execute("SELECT version FROM schema_migrations").fetchall(), [(1,), (2,)])
        self.assertEqual(db.execute("PRAGMA user_version").fetchone()[0], 2)


class ValidationTest(unittest.TestCase):
    def test_duplicate_versions_rejected(self):
        db = fresh_db()
        migrations = [Migration(version=1, name="a", apply=lambda db: None),
                      Migration(version=1, name="b", apply=lambda db: None)]
        with self.assertRaises(ValueError):
            apply_migrations(db, migrations)

    def test_out_of_order_versions_rejected(self):
        db = fresh_db()
        migrations = [Migration(version=2, name="b", apply=lambda db: None),
                      Migration(version=1, name="a", apply=lambda db: None)]
        with self.assertRaises(ValueError):
            apply_migrations(db, migrations)


if __name__ == "__main__":
    unittest.main()
