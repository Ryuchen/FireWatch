"""Versioned schema migrations for the tracking database.

The tracking.sqlite3 baseline is created idempotently by each store's
CREATE TABLE IF NOT EXISTS statements; this runner records that baseline as
migration version 1 and applies any newer ordered migrations on top of it.
Each migration runs inside its own transaction: a failure rolls the whole step
back and leaves schema_migrations untouched, so a rerun resumes from the same
point. Older databases that already carry the baseline tables pass through
unchanged — the baseline migration is a no-op recorded in schema_migrations —
so repeated startup never fails and never re-runs ALTERs. PRAGMA user_version
is synced to the highest applied version after every run.
"""

import sqlite3
import time
from dataclasses import dataclass
from typing import Callable


@dataclass(frozen=True)
class Migration:
    """One ordered schema step; versions must be unique and strictly increasing."""

    version: int
    name: str
    apply: Callable[[sqlite3.Connection], None]


def _ensure_schema_table(db):
    db.execute("""CREATE TABLE IF NOT EXISTS schema_migrations (
        version INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        applied_at INTEGER NOT NULL)""")


def applied_versions(db):
    """Versions already recorded in schema_migrations."""
    _ensure_schema_table(db)
    return {row[0] for row in db.execute("SELECT version FROM schema_migrations")}


def sync_user_version(db):
    """PRAGMA user_version mirrors the highest applied migration version."""
    rows = db.execute("SELECT MAX(version) FROM schema_migrations").fetchall()
    latest = rows[0][0] or 0
    db.execute(f"PRAGMA user_version = {int(latest)}")


def apply_migrations(db, migrations):
    """Apply migrations in the given order, skipping already-applied versions.

    Versions must be unique and strictly increasing; duplicates or out-of-order
    input raise ValueError. Each pending migration runs inside a BEGIN IMMEDIATE
    transaction: any exception rolls that step back entirely (including its DDL)
    and no version record is written, so rerunning resumes cleanly.
    """
    versions = [m.version for m in migrations]
    if len(set(versions)) != len(versions):
        raise ValueError("duplicate migration versions")
    if versions != sorted(versions):
        raise ValueError("migrations must be listed in strictly increasing version order")
    applied = applied_versions(db)
    for migration in migrations:
        if migration.version in applied:
            continue
        if db.in_transaction:
            db.commit()
        db.execute("BEGIN IMMEDIATE")
        try:
            migration.apply(db)
            db.execute("INSERT INTO schema_migrations (version, name, applied_at) VALUES (?, ?, ?)",
                       (migration.version, migration.name, int(time.time())))
        except Exception:
            db.rollback()
            raise
        db.commit()
    sync_user_version(db)
    return [m.version for m in migrations if m.version not in applied]


def _baseline_noop(db):
    """The baseline schema is created idempotently by the stores themselves."""


TRACKING_MIGRATIONS = [Migration(version=1, name="baseline-schema", apply=_baseline_noop)]
