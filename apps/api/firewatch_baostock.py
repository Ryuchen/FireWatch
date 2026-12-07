"""Baostock CN bars: a dependency-free client for the public-api.baostock.com wire protocol.

FireWatch's dependency policy pins the backend to fastapi/httpx/openpyxl/PyYAML/uvicorn, and the
baostock package itself requires pandas, so this module speaks the TCP protocol directly:

* a message is a 21-byte header ("00.9.40" \\1 msg-type \\1 zero-padded body length), the
  \\1-separated body, then \\1 + crc32(header+body) + "\\n";
* K-line Plus answers arrive zlib-compressed under message type 96, and the decompressed body
  ends with a newline the callers strip;
* anonymous login is accepted (user "anonymous", password "123456").

Verified live on 2026-12-07: sh.600519 daily qfq matched the Tencent feed row for row
(2026-12-04 close 1513.00); volumes are share counts (amount/volume ~= close), the same
convention Sina uses, so no lot scaling is applied. Baostock rejects BJ codes (sh/sz only)
and rejects the preclose field on weekly frequency, so the channel always requests daily bars
and lets rollup() aggregate — week/month callers get the same rows.

The session is a blocking socket serialised by a module lock; every query runs through
asyncio.to_thread. The shared circuit breaker guards it: three consecutive connection
failures open the "baostock" circuit for the standard cooldown instead of letting a warehouse
backfill burn an 8-second timeout per page. Protocol-level answers (unknown code, rejected
frequency) are ValueError and do not count as feed failures — the server replied.
"""

import asyncio
import json
import socket
import threading
import zlib
from datetime import datetime, timedelta
from math import isfinite

from firewatch_breaker import breaker_for
from firewatch_sources import cnkey, exchange_timezone

HOST = "public-api.baostock.com"
PORT = 10030
CLIENT_VERSION = "00.9.40"
SPLIT = "\1"
TERMINATOR = "\n"
HEADER_LENGTH = 21
LOGIN_TYPE = "00"
KDATA_REQUEST_TYPE = "95"
KDATA_RESPONSE_TYPE = "96"
LOGIN_USER = "anonymous"
LOGIN_PASSWORD = "123456"
FIELDS = "date,code,open,high,low,close,volume,amount"
PER_PAGE = 2000
WINDOW_DAYS = 1095  # ~3 years: the warehouse backfill horizon fits in one page
TIMEOUT = 8.0


class _Session:
    """Blocking baostock wire session; one instance, serialised by the module lock."""

    def __init__(self, host=HOST, port=PORT, timeout=TIMEOUT):
        self.host = host
        self.port = port
        self.timeout = timeout
        self.socket = None
        self.logged_in = False

    def connect(self):
        self.close()
        self.socket = socket.create_connection((self.host, self.port), self.timeout)
        self.socket.settimeout(self.timeout)
        body = SPLIT.join(("login", LOGIN_USER, LOGIN_PASSWORD, "0"))
        arr = self._exchange(LOGIN_TYPE, body).split(SPLIT)
        if arr[0] != "0":
            detail = arr[1][:60] if len(arr) > 1 else "unknown error"
            self.close()
            raise ConnectionError(f"baostock login failed: {arr[0]} {detail}")
        self.logged_in = True

    def close(self):
        sock, self.socket = self.socket, None
        self.logged_in = False
        if sock is not None:
            try:
                sock.close()
            except OSError:
                pass

    def _exchange(self, msg_type, body):
        """Send one message, read one reply, return the body without header and trailing newline."""
        head = CLIENT_VERSION + SPLIT + msg_type + SPLIT + str(len(body)).zfill(10)
        head_body = head + body
        payload = head_body + SPLIT + str(zlib.crc32(head_body.encode())) + TERMINATOR
        self.socket.sendall(payload.encode())
        buf = b""
        while not buf.endswith(TERMINATOR.encode()):
            chunk = self.socket.recv(65536)
            if not chunk:
                raise ConnectionError("baostock closed the connection")
            buf += chunk
        head_text = buf[:HEADER_LENGTH].decode()
        head_arr = head_text.split(SPLIT)
        if head_arr[1] == KDATA_RESPONSE_TYPE:
            inner = int(head_arr[2])
            text = head_text + zlib.decompress(buf[HEADER_LENGTH:HEADER_LENGTH + inner]).decode()
        else:
            text = buf.decode()
        return text[HEADER_LENGTH:-1]

    def query_kdata(self, code, start, end, frequency="d", adjustflag="3"):
        body = SPLIT.join(("query_history_k_data_plus", LOGIN_USER, "1", str(PER_PAGE),
                           code, FIELDS, start, end, frequency, adjustflag))
        arr = self._exchange(KDATA_REQUEST_TYPE, body).split(SPLIT)
        if arr[0] != "0":
            detail = arr[1][:80] if len(arr) > 1 else "unknown error"
            raise ValueError(f"baostock query failed: {arr[0]} {detail}")
        if len(arr) < 7 or not arr[6].strip():
            return []
        return json.loads(arr[6]).get("record") or []


