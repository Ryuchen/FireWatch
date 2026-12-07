from datetime import datetime, timezone
from io import BytesIO
import unittest

import httpx
from openpyxl import Workbook

from firewatch_breaker import reset_breakers
from firewatch_chat import Research
from firewatch_regional import closed_rows, jpx_records, krx_records, regional_quote, regional_result, sgx_records
from firewatch_sources import CN, market_for, normalize, parse_tencent
from firewatch_universe import scope


class RegionalMarketsTests(unittest.TestCase):
    def test_reference_formats_keep_market_and_industry_in_the_profile(self):
        book = Workbook()
        book.active.append(["Effective Date", "Local Code", "Name (English)", "Section/Products", "Code",
                            "Industry", "Code", "Sector"])
        book.active.append([20261127, "285A", "Kioxia", "Prime Market (Domestic)", "3650", "Electrical Appliances",
                            "4", "Electrical & Precision Instruments"])
        payload = BytesIO()
        book.save(payload)
        (jp, profile), = jpx_records(payload.getvalue())
        self.assertEqual(jp[0], "285A.T")
        self.assertEqual(profile["hy2"], ("Electrical Appliances",))

        korea = ('<table><tr><th>회사명</th><th>시장구분</th><th>종목코드</th><th>업종</th></tr>'
                 '<tr><td>삼성전자</td><td>유가</td><td>005930</td><td>전자</td><td></td><td></td>'
                 '<td></td><td></td><td></td><td>경기도</td></tr></table>')
        (kr, profile), = krx_records(korea.encode("cp949"))
        self.assertEqual(kr[0], "005930.KS")
        self.assertEqual(profile["dy"], ("경기도",))

        (sg, profile), = sgx_records({"data": {"prices": [{"nc": "D05", "n": "DBS", "type": "stocks",
                                                             "cur": "SGD", "m": "MAINBOARD"}]}})
        self.assertEqual(sg[0], "D05.SI")
        self.assertEqual(profile["market"], ("主板",))

    def test_tencent_japan_and_korea_use_correct_market_and_reported_symbol(self):
        fields = [""] * 35
        fields[1:7] = ["Samsung", "005930.KS", "179100", "171300", "171200", "15178936"]
        fields[30] = "2026-11-27 14:30:04"
        fields[33:35] = ["179900", "169000"]
        data = parse_tencent('v_kr005930="' + "~".join(fields) + '";', ["005930.KS", "005930.KQ"])
        self.assertEqual(set(data), {"005930.KS"})
        self.assertEqual(data["005930.KS"]["currency"], "KRW")
        self.assertEqual(data["005930.KS"]["as_of"], "2026-11-27T06:30:04+00:00")
        self.assertEqual(market_for(normalize("T")), "US")

    def test_research_scope_does_not_mistake_korean_codes_for_a_shares(self):
        symbols, *_ = scope("比较 7203.T、005930.KS 和 D05.SI", [], lambda _: None)
        self.assertEqual(symbols, ["7203.T", "005930.KS", "D05.SI"])

    def test_single_session_index_snapshot_without_currency(self):
        stamp = int(datetime(2020, 11, 27, 5, tzinfo=timezone.utc).timestamp())
        result = {"meta": {"symbol": "^NKVI.OS", "regularMarketPrice": 29, "regularMarketTime": stamp,
                           "chartPreviousClose": 31}, "timestamp": [stamp],
                  "indicators": {"quote": [{"open": [32], "high": [33], "low": [28], "close": [29], "volume": [0]}]}}
        payload = {"chart": {"result": [result]}}
        quote = regional_quote(payload, "NKVI.JP")
        self.assertEqual((quote["previous_close"], quote["high"], quote["currency"]), (31, 33, "JPY"))
        result["meta"]["chartPreviousClose"] = float("nan")
        with self.assertRaises(ValueError):
            regional_quote(payload, "NKVI.JP")

    def test_regional_history_rejects_wrong_symbol_and_incomplete_session(self):
        stamps = [int(datetime(2026, 11, day, 1, tzinfo=timezone.utc).timestamp()) for day in (26, 27)]
        result = {"meta": {"symbol": "7203.T"}, "timestamp": stamps,
                  "indicators": {"quote": [{"open": [10, 10], "high": [12, 12], "low": [9, 9],
                                            "close": [11, 11], "volume": [100, 100]}]}}
        payload = {"chart": {"result": [result]}}
        rows = closed_rows(regional_result(payload, "7203.T"), "7203.T", datetime(2026, 11, 27, 5, tzinfo=timezone.utc))
        self.assertEqual([row["date"] for row in rows], ["2026-11-26"])
        with self.assertRaises(ValueError):
            regional_result(payload, "005930.KS")


