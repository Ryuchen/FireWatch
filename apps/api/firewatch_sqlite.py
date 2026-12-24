"""Thread-safe shared SQLite connection for FastAPI event-loop and worker-thread access.

``TrackingStore`` shares one physical SQLite connection across stores and across main-thread
synchronous test calls and worker-thread route handlers. This proxy serializes access with
one reentrant lock using only symmetric acquire/release pairs:

- Single statements (``execute``, ``executemany``, ``commit``) hold the lock only for that call
  and release it in ``finally`` (or ``with self._lock``), never based on ``in_transaction``
  state, so implicit transactions can never leak a lock into a thread-pool worker.
- ``with db:`` blocks hold the lock across the lexical block via ``__enter__``/``__exit__``
  pairs, which Python guarantees run on the same thread; ``__exit__`` always releases in
  ``finally`` after committing or rolling back through the underlying connection.
- Query results are materialized before releasing the lock so buffered rows are unaffected
  by other threads running later statements on the same physical cursor connection.
"""

import sqlite3
import threading


class SharedConnection:
    """Connection-compatible proxy guarding one physical sqlite3 connection."""

    _OWN = {"_conn", "_lock", "_closed"}

    def __init__(self, path):
        object.__setattr__(self, "_conn", sqlite3.connect(path, timeout=30, check_same_thread=False))
        self._conn.row_factory = sqlite3.Row
        object.__setattr__(self, "_lock", threading.RLock())
        object.__setattr__(self, "_closed", False)
        self._conn.execute("PRAGMA busy_timeout=30000")

    def __enter__(self):
        self._lock.acquire()
        return self

    def __exit__(self, exc_type, exc, tb):
        try:
            return self._conn.__exit__(exc_type, exc, tb)
        finally:
            self._lock.release()

    def execute(self, sql, parameters=()):
        with self._lock:
            cur = self._conn.execute(sql, parameters)
            return _BufferedCursor(cur.fetchall(), cur.rowcount, cur.lastrowid, cur.description)

    def executemany(self, sql, seq_of_parameters):
        with self._lock:
            cur = self._conn.executemany(sql, seq_of_parameters)
            return _BufferedCursor([], cur.rowcount, cur.lastrowid, None)

    def executescript(self, script):
        with self._lock:
            return self._conn.executescript(script)

    def commit(self):
        with self._lock:
            self._conn.commit()

    def rollback(self):
        with self._lock:
            self._conn.rollback()

    def close(self):
        with self._lock:
            if self._closed:
                return
            self._closed = True
            self._conn.close()

    def __getattr__(self, name):
        if name in SharedConnection._OWN:
            raise AttributeError(name)
        return getattr(self._conn, name)

    def __setattr__(self, name, value):
        if name in SharedConnection._OWN:
            object.__setattr__(self, name, value)
        else:
            setattr(self._conn, name, value)


class _BufferedCursor:
    """Materialized query result so rows survive after the shared lock is released."""

    def __init__(self, rows, rowcount, lastrowid, description):
        self._rows = list(rows)
        self.rowcount = rowcount
        self.lastrowid = lastrowid
        self.description = description
        self._pos = 0

    def fetchone(self):
        if self._pos >= len(self._rows):
            return None
        row = self._rows[self._pos]
        self._pos += 1
        return row

    def fetchall(self):
        out = self._rows[self._pos:]
        self._pos = len(self._rows)
        return list(out)

    def fetchmany(self, size=1):
        out = self._rows[self._pos:self._pos + size]
        self._pos += len(out)
        return list(out)

    def __iter__(self):
        return iter(self._rows)
