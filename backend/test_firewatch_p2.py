"""P2 capabilities: numeric fundamentals, US disclosures, limit pools, and the trading calendar."""

import asyncio
import json
import tempfile
import unittest
from datetime import date, datetime
from pathlib import Path
from types import SimpleNamespace

import httpx
from fastapi import HTTPException

from firewatch_breaker import reset_breakers
from firewatch_data import GATES
from firewatch_edgar import edgar_filings, parse_cik, parse_filings, parse_search
from firewatch_financial_series import (eastmoney_series, financial_series, parse_guide_line,
                                        parse_series, report_period, sina_series)
from firewatch_market import MarketResearch, calendar_route, fundamentals_route, pool_route
from firewatch_pool import eastmoney_pool, parse_pool
from firewatch_sources import CN, now
from firewatch_warehouse import WarehouseStore

CUTOFF = datetime(2026, 12, 2, 12, 0, tzinfo=CN)


def fake_state(client=None, warehouse=None):
    return SimpleNamespace(app=SimpleNamespace(state=SimpleNamespace(
        market_research=SimpleNamespace(client=client), warehouse=warehouse)))


class FinancialSeriesTests(unittest.TestCase):
    def payload(self, **overrides):
        row = {"REPORT_DATE": "2026-09-30 00:00:00", "UPDATE_DATE": "2026-10-28 00:00:00",
               "TOTALOPERATEREVE": 45000000000.0, "TOTALOPERATEREVETZ": 9.2,
               "PARENTNETPROFIT": 21000000000.0, "PARENTNETPROFITTZ": 8.4,
               "KCFJCXSYJLR": 20000000000.0, "XSMLL": 91.3, "XSJLL": 46.7,
               "ROEJQ": 14.2, "EPSJB": 16.7, "ZCFZL": 18.1, "JYXJLYYSR": 0.28,
               "STAFF_NUM": 20000, "CURRENCY": "CNY"}
        row.update(overrides)
        return {"result": {"pages": 2, "data": [row, {"REPORT_DATE": "2026-06-30 00:00:00",
                                                      "TOTALOPERATEREVE": 30000000000.0,
                                                      "PARENTNETPROFIT": 15000000000.0,
                                                      "CURRENCY": "CNY"}]}}

    def test_period_labels_are_quarterly_and_future_reports_are_dropped(self):
        self.assertEqual(report_period("2026-09-30 00:00:00", CUTOFF), "2026Q3")
        self.assertIsNone(report_period("2027-03-31 00:00:00", CUTOFF))

    def test_rows_carry_growth_rates_and_are_newest_first(self):
        rows = parse_series(self.payload(), CUTOFF)
        self.assertEqual([row["period"] for row in rows], ["2026Q3", "2026Q2"])
        self.assertEqual(rows[0]["revenue"], 45000000000.0)
        self.assertEqual(rows[0]["revenue_yoy"], 9.2)
        self.assertEqual(rows[0]["net_profit_yoy"], 8.4)
        self.assertEqual(rows[0]["gross_margin"], 91.3)
        self.assertEqual(rows[0]["currency"], "CNY")

    def test_an_update_after_cutoff_is_not_historical_evidence(self):
        cutoff = datetime(2026, 10, 1, tzinfo=CN)
        rows = parse_series(self.payload(), cutoff)
        self.assertEqual([row["period"] for row in rows], ["2026Q2"])
        self.assertIsNone(rows[0]["as_of"])
        self.assertEqual(parse_series(self.payload(), cutoff, require_publication=True), [])

    def test_filtered_newer_rows_do_not_stop_pagination(self):
        newer = self.payload()["result"]["data"][0]
        known = {**newer, "REPORT_DATE": "2026-06-30", "UPDATE_DATE": "2026-08-03"}

        def upstream(request):
            page = request.url.params["pageNumber"]
            return httpx.Response(200, json={"result": {"data": [newer] * 12 if page == "1" else [known]}})

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                return await eastmoney_series(client, "sh600519", datetime(2026, 10, 1, tzinfo=CN))

        self.assertEqual([row["period"] for row in asyncio.run(run())], ["2026Q2"])

    def test_a_row_without_revenue_or_profit_is_not_reported_as_data(self):
        rows = parse_series(self.payload(TOTALOPERATEREVE=None, PARENTNETPROFIT=None), CUTOFF)
        self.assertEqual([row["period"] for row in rows], ["2026Q2"])

    def test_the_filter_carries_parentheses_the_endpoint_requires(self):
        seen = []

        def upstream(request):
            seen.append(request)
            return httpx.Response(200, json=self.payload())

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                return await eastmoney_series(client, "sh600519", CUTOFF)

        rows = asyncio.run(run())
        self.assertEqual(len(rows), 2)
        self.assertEqual(seen[0].url.params["filter"], '(SECURITY_CODE="600519")')
        self.assertEqual(seen[0].url.params["sortColumns"], "REPORT_DATE")

    def test_mainland_only_and_index_symbols_answer_with_an_empty_series(self):
        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(
                    lambda request: httpx.Response(200, json=self.payload()))) as client:
                return await financial_series(client, "AAPL", CUTOFF), await financial_series(client, "sh000001", CUTOFF)

        us, index = asyncio.run(run())
        self.assertEqual(us, [])
        self.assertEqual(index, [])

    def test_bare_mainland_code_is_normalized_before_fetch(self):
        """financial_series normalizes its entry symbol; the B3 forensics passed a bare code to
        eastmoney_series directly and read the cnkey early return as a parse bug."""
        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(
                    lambda request: httpx.Response(200, json=self.payload()))) as client:
                return await financial_series(client, "600519", CUTOFF)

        rows = asyncio.run(run())
        self.assertEqual([row["period"] for row in rows], ["2026Q3", "2026Q2"])

    def test_route_reports_the_source_and_refuses_a_broken_feed(self):
        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(
                    lambda request: httpx.Response(200, json=self.payload()))) as client:
                result = await fundamentals_route(fake_state(client), "sh600519")
                other = await fundamentals_route(fake_state(client), "AAPL")
            gate = GATES["eastmoney"]
            tokens, cooldown = gate.tokens, gate.cooldown
            async with httpx.AsyncClient(transport=httpx.MockTransport(
                    lambda request: httpx.Response(502, text="down"))) as broken:
                try:
                    await fundamentals_route(fake_state(broken), "sh600519")
                except HTTPException as exc:
                    status = exc.status_code
                gate.tokens, gate.cooldown = tokens, cooldown
                return result, other, status

        result, other, status = asyncio.run(run())
        self.assertEqual(result["source"], "eastmoney")
        self.assertEqual(len(result["rows"]), 2)
        self.assertEqual(other, {"symbol": "AAPL", "source": None, "rows": []})
        self.assertEqual(status, 502)


