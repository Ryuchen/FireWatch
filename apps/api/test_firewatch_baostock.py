"""The baostock wire channel: framing, session, symbol mapping and the bar-channel contract."""

from datetime import date, datetime, timedelta
import json
import os
import unittest
import zlib
from unittest.mock import patch

import firewatch_baostock
from firewatch_baostock import (
    CLIENT_VERSION, FIELDS, HEADER_LENGTH, KDATA_REQUEST_TYPE, KDATA_RESPONSE_TYPE,
    LOGIN_TYPE, PER_PAGE, SPLIT, TERMINATOR, WINDOW_DAYS, _Session, ba_symbol, baostock_bars,
)
from firewatch_breaker import breaker_for, reset_breakers
from firewatch_sources import CN

CUTOFF = datetime(2026, 12, 4, 16, 0, tzinfo=CN)


class FakeSocket:
    def __init__(self, replies):
        self.replies = list(replies)
        self.sent = []
        self.closed = False

    def sendall(self, data):
        self.sent.append(data)

    def recv(self, size):
        if self.replies:
            return self.replies.pop(0)
        return b""

    def settimeout(self, value):
        pass

    def close(self):
        self.closed = True


def plain_reply(msg_type, body):
    head = CLIENT_VERSION + SPLIT + msg_type + SPLIT + str(len(body)).zfill(10)
    return (head + body + SPLIT + str(zlib.crc32(head.encode())) + TERMINATOR).encode()


def login_reply(code="0"):
    return plain_reply(LOGIN_TYPE, SPLIT.join((code, "login success" if code == "0" else "bad credentials")))


def compressed_reply(body_arr):
    # The wire convention: the decompressed K-line body ends with a newline the callers strip.
    body = (SPLIT.join(body_arr) + TERMINATOR).encode()
    head = CLIENT_VERSION + SPLIT + KDATA_RESPONSE_TYPE + SPLIT + str(len(body)).zfill(10)
    return head.encode() + zlib.compress(body) + b"<![CDATA[]]>\n"


def kdata_reply(records, code="0"):
    payload = json.dumps({"record": records})
    return compressed_reply([code, "" if code == "0" else "bad code", "query_history_k_data_plus",
                             "anonymous", "1", str(PER_PAGE), payload, "sh.600519", FIELDS,
                             "2026-01-01", "2026-12-04", "d", "2"])


class SessionTests(unittest.TestCase):
    def setUp(self):
        reset_breakers()

    def test_login_frame_shape_and_crc(self):
        sock = FakeSocket([login_reply()])
        with patch.object(firewatch_baostock.socket, "create_connection", return_value=sock):
            session = _Session()
            session.connect()
        raw = sock.sent[0].decode()
        self.assertTrue(raw.endswith(TERMINATOR))
        frame = raw[:-1]
        head = frame[:HEADER_LENGTH]
        parts = head.split(SPLIT)
        self.assertEqual(len(parts), 3)
        self.assertEqual(parts[0], CLIENT_VERSION)
        self.assertEqual(parts[1], LOGIN_TYPE)
        body_len = int(parts[2])
        msg_body = frame[HEADER_LENGTH:HEADER_LENGTH + body_len]
        self.assertEqual(msg_body, SPLIT.join(("login", "anonymous", "123456", "0")))
        self.assertEqual(frame[HEADER_LENGTH + body_len + 1:], str(zlib.crc32((head + msg_body).encode())))
        self.assertTrue(session.logged_in)

    def test_query_body_field_order_and_record_parsing(self):
        records = [["2026-11-20", "sh.600519", "1450.89", "1489.09", "1423.90", "1485.75",
                    "6722940", "9796311852.38"]]
        sock = FakeSocket([login_reply(), kdata_reply(records)])
        with patch.object(firewatch_baostock.socket, "create_connection", return_value=sock):
            session = _Session()
            session.connect()
            result = session.query_kdata("sh.600519", "2026-01-01", "2026-12-04", "d", "2")
        self.assertEqual(result, records)
        raw = sock.sent[1].decode()[:-1]
        head = raw[:HEADER_LENGTH]
        head_arr = head.split(SPLIT)
        self.assertEqual(head_arr[1], KDATA_REQUEST_TYPE)
        body_len = int(head_arr[2])
        arr = raw[HEADER_LENGTH:HEADER_LENGTH + body_len].split(SPLIT)
        self.assertEqual(arr, ["query_history_k_data_plus", "anonymous", "1", str(PER_PAGE),
                               "sh.600519", FIELDS, "2026-01-01", "2026-12-04", "d", "2"])

    def test_protocol_error_code_raises_value_error(self):
        sock = FakeSocket([login_reply(), kdata_reply([], code="10004011")])
        with patch.object(firewatch_baostock.socket, "create_connection", return_value=sock):
            session = _Session()
            session.connect()
            with self.assertRaises(ValueError):
                session.query_kdata("bj.920001", "2026-01-01", "2026-12-04", "d", "2")

    def test_socket_error_reconnects_once_and_succeeds(self):
        records = [["2026-11-20", "sh.600519", "10.0", "11.0", "9.0", "10.5", "1000", "10500"]]
        sock1 = FakeSocket([login_reply()])  # login OK; the query gets EOF -> ConnectionError
        sock2 = FakeSocket([login_reply(), kdata_reply(records)])
        with patch.object(firewatch_baostock.socket, "create_connection",
                          side_effect=[sock1, sock2]) as connect:
            result = firewatch_baostock._fetch_records("sh.600519", "2026-01-01", "2026-12-04", "d", "2")
        self.assertEqual(result, records)
        self.assertEqual(connect.call_count, 2)
        self.assertTrue(sock1.closed)

    def test_three_connection_failures_open_the_breaker(self):
        def dead():
            return FakeSocket([login_reply()])  # login OK; the query gets EOF

        with patch.object(firewatch_baostock.socket, "create_connection",
                          side_effect=[dead() for _ in range(6)]):
            for _ in range(3):
                with self.assertRaises(OSError):
                    firewatch_baostock._fetch_records("sh.600519", "2026-01-01", "2026-12-04", "d", "2")
        self.assertTrue(breaker_for("baostock").is_open())


