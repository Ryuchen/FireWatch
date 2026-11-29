from datetime import datetime, timezone
from io import BytesIO
import unittest

from openpyxl import Workbook

from firewatch_regional import closed_rows, jpx_records, krx_records, regional_quote, regional_result, sgx_records
from firewatch_sources import market_for, normalize, parse_tencent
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