class SinaSeriesTests(unittest.TestCase):
    """The guide-line fallback: gb18030 HTML behind the data centre, sh/sz only."""

    FIXTURE = Path(__file__).resolve().parent / "test_data" / "sina_guide_line_600004_2024.html"

    def setUp(self):
        reset_breakers()
        gate = GATES["sina"]
        gate.tokens, gate.cooldown = float(gate.burst), 0.0

    def text(self):
        return self.FIXTURE.read_bytes().decode("gb18030")

    def test_the_guide_line_maps_onto_the_series_schema(self):
        rows = parse_guide_line(self.text(), CUTOFF)
        self.assertEqual([row["period"] for row in rows], ["2024Q4", "2024Q3", "2024Q2", "2024Q1"])
        first = rows[0]
        self.assertEqual(first["report_date"], "2024-12-31")
        self.assertEqual(first["roe"], 5.05)
        self.assertEqual(first["net_margin"], 13.0092)
        self.assertEqual(first["eps"], 0.39)
        self.assertEqual(first["book_value_per_share"], 7.7519)
        self.assertEqual(first["debt_ratio"], 31.1356)
        self.assertEqual(first["revenue_yoy"], 15.4369)
        self.assertEqual(first["net_profit_yoy"], 100.7787)
        self.assertEqual(first["cash_to_revenue"], 0.4594)
        self.assertEqual(first["deducted_profit"], 906113528.96)
        self.assertIsNone(first["gross_margin"])      # 销售毛利率 publishes "--" on this page
        self.assertIsNone(first["roic"])              # no invested-capital equivalent on the page
        self.assertIsNone(first["revenue"])           # the guide line carries ratios, not absolutes
        self.assertIsNone(first["net_profit"])
        self.assertEqual(first["provider"], "sina")
        self.assertEqual(first["currency"], "CNY")

    def test_future_report_dates_are_dropped(self):
        cutoff = datetime(2024, 8, 1, tzinfo=CN)
        rows = parse_guide_line(self.text(), cutoff)
        self.assertEqual([row["period"] for row in rows], ["2024Q2", "2024Q1"])

    def test_tables_without_markers_and_all_dash_rows_answer_empty(self):
        self.assertEqual(parse_guide_line("<table><tr><td>导航</td></tr></table>", CUTOFF), [])
        page = ("<table><tr><td>测试(600004)  财务指标</td></tr><tr><td>报告日期</td><td>2024-12-31</td></tr>"
                "<tr><td>每股指标</td></tr><tr><td>摊薄每股收益(元)</td><td>--</td></tr></table>")
        self.assertEqual(parse_guide_line(page, CUTOFF), [])

    def test_codes_the_guide_line_does_not_cover_never_reach_the_network(self):
        seen = []

        def upstream(request):
            seen.append(request)
            return httpx.Response(200, content=self.FIXTURE.read_bytes())

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                return [await sina_series(client, symbol, CUTOFF)
                        for symbol in ("bj920001", "0700.HK", "AAPL")]

        self.assertEqual(asyncio.run(run()), [[], [], []])
        self.assertEqual(seen, [])

    def test_sina_series_walks_four_year_pages_and_dedupes(self):
        seen = []

        def upstream(request):
            seen.append(str(request.url))
            return httpx.Response(200, content=self.FIXTURE.read_bytes())

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                return await sina_series(client, "sh600519", CUTOFF)

        rows = asyncio.run(run())
        self.assertEqual([row["period"] for row in rows], ["2024Q4", "2024Q3", "2024Q2", "2024Q1"])
        self.assertEqual(len(seen), 4)
        self.assertIn("ctrl/2026", seen[0])
        self.assertIn("ctrl/2023", seen[3])
        self.assertTrue(all("stockid/600519" in url and "displaytype/4" in url for url in seen))

    def test_financial_series_prefers_the_data_center_when_it_answers(self):
        seen = []

        def upstream(request):
            seen.append(str(request.url))
            if "datacenter.eastmoney.com" in str(request.url):
                return httpx.Response(200, json=FinancialSeriesTests().payload())
            return httpx.Response(200, content=self.FIXTURE.read_bytes())

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                return await financial_series(client, "sh600519", CUTOFF)

        rows = asyncio.run(run())
        self.assertEqual({row["provider"] for row in rows}, {"eastmoney"})
        self.assertFalse(any("vFD_FinancialGuideLine" in url for url in seen))

    def test_financial_series_falls_back_when_the_data_center_is_empty_or_raises(self):
        state = {"down": False}

        def upstream(request):
            if "datacenter.eastmoney.com" in str(request.url):
                if state["down"]:
                    return httpx.Response(502, text="down")
                return httpx.Response(200, json={"result": {"data": []}})
            return httpx.Response(200, content=self.FIXTURE.read_bytes())

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                empty = await financial_series(client, "sh600519", CUTOFF)
            state["down"] = True
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                broken = await financial_series(client, "sh600519", CUTOFF)
            return empty, broken

        empty, broken = asyncio.run(run())
        self.assertEqual({row["provider"] for row in empty}, {"sina"})
        self.assertEqual({row["provider"] for row in broken}, {"sina"})

    def test_financial_series_fails_only_when_both_feeds_error(self):
        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(
                    lambda request: httpx.Response(502, text="down"))) as client:
                with self.assertRaises(httpx.HTTPStatusError):
                    await financial_series(client, "sh600519", CUTOFF)

        asyncio.run(run())

    def test_route_reports_the_fallback_source(self):
        def upstream(request):
            if "datacenter.eastmoney.com" in str(request.url):
                return httpx.Response(200, json={"result": {"data": []}})
            return httpx.Response(200, content=self.FIXTURE.read_bytes())

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                return await fundamentals_route(fake_state(client), "sh600519")

        result = asyncio.run(run())
        self.assertEqual(result["source"], "sina")
        self.assertEqual(result["rows"][0]["period"], "2024Q4")