class BaSymbolTests(unittest.TestCase):
    def test_ba_symbol_maps_sh_and_sz(self):
        self.assertEqual(ba_symbol("sh600519"), "sh.600519")
        self.assertEqual(ba_symbol("sz000001"), "sz.000001")

    def test_ba_symbol_rejects_bj_hk_us_and_bare_codes(self):
        for symbol in ("bj920001", "0700.HK", "AAPL", "600519", "600519.T", "sh60051"):
            self.assertIsNone(ba_symbol(symbol))


class ChannelTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        reset_breakers()

    async def test_rows_are_deduped_sorted_cutoff_filtered_and_validated(self):
        records = [
            ["2026-12-03", "sh.600519", "1450.0", "1490.0", "1440.0", "1485.0", "3000", "4.4e9"],
            ["2026-12-01", "sh.600519", "1450.0", "1460.0", "1440.0", "1455.0", "2000", "2.9e9"],
            ["2026-12-01", "sh.600519", "1450.0", "1460.0", "1440.0", "1455.0", "2000", "2.9e9"],
            ["2026-12-08", "sh.600519", "1450.0", "1460.0", "1440.0", "1455.0", "2000", "2.9e9"],
            ["2026-12-02", "sh.600519", "bad", "1460.0", "1440.0", "1455.0", "2000", "2.9e9"],
            ["2026-12-02", "sh.600519", "1450.0", "1440.0", "1460.0", "1455.0", "2000", "2.9e9"],
            ["2026-12-02", "sh.600519", "1450.0", "1460.0", "1440.0", "1455.0", "-5", "2.9e9"],
            ["2026-12-02"],
        ]
        seen = {}

        def fake_fetch(code, start, end, frequency, adjustflag):
            seen.update(code=code, start=start, end=end, frequency=frequency, adjustflag=adjustflag)
            return records

        with patch.object(firewatch_baostock, "_fetch_records", fake_fetch):
            rows, actual, url = await baostock_bars(None, "sh600519", "day", "qfq", CUTOFF)
        self.assertEqual(actual, "qfq")
        self.assertEqual(url, "baostock://sh.600519")
        self.assertEqual([row["time"][:10] for row in rows], ["2026-12-01", "2026-12-03"])
        self.assertTrue(rows[0]["time"].endswith("+08:00"))
        self.assertEqual(set(rows[0]), {"time", "open", "high", "low", "close", "volume", "amount"})
        self.assertEqual(rows[0]["close"], 1455.0)
        self.assertEqual(rows[0]["volume"], 2000.0)
        self.assertEqual(seen["code"], "sh.600519")
        self.assertEqual(seen["end"], "2026-12-04")
        self.assertEqual(seen["start"], (date(2026, 12, 4) - timedelta(days=WINDOW_DAYS)).isoformat())
        self.assertEqual(seen["frequency"], "d")
        self.assertEqual(seen["adjustflag"], "2")

    async def test_week_and_month_periods_still_request_daily(self):
        seen = {}

        def fake_fetch(code, start, end, frequency, adjustflag):
            seen["frequency"] = frequency
            seen["adjustflag"] = adjustflag
            return []

        with patch.object(firewatch_baostock, "_fetch_records", fake_fetch):
            rows, actual, url = await baostock_bars(None, "sh600519", "week", "raw", CUTOFF)
        self.assertEqual(seen, {"frequency": "d", "adjustflag": "3"})
        self.assertEqual(rows, [])
        self.assertEqual(actual, "raw")
        self.assertEqual(url, "baostock://sh.600519")

    async def test_guards_skip_non_cn_bj_and_bare_symbols(self):
        calls = []

        def fake_fetch(*args):
            calls.append(args)
            return []

        with patch.object(firewatch_baostock, "_fetch_records", fake_fetch):
            for symbol in ("0700.HK", "AAPL", "600519", "bj920001", "600519.T"):
                rows, actual, url = await baostock_bars(None, symbol, "day", "qfq", CUTOFF)
                self.assertEqual((rows, actual, url), ([], None, None))
        self.assertEqual(calls, [])

    async def test_open_breaker_skips_the_query_without_a_call(self):
        breaker = breaker_for("baostock")
        for _ in range(3):
            breaker.record_failure()
        calls = []

        def fake_fetch(*args):
            calls.append(args)
            return []

        with patch.object(firewatch_baostock, "_fetch_records", fake_fetch):
            rows, actual, url = await baostock_bars(None, "sh600519", "day", "qfq", CUTOFF)
        self.assertEqual((rows, actual, url), ([], None, None))
        self.assertEqual(calls, [])

    async def test_protocol_errors_return_empty_without_touching_the_breaker(self):
        def proto_error(*args):
            raise ValueError("baostock query failed: 10004011")

        with patch.object(firewatch_baostock, "_fetch_records", proto_error):
            rows, actual, url = await baostock_bars(None, "sh600519", "day", "qfq", CUTOFF)
        self.assertEqual((rows, actual, url), ([], None, None))
        self.assertEqual(breaker_for("baostock").failures, 0)

    async def test_connection_and_zlib_errors_return_empty(self):
        for exc in (OSError("connection refused"), zlib.error("corrupt")):
            with self.subTest(exc=type(exc).__name__):
                reset_breakers()

                def boom(*args, _exc=exc):
                    raise _exc

                with patch.object(firewatch_baostock, "_fetch_records", boom):
                    rows, actual, url = await baostock_bars(None, "sh600519", "day", "qfq", CUTOFF)
                self.assertEqual((rows, actual, url), ([], None, None))


@unittest.skipUnless(os.getenv("FIREWATCH_BAOSTOCK_LIVE") == "1",
                     "set FIREWATCH_BAOSTOCK_LIVE=1 to probe the wire")
class LiveProbeTests(unittest.IsolatedAsyncioTestCase):
    async def test_sh600519_daily_qfq_sanity(self):
        reset_breakers()
        cutoff = datetime.now(CN)
        rows, actual, url = await baostock_bars(None, "sh600519", "day", "qfq", cutoff)
        self.assertEqual(actual, "qfq")
        self.assertTrue(rows)
        for row in rows:
            self.assertGreater(row["close"], 0)
            self.assertGreaterEqual(row["volume"], 0)
            self.assertLessEqual(row["low"], min(row["open"], row["close"]))
            self.assertGreaterEqual(row["high"], max(row["open"], row["close"]))
        times = [row["time"][:10] for row in rows]
        self.assertEqual(times, sorted(times))
        self.assertLessEqual(times[-1], cutoff.strftime("%Y-%m-%d"))


if __name__ == "__main__":
    unittest.main()
