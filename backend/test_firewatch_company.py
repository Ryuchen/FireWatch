from datetime import date, datetime, timedelta, timezone
import json
import unittest

import httpx

from firewatch_company import parse_a_holders, parse_financials, parse_flow, parse_news
from firewatch_market import MarketResearch

CUTOFF = date(2026, 11, 28)


class CompanyDataTests(unittest.IsolatedAsyncioTestCase):
    def test_financial_periods_use_disclosure_cutoff_and_security(self):
        report = {"SECUCODE": "002815.SZ", "REPORT_DATE": "2026-09-30 00:00:00",
                  "NOTICE_DATE": "2026-10-28", "REPORT_DATE_NAME": "三季报", "CURRENCY": "CNY",
                  "TOTALOPERATEREVE": 123456, "PARENTNETPROFIT": 0, "EPSJB": "-"}
        rows = [report, {**report, "SECUCODE": "002815.SH", "PARENTNETPROFIT": 50},
                {**report, "NOTICE_DATE": "2026-11-29", "REPORT_DATE_NAME": "更正报告"}]
        result = parse_financials(rows, "sz002815", CUTOFF)
        self.assertEqual(len(result), 1)
        self.assertEqual(result[0]["profit"], 0)
        self.assertEqual(result[0]["revenue"], 123456)
        self.assertEqual(result[0]["published"], "2026-10-28")
        self.assertIsNone(result[0]["eps"])

    def test_flows_keep_provider_buckets_and_reject_other_securities(self):
        payload = {"code": "002815", "market": 0, "klines": [
            "2026-11-27,6,-4,-2,-4,10,0.6,-0.4,-0.2,-0.4,1",
            "2026-11-30,90,0,0,40,50,1,0,0,1,1",
            "2026-11-26,0,0,-,0,0,0,0,-,0,0",
        ]}
        rows = parse_flow(payload, "0", "002815", CUTOFF)
        self.assertEqual([row["date"] for row in rows], ["2026-11-27", "2026-11-26"])
        self.assertEqual(rows[0]["extra_large"], 10)
        self.assertEqual(rows[0]["large"], -4)
        self.assertEqual(rows[0]["ratios"]["main"], 0.6)
        self.assertIsNone(rows[1]["medium"])
        with self.assertRaises(ValueError):
            parse_flow(payload, "1", "002815", CUTOFF)

    async def test_flow_retains_history_for_the_market_window(self):
        def upstream(request):
            self.assertEqual(request.url.params["secid"], "0.002815")
            self.assertEqual(request.url.params["lmt"], "120")
            rows = [f"{CUTOFF - timedelta(days=age)},6,-4,-2,-4,10,0.6,-0.4,-0.2,-0.4,1" for age in range(125)]
            return httpx.Response(200, json={"data": {"code": "002815", "market": 0, "klines": rows}})

        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            result = await MarketResearch(client).company.section("sz002815", "flow", datetime(2026, 11, 28, 9, tzinfo=timezone.utc))
        self.assertEqual(len(result["items"]), 120)
        self.assertEqual(result["items"][-1]["date"], (CUTOFF - timedelta(days=119)).isoformat())

    def test_holder_ranks_keep_same_period_and_reported_changes(self):
        holder = {"SECUCODE": "002815.SZ", "END_DATE": "2026-09-30", "HOLDER_RANK": 1,
                  "HOLDER_NAME": "最新股东", "HOLD_NUM": 100, "HOLD_NUM_RATIO": 1.7, "HOLD_NUM_CHANGE": "新进"}
        data = {"sdgd": [holder, {**holder, "END_DATE": "2026-06-30", "HOLDER_NAME": "前一报告期"},
                         {**holder, "SECUCODE": "600519.SH", "HOLDER_NAME": "其它公司"}],
                "sdltgd": [{**holder, "FREE_HOLDNUM_RATIO": 3.4, "HOLD_NUM_CHANGE": "-15"}]}
        result = parse_a_holders(data, "sz002815", CUTOFF)
        self.assertEqual([row["name"] for row in result["positions"]], ["最新股东"])
        self.assertEqual(result["positions"][0]["note"], "新进")
        self.assertEqual(result["float_positions"][0]["ratio"], 3.4)
        self.assertEqual(result["float_positions"][0]["change"], -15)

    def test_news_keeps_relevant_recent_headlines_and_safe_provider_links(self):
        base = {"title": "<em>崇达技术</em>最近动态", "mediaName": "证券时报",
                "date": "2026-11-28 12:04:00", "url": "http://finance.eastmoney.com/a/2026001.html"}
        rows = [base, base, {**base, "title": "其他消息", "url": "https://finance.eastmoney.com/a/2.html"},
                {**base, "url": "https://eastmoney.com.invalid/a/3.html"},
                {**base, "date": "2027-01-01 09:00:00", "url": "https://finance.eastmoney.com/a/4.html"}]
        result = parse_news(rows, ("崇达技术", "002815"), CUTOFF)
        self.assertEqual(len(result), 1)
        self.assertEqual(result[0]["title"], "崇达技术最近动态")
        self.assertEqual(result[0]["url"], "https://finance.eastmoney.com/a/2026001.html")

    async def test_news_fetches_using_the_verified_company_and_decodes_jsonp(self):
        calls = []

        def upstream(request):
            calls.append(request)
            if request.url.path.endswith("PageAjax"):
                return httpx.Response(200, json={"jbzl": [
                    {"SECUCODE": "002815.SZ", "SECURITY_NAME_ABBR": "崇达技术", "ORG_NAME": "崇达技术股份有限公司"}]})
            item = {"title": "崇达技术公告解读", "date": "2026-11-28", "url": "https://finance.eastmoney.com/a/1.html"}
            return httpx.Response(200, text="firewatch(" + json.dumps({"code": 0, "result": {"cmsArticleWebOld": [item]}}) + ");")

        async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as client:
            service = MarketResearch(client).company
            result = await service.section("sz002815", "news", datetime(2026, 11, 28, 9, tzinfo=timezone.utc))
        self.assertEqual(len(result["items"]), 1)
        self.assertEqual(json.loads(calls[-1].url.params["param"])["keyword"], "崇达技术")
        self.assertEqual(calls[-1].headers["Referer"], "https://www.eastmoney.com/")