class EdgarTests(unittest.TestCase):
    LISTING = """<tr><td nowrap="nowrap">10-K</td>
      <td><a href="/Archives/edgar/data/320193/000032019326000026/0000320193-26-000026-index.htm">Documents</a></td>
      <td class="small">Annual report [Section 13 and 15(d], not all 15(d] items in exhibit] Acc-no: 0000320193-26-000026 (34 Act)  Size: 10 MB</td>
      <td>2026-11-03</td><td>0320193-26-000026</td></tr>
      <tr><td nowrap="nowrap">8-K</td>
      <td><a href="/Archives/edgar/data/320193/000032019326000011/0000320193-26-000011-index.htm">Documents</a></td>
      <td class="small">Current report Acc-no: 0000320193-26-000011 (34 Act)</td>
      <td>2027-01-15</td></tr>"""

    def test_the_ticker_map_is_read_by_ticker_not_by_position(self):
        payload = {"0": {"cik_str": 320193, "ticker": "AAPL", "title": "Apple Inc."},
                   "1": {"cik_str": 1067713, "ticker": "MSFT", "title": "Microsoft"}}
        self.assertEqual(parse_cik(payload, "AAPL"), "0000320193")
        self.assertIsNone(parse_cik(payload, "TSLA"))

    def test_filings_keep_the_form_date_and_index_url_and_drop_future_rows(self):
        rows = parse_filings(self.LISTING, "0000320193", CUTOFF)
        self.assertEqual([row["form"] for row in rows], ["10-K"])
        self.assertEqual(rows[0]["filed"], "2026-11-03")
        self.assertEqual(rows[0]["accession"], "0000320193-26-000026")
        self.assertEqual(rows[0]["url"],
                         "https://www.sec.gov/Archives/edgar/data/320193/000032019326000026/0000320193-26-000026-index.htm")
        self.assertIn("Annual report", rows[0]["title"])

    def test_search_hits_from_other_issuers_are_not_presented_as_this_company(self):
        payload = {"hits": {"hits": [
            {"_id": "00001067713-26-000001:other.htm",
             "_source": {"ciks": ["00001067713"], "form": "10-K", "file_date": "2026-08-14 00:00:00"}}]}}
        self.assertEqual(parse_search(payload, CUTOFF, "0000320193"), [])
        self.assertEqual(len(parse_search(payload, CUTOFF, "00001067713")), 1)

    def test_search_hits_resolve_to_the_company_and_form(self):
        payload = {"hits": {"hits": [
            {"_id": "0000320193-26-000026:a10-kexhibit.htm",
             "_source": {"ciks": ["0000320193"], "form": "10-K", "file_date": "2026-11-03 00:00:00",
                         "display_names": ["10-K exhibit"]}}]}}
        rows = parse_search(payload, CUTOFF)
        self.assertEqual(rows[0]["accession"], "0000320193-26-000026")
        self.assertEqual(rows[0]["form"], "10-K")
        self.assertEqual(rows[0]["filed"], "2026-11-03")
        self.assertEqual(rows[0]["url"],
                         "https://www.sec.gov/Archives/edgar/data/320193/000032019326000026/0000320193-26-000026-index.htm")

    def test_sec_is_called_with_the_declared_agent_and_nothing_else(self):
        seen = []

        def upstream(request):
            seen.append(request)
            if request.url.path.endswith("company_tickers.json"):
                return httpx.Response(200, json={"0": {"cik_str": 320193, "ticker": "AAPL"}})
            return httpx.Response(200, text=self.LISTING)

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                return await edgar_filings(client, "AAPL", CUTOFF)

        rows = asyncio.run(run())
        self.assertEqual(len(rows), 1)
        for request in seen:
            self.assertEqual(request.headers["user-agent"], "FireWatch research firewatch@example.com")
            self.assertNotIn("referer", request.headers)
            self.assertNotIn("accept-language", request.headers)
        self.assertEqual(seen[1].url.params["type"], "")

    def test_a_symbol_that_is_not_a_us_ticker_never_reaches_sec(self):
        async def run():
            def upstream(request):
                raise AssertionError("no SEC call expected")
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                return await edgar_filings(client, "sh600519", CUTOFF), await edgar_filings(client, "0700.HK", CUTOFF)

        self.assertEqual(asyncio.run(run()), ([], []))

    def test_research_answers_us_announcements_from_edgar(self):
        def upstream(request):
            if request.url.path.endswith("company_tickers.json"):
                return httpx.Response(200, json={"0": {"cik_str": 320193, "ticker": "AAPL"}})
            return httpx.Response(200, text=self.LISTING)

        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
                research = MarketResearch(client)
                return await research.announcements("AAPL"), await research.announcements("AAPL")

        first, second = asyncio.run(run())
        self.assertEqual(len(first["items"]), 1)
        self.assertEqual(first["items"][0]["date"], "2026-11-03")
        self.assertIsNone(first["financials"])
        self.assertEqual(second, first)


