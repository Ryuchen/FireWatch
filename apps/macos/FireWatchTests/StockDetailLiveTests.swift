import XCTest
@testable import FireWatch

final class StockDetailLiveTests: XCTestCase {
    func testParseIntradayPointsHandlesNullAvgAndSkipsInvalidRows() {
        let rows: [JSONValue] = [
            .object([
                "time": .string("2026-12-24T09:30+08:00"),
                "close": .number(10.5),
                "avg_price": .null,
                "volume": .number(1200)
            ]),
            .object([
                "time": .string("2026-12-24T09:31+08:00"),
                "close": .number(10.6),
                "avg_price": .number(10.55),
                "volume": .number(900)
            ]),
            .object([
                "time": .string("bad-time"),
                "close": .number(10.7)
            ]),
            .object([
                "time": .string("2026-12-24T09:32+08:00"),
                "close": .string("not-a-number")
            ])
        ]
        let points = IntradayParsing.parseIntradayPoints(from: rows)
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0].shortTime, "09:30")
        XCTAssertEqual(points[0].dateLabel, "2026-12-24")
        XCTAssertNil(points[0].avgPrice)
        XCTAssertEqual(points[1].avgPrice, 10.55)
        XCTAssertEqual(points[1].volume, 900)
    }

    func testIntradayYDomainIsSymmetricAroundPreviousCloseWithMinimumSpread() {
        let points = [
            IntradayPoint(time: "t1", dateLabel: "d", shortTime: "09:30", price: 10.2, avgPrice: 10.1, volume: nil),
            IntradayPoint(time: "t2", dateLabel: "d", shortTime: "09:31", price: 9.8, avgPrice: 9.9, volume: nil)
        ]
        let domain = IntradayParsing.intradayYDomain(prevClose: 10.0, points: points)
        XCTAssertEqual(domain.lowerBound, 10.0 - 0.2 * 1.08, accuracy: 1e-9)
        XCTAssertEqual(domain.upperBound, 10.0 + 0.2 * 1.08, accuracy: 1e-9)

        let flatPoints = [IntradayPoint(time: "t1", dateLabel: "d", shortTime: "09:30", price: 10.0, avgPrice: 10.0, volume: nil)]
        let flatDomain = IntradayParsing.intradayYDomain(prevClose: 10.0, points: flatPoints)
        XCTAssertEqual(flatDomain.lowerBound, 10.0 - 10.0 * 0.003)
        XCTAssertEqual(flatDomain.upperBound, 10.0 + 10.0 * 0.003)

        let autoDomain = IntradayParsing.intradayYDomain(prevClose: nil, points: points)
        XCTAssertEqual(autoDomain.lowerBound, 9.8 - (10.2 - 9.8) * 0.05)
        XCTAssertEqual(autoDomain.upperBound, 10.2 + (10.2 - 9.8) * 0.05)
    }

    func testDisclosuresDTOKeepsFinancialsAndDefaultsToEmptyWhenMissing() throws {
        let jsonWithFinancials = """
        {"items": [{"title": "年报", "url": "http://a", "date": "2026-04-01"}],
         "financials": [{"title": "一季报", "url": "http://b", "date": "2026-04-20"}]}
        """
        let decodedWithFinancials = try JSONDecoder().decode(DisclosuresDTO.self, from: Data(jsonWithFinancials.utf8))
        XCTAssertEqual(decodedWithFinancials.items.count, 1)
        XCTAssertEqual(decodedWithFinancials.financials.count, 1)
        XCTAssertEqual(decodedWithFinancials.financials.first?.title, "一季报")

        let jsonWithoutFinancials = """
        {"items": [{"title": "公告", "url": "http://c", "date": "2026-05-01"}]}
        """
        let decodedWithout = try JSONDecoder().decode(DisclosuresDTO.self, from: Data(jsonWithoutFinancials.utf8))
        XCTAssertEqual(decodedWithout.items.count, 1)
        XCTAssertEqual(decodedWithout.financials.count, 0)
    }

    func testIntelDTOsDecodePercentagesWithoutRescalingAndHandleNulls() throws {
        let reportsJSON = """
        {"items": [{"title": "买入评级", "org": "中信证券", "rating": "买入", "date": "2026-12-01",
         "researchers": "张三", "eps_this_year": 1.25, "eps_next_year": null,
         "target_price_low": 12.5, "target_price_high": null, "url": "http://r"}]}
        """
        let reports = try JSONDecoder().decode(IntelReportsDTO.self, from: Data(reportsJSON.utf8))
        XCTAssertEqual(reports.items.count, 1)
        XCTAssertEqual(reports.items.first?.epsThisYear?.double, 1.25)
        XCTAssertNil(reports.items.first?.epsNextYear?.double)
        XCTAssertNil(reports.items.first?.targetPriceHigh?.double)

        let businessJSON = """
        {"items": [{"report_date": "2026-06-30", "category_type": "2", "category_label": "产品",
         "item": "白酒", "income": 800000000, "income_ratio_pct": 86.22, "cost": 200000000,
         "gross_margin_pct": null}],
         "report_dates": ["2026-06-30"], "selected_date": "2026-06-30"}
        """
        let business = try JSONDecoder().decode(IntelBusinessDTO.self, from: Data(businessJSON.utf8))
        XCTAssertEqual(business.items.first?.incomeRatioPct?.double, 86.22)
        XCTAssertNil(business.items.first?.grossMarginPct?.double)
        XCTAssertEqual(business.reportDates, ["2026-06-30"])
        XCTAssertEqual(business.selectedDate, "2026-06-30")

        let dividendsJSON = """
        {"items": [{"date": "2026-06", "plan": "10派5", "progress": "实施", "record_date": "2026-07-01",
         "ex_date": "2026-07-02", "cash_per_10": 5.0, "bonus_ratio": null, "transfer_ratio": null,
         "total_transfer_ratio": null}]}
        """
        let dividends = try JSONDecoder().decode(IntelDividendsDTO.self, from: Data(dividendsJSON.utf8))
        XCTAssertEqual(dividends.items.first?.cashPer10?.double, 5.0)
        XCTAssertNil(dividends.items.first?.bonusRatio?.double)
    }

    func testEmptyStockDetailModelDecodesAndAcceptsPartialUpdates() throws {
        var detail = MarketStore.emptyStockDetail()
        XCTAssertEqual(detail.news.count, 0)
        detail.news = []
        detail.financials = []
        detail.disclosures = []
        detail.fundamentals = []
        detail.flow = []
    }

    func testIntradayAxisFormattingAndTickSampling() {
        XCTAssertEqual(IntradayParsing.volumeAxisLabel(150_000_000), "1.5亿")
        XCTAssertEqual(IntradayParsing.volumeAxisLabel(32_000_000), "3200万")
        XCTAssertEqual(IntradayParsing.volumeAxisLabel(5_200), "5200")
        let ticks = IntradayParsing.chartTickIndices(count: 242, desired: 5)
        XCTAssertEqual(ticks.count, 5)
        XCTAssertEqual(ticks.first, 0)
        XCTAssertEqual(ticks.last, 241)
        XCTAssertEqual(ticks, ticks.sorted())
        XCTAssertEqual(friendlySeriesSourceLabel("https://ifzq.gtimg.cn/appstock/app/kline/mkline?param=x"), "腾讯财经")
        XCTAssertEqual(friendlySeriesSourceLabel("sina_futures"), "新浪财经")
        XCTAssertNil(friendlySeriesSourceLabel(nil))
    }

    func testCompanyProfileDTODecodesEnvelopeAndBarePayload() throws {
        let wrapped = """
        {"symbol":"sh688676","profile":{"name":"海南金盘智能科技股份有限公司","short_name":"金盘科技",
         "exchange":"上海证券交易所","industry":"制造业-电气机械和器材制造业","founded":"1997-06-03","listed":"2021-03-09",
         "chair":"李志远","employees":2286.0}}
        """.data(using: .utf8)!
        let p = try JSONDecoder().decode(CompanyProfileDTO.self, from: wrapped)
        XCTAssertEqual(p.exchange, "上海证券交易所")
        XCTAssertEqual(p.chair, "李志远")
        XCTAssertEqual(p.employees?.value, 2286)

        let bare = """
        {"name":"贵州茅台","exchange":"上海证券交易所","industry":"白酒","employees":"15000"}
        """.data(using: .utf8)!
        let b = try JSONDecoder().decode(CompanyProfileDTO.self, from: bare)
        XCTAssertEqual(b.name, "贵州茅台")
        XCTAssertEqual(b.employees?.value, 15000)
    }
}