class RegionalDailyFallbackTests(unittest.IsolatedAsyncioTestCase):
    """Yahoo is the only free regional daily source; tencent's fqkline codes jp/kr symbols."""

    def setUp(self):
        reset_breakers()

    @staticmethod
    def _yahoo_chart(symbol, *, timestamp=(), **fields):
        quote = {key: list(values) for key, values in fields.items()} or \
            {key: [] for key in ("open", "high", "low", "close", "volume")}
        return httpx.Response(200, json={"chart": {"result": [{
            "meta": {"symbol": symbol}, "timestamp": list(timestamp),
            "indicators": {"quote": [quote]}}]}})

    @staticmethod
    def _tencent_day(code, day="2026-12-04"):
        return httpx.Response(200, json={"data": {code: {"day": [
            [day, "3000.0", "2978.0", "3019.0", "2969.0", "12345678"]]}}})

    async def test_jp_daily_degrades_to_tencent_when_yahoo_has_nothing(self):
        seen = []

        def upstream(request):
            seen.append(request.url.host)
            if request.url.host.endswith("yahoo.com"):
                return self._yahoo_chart("7203.T")
            return self._tencent_day("jp7203")

        research = Research(None)
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            rows, basis = await research.daily(client, "7203.T", datetime(2026, 12, 7, 9, 0, tzinfo=CN))
        self.assertEqual(basis, "raw")
        self.assertEqual(rows[0]["date"], "2026-12-04")
        self.assertTrue(any("ifzq" in host for host in seen), seen)

    async def test_sg_stays_yahoo_only_and_reports_empty(self):
        # tencent answers "param error" for sgD05 — no cheap second source exists.
        def upstream(request):
            return self._yahoo_chart("D05.SI")

        research = Research(None)
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            rows, basis = await research.daily(client, "D05.SI", datetime(2026, 12, 7, 9, 0, tzinfo=CN))
        self.assertEqual((rows, basis), ([], "raw"))

    async def test_sg_hard_failure_still_raises_without_a_tencent_attempt(self):
        # SG keeps its single source: a 429 must surface (the route answers 502), not
        # silently degrade to an empty chart.
        def upstream(request):
            return httpx.Response(429)

        research = Research(None)
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            with self.assertRaises(httpx.HTTPStatusError):
                await research.daily(client, "D05.SI", datetime(2026, 12, 7, 9, 0, tzinfo=CN))

    async def test_yahoo_success_never_touches_tencent(self):
        stamp = int(datetime(2026, 12, 4, 12, 0, tzinfo=timezone.utc).timestamp())
        seen = []

        def upstream(request):
            seen.append(request.url.host)
            return self._yahoo_chart("7203.T", timestamp=[stamp], open=[3000.0], high=[3019.0],
                                     low=[2969.0], close=[2978.0], volume=[12345678])

        research = Research(None)
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            rows, basis = await research.daily(client, "7203.T", datetime(2026, 12, 7, 9, 0, tzinfo=CN))
        self.assertEqual((rows, basis), ([{"date": "2026-12-04", "open": 3000.0, "high": 3019.0,
                                           "low": 2969.0, "close": 2978.0, "volume": 12345678}], "raw"))
        self.assertFalse(any("ifzq" in host for host in seen), seen)


class RegionalDataRetryTests(unittest.IsolatedAsyncioTestCase):
    """regional_data wraps _get in a predicate retry: a RequestError or 5xx retries once, a 4xx surfaces."""

    def setUp(self):
        reset_breakers()

    async def test_4xx_status_surfaces_without_retry(self):
        calls = []

        def upstream(request):
            calls.append(request.url.host)
            return httpx.Response(429)

        research = Research(None)
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            with self.assertRaises(httpx.HTTPStatusError):
                await research.regional_data(client, "7203.T", "2y")
        self.assertEqual(len(calls), 1)

    async def test_request_error_retries_once_then_succeeds(self):
        calls = []

        def upstream(request):
            calls.append(request.url.host)
            if len(calls) == 1:
                raise httpx.ConnectError("connection reset")
            return httpx.Response(200, json={"chart": {"result": [{
                "meta": {"symbol": "7203.T"}, "timestamp": [],
                "indicators": {"quote": [{"open": [], "high": [], "low": [], "close": [], "volume": []}]}}]}})

        research = Research(None)
        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            payload = await research.regional_data(client, "7203.T", "2y")
        self.assertEqual(len(calls), 2)
        self.assertIn("chart", payload)