class PoolTests(unittest.TestCase):
    def payload(self, tc=2):
        return {"data": {"qdate": 20261202, "tc": tc, "pool": [
            {"code": "300111", "market": 0, "name": "样本A", "p": 12340, "zdp": 2000, "lbc": 3,
             "fund": 800000000, "t1": "093001", "hyr": "软件"},
            {"code": "600222", "market": 1, "name": "样本B", "p": 5600, "zdp": 1002, "lbc": 1,
             "fund": 300000000}]}}

    def test_board_rows_are_canonicalised_and_ranked_by_streak(self):
        result = parse_pool(self.payload(), CUTOFF)
        self.assertEqual(result["date"], "2026-12-02")
        self.assertEqual(result["count"], 2)
        self.assertEqual([row["symbol"] for row in result["rows"]], ["sz300111", "sh600222"])
        self.assertEqual(result["rows"][0]["streak"], 3)
        self.assertEqual(result["rows"][0]["price"], 12340)

    def test_an_empty_board_is_reported_as_a_feed_condition_not_an_error(self):
        result = parse_pool({"data": {"qdate": 20261202, "tc": 65, "pool": []}}, CUTOFF)
        self.assertEqual(result["count"], 65)
        self.assertEqual(result["rows"], [])

    def test_route_rejects_a_board_that_is_not_limit_up_or_limit_down(self):
        async def run():
            async with httpx.AsyncClient(transport=httpx.MockTransport(
                    lambda request: httpx.Response(200, json=self.payload()))) as client:
                return await pool_route(fake_state(client), "zt")
        result = asyncio.run(run())
        self.assertEqual(result["kind"], "zt")
        self.assertEqual(len(result["rows"]), 2)
        with self.assertRaises(HTTPException) as caught:
            asyncio.run(pool_route(fake_state(None), "spare"))
        self.assertEqual(caught.exception.status_code, 422)