_session = _Session()
_lock = threading.Lock()


def _fetch_records(code, start, end, frequency, adjustflag):
    """Blocking query with one reconnect; runs in a worker thread under the module lock."""
    breaker = breaker_for("baostock")
    with _lock:
        for attempt in (0, 1):
            try:
                if _session.socket is None or not _session.logged_in:
                    _session.connect()
                records = _session.query_kdata(code, start, end, frequency, adjustflag)
                breaker.record_success()
                return records
            except ValueError:
                # Protocol-level answer (unknown code, rejected frequency): the server is
                # alive, so the breaker must not count it as a feed failure.
                raise
            except (OSError, ConnectionError):
                _session.close()
                if attempt:
                    breaker.record_failure()
                    raise


def ba_symbol(symbol):
    """sh600519 -> sh.600519; BJ codes, HK/US symbols and bare codes -> None."""
    if len(symbol) == 8 and symbol[:2] in ("sh", "sz") and symbol[2:].isdigit():
        return symbol[:2] + "." + symbol[2:]
    return None


def _parse_records(records, end_day, symbol):
    """Wire records -> warehouse-shaped rows: tz-aware midnight stamps, share volumes, deduped, sorted."""
    zone = exchange_timezone(symbol)
    rows = {}
    for record in records or []:
        if not isinstance(record, (list, tuple)) or len(record) < 8:
            continue
        try:
            at = datetime.fromisoformat(str(record[0])[:10]).replace(tzinfo=zone)
            opening, high, low, close, volume, amount = (
                float(record[index]) for index in (2, 3, 4, 5, 6, 7))
        except (TypeError, ValueError):
            continue
        fields = (opening, high, low, close, volume, amount)
        if not all(isfinite(value) for value in fields) or min(opening, low, close) <= 0:
            continue
        if low > min(opening, close) or high < max(opening, close) or volume < 0 or amount < 0:
            continue
        if at.date() > end_day:
            continue
        rows[at] = dict(time=at.isoformat(), open=opening, high=high, low=low, close=close,
                        volume=volume, amount=amount)
    return [rows[key] for key in sorted(rows)]


async def baostock_bars(client, symbol, period, adjustment, cutoff, limit=1023):
    """CN sh/sz daily bars over baostock's TCP protocol; volumes are share counts, qfq native.

    BAR_CHANNELS contract: (rows, actual, url); actual echoes the requested basis so page()'s
    `actual == basis` gate and daily_fallback's passes work unchanged. period is ignored —
    every query requests daily bars and rollup() aggregates week/month.
    """
    code = ba_symbol(symbol) if cnkey(symbol) else None
    if code is None:
        return [], None, None
    if breaker_for("baostock").is_open():
        return [], None, None
    end_day = cutoff.date() if isinstance(cutoff, datetime) else cutoff
    start_day = end_day - timedelta(days=WINDOW_DAYS)
    adjustflag = "2" if adjustment == "qfq" else "3"
    try:
        records = await asyncio.to_thread(_fetch_records, code, start_day.isoformat(),
                                          end_day.isoformat(), "d", adjustflag)
    except (OSError, ValueError, KeyError, IndexError, TypeError, AttributeError, zlib.error):
        return [], None, None
    rows = _parse_records(records, end_day, symbol)
    return rows, adjustment, f"baostock://{code}"