class CalendarRouteTests(unittest.TestCase):
    def store(self):
        handle = tempfile.NamedTemporaryFile(suffix=".sqlite3")
        store = WarehouseStore(handle.name)
        self.addCleanup(store.close)
        days = [date(2026, 11, 23), date(2026, 11, 24), date(2026, 11, 25), date(2026, 11, 26),
                date(2026, 11, 27), date(2026, 12, 1), date(2026, 12, 2)]
        store.upsert("sh000001", "raw", [{"time": str(day), "open": 1, "high": 2, "low": 1,
                                          "close": 1.5, "volume": 100} for day in days], "tencent")
        self.addCleanup(handle.close)
        return store

    def test_a_day_with_a_bar_is_a_day_the_market_traded(self):
        result = asyncio.run(calendar_route(fake_state(warehouse=self.store()), "CN", "2026-11-23", "2026-12-02"))
        self.assertEqual(result["reference"], "sh000001")
        self.assertEqual(result["open_days"], ["2026-11-23", "2026-11-24", "2026-11-25",
                                               "2026-11-26", "2026-11-27", "2026-12-01", "2026-12-02"])
        self.assertEqual(result["holes"], [])

    def test_a_holiday_stretch_shows_up_as_a_hole(self):
        store = self.store()
        result = asyncio.run(calendar_route(fake_state(warehouse=store), "CN", "2026-11-23", "2026-12-09"))
        self.assertEqual(result["holes"], [("2026-12-03", "2026-12-09")])

    def test_a_market_without_a_reference_calendar_is_declined(self):
        with self.assertRaises(HTTPException) as caught:
            asyncio.run(calendar_route(fake_state(warehouse=self.store()), "JP", "2026-11-23", "2026-12-02"))
        self.assertEqual(caught.exception.status_code, 422)

    def test_a_missing_warehouse_and_a_bad_date_are_both_declined(self):
        store = self.store()
        with self.assertRaises(HTTPException) as caught:
            asyncio.run(calendar_route(fake_state(warehouse=None), "CN", "2026-11-23", "2026-12-02"))
        self.assertEqual(caught.exception.status_code, 503)
        with self.assertRaises(HTTPException) as caught:
            asyncio.run(calendar_route(fake_state(warehouse=store), "CN", "2026-11-23", "November 2"))
        self.assertEqual(caught.exception.status_code, 422)
        with self.assertRaises(HTTPException) as caught:
            asyncio.run(calendar_route(fake_state(warehouse=store), "CN", "2026-12-02", "2026-11-23"))
        self.assertEqual(caught.exception.status_code, 422)


if __name__ == "__main__":
    unittest.main()
