import XCTest
@testable import FireWatch

final class MarketObservatoryTests: XCTestCase {
    func testWatchlistIndustryGroupingFallsBackToUnclassified() {
        let stocks = [
            WatchStock(symbol: "sh600519", name: "贵州茅台", sector: ""),
            WatchStock(symbol: "sz300750", name: "宁德时代", sector: ""),
            WatchStock(symbol: "sh601899", name: "紫金矿业", sector: ""),
        ]
        let quotes: [String: ObservatoryQuote] = [
            "sh600519": makeQuote(symbol: "sh600519", changePct: 2.5),
            "sz300750": makeQuote(symbol: "sz300750", changePct: -1.2),
            "sh601899": makeQuote(symbol: "sh601899", changePct: 0.8),
        ]
        let industries = ["sh600519": "白酒", "sz300750": "电池"]
        let groups = WatchlistGrouper.group(stocks: stocks, quotes: quotes, industries: industries, mode: .industry)
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups.first?.key, "白酒")
        XCTAssertEqual(groups.first?.averageChangePct, 2.5)
        XCTAssertEqual(groups[1].key, WatchlistGrouper.unclassifiedIndustryKey)
        XCTAssertEqual(groups.last?.key, "电池")
        XCTAssertEqual(groups.last?.members.count, 1)
    }

    func testWatchlistResearchGroupingFallsBackToUngrouped() {
        let stocks = [
            WatchStock(symbol: "sh600519", name: "贵州茅台", sector: "消费"),
            WatchStock(symbol: "sz000001", name: "平安银行", sector: ""),
        ]
        let groups = WatchlistGrouper.group(stocks: stocks, quotes: [:], industries: [:], mode: .research)
        XCTAssertEqual(groups.map(\.key), [WatchlistGrouper.ungroupedResearchKey, "消费"])
    }

    func testWatchlistGroupAverageIgnoresMissingQuotesAndSortsStably() {
        let stocks = [
            WatchStock(symbol: "a", name: "A", sector: "X"),
            WatchStock(symbol: "b", name: "B", sector: "X"),
            WatchStock(symbol: "c", name: "C", sector: "X"),
        ]
        let quotes: [String: ObservatoryQuote] = [
            "a": makeQuote(symbol: "a", changePct: 3.0),
            "b": makeQuote(symbol: "b", changePct: nil),
            "c": makeQuote(symbol: "c", changePct: 1.0),
        ]
        let groups = WatchlistGrouper.group(stocks: stocks, quotes: quotes, industries: [:], mode: .research)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.averageChangePct, 2.0)
        XCTAssertEqual(groups.first?.quotedCount, 3)
    }

    func testWatchlistIndustryBenchmarkMatchesExactName() {
        let stocks = [WatchStock(symbol: "sh600519", name: "贵州茅台", sector: "")]
        let quotes: [String: ObservatoryQuote] = ["sh600519": makeQuote(symbol: "sh600519", changePct: 1.0)]
        let industries = ["sh600519": "白酒"]
        let groups = WatchlistGrouper.group(stocks: stocks, quotes: quotes, industries: industries, mode: .industry, industryBenchmarks: ["白酒": 2.34])
        XCTAssertEqual(groups.first?.industryChangePct, 2.34)
        let noMatch = WatchlistGrouper.group(stocks: stocks, quotes: quotes, industries: industries, mode: .industry, industryBenchmarks: ["白酒行业": 9.9])
        XCTAssertNil(noMatch.first?.industryChangePct)
    }

    func testAssetFormatDisplayCodeUppercasesSymbols() {
        XCTAssertEqual(AssetFormat.displayCode("sh600519"), "SH600519")
        XCTAssertEqual(AssetFormat.displayCode("btc-usdt"), "BTC-USDT")
    }

    func testAssetFormatPricePrecisionBuckets() {
        XCTAssertEqual(AssetFormat.price(1234.5678), "1234.57")
        XCTAssertEqual(AssetFormat.price(123.456), "123.46")
        XCTAssertEqual(AssetFormat.price(0.123456), "0.123")
        XCTAssertEqual(AssetFormat.price(nil), "—")
    }

    func testAssetFormatChangeBasisLabels() {
        XCTAssertEqual(AssetFormat.changeBasisLabel("prev_settle"), "较昨结算")
        XCTAssertEqual(AssetFormat.changeBasisLabel("24h"), "24小时")
        XCTAssertEqual(AssetFormat.changeBasisLabel(nil), "")
    }

    func testAssetFormatQuoteCurrencyFallsBackToCurrency() {
        let row = makeAssetRow(quoteCurrency: nil, currency: "USD")
        XCTAssertEqual(AssetFormat.quoteCurrencyLabel(row), "USD")
        let row2 = makeAssetRow(quoteCurrency: "USDT", currency: "USD")
        XCTAssertEqual(AssetFormat.quoteCurrencyLabel(row2), "USDT")
    }

    func testObservatoryQuoteParsesLimitAndOrderBookFields() throws {
        let json = """
        {"symbol":"sh600519","name":"贵州茅台","price":1468.5,"change_pct":1.23,"change_basis":"prev_close","limit_up":1615.35,"limit_down":1321.65,"bid":[{"price":1468.4,"size":100}],"ask":[{"price":1468.6,"size":200}],"quote_currency":"CNY","unit_label":"元"}
        """
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        let quote = ObservatoryQuote(value: value)
        XCTAssertNotNil(quote)
        XCTAssertEqual(quote?.limitUp, 1615.35)
        XCTAssertEqual(quote?.limitDown, 1321.65)
        XCTAssertEqual(quote?.bid.first?.price, 1468.4)
        XCTAssertEqual(quote?.ask.first?.size, 200)
        XCTAssertEqual(quote?.quoteCurrency, "CNY")
        XCTAssertEqual(quote?.unitLabel, "元")
    }

    func testQuoteParsesLimitUpAndLimitDown() throws {
        let json = """
        {"symbol":"sh600519","name":"贵州茅台","price":1468.5,"change_pct":1.23,"limit_up":1615.35,"limit_down":1321.65}
        """
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        let quote = Quote(value: value)
        XCTAssertNotNil(quote)
        XCTAssertEqual(quote?.limitUp, 1615.35)
        XCTAssertEqual(quote?.limitDown, 1321.65)
    }

    private func makeQuote(symbol: String, changePct: Double?) -> ObservatoryQuote {
        var fields: [String: JSONValue] = ["symbol": .text(symbol), "name": .text("测试"), "price": .number(10.0)]
        if let changePct { fields["change_pct"] = .number(changePct) }
        let value = JSONValue.object(fields)
        return ObservatoryQuote(value: value)!
    }

    private func makeAssetRow(quoteCurrency: String?, currency: String?) -> AssetListRowDTO {
        var fields: [String: JSONValue] = ["symbol": .text("TEST")]
        if let quoteCurrency { fields["quote_currency"] = .text(quoteCurrency) }
        if let currency { fields["currency"] = .text(currency) }
        let data = try! JSONEncoder().encode(JSONValue.object(fields))
        return try! JSONDecoder().decode(AssetListRowDTO.self, from: data)
    }

    func testAssetListAndDetailDecodeDictionaryDegradedEntries() throws {
        let listJSON = """
        {"rows":[],"asset_class":"etf","total":49,"partial":false,
         "degraded":[{"adapter":"eastmoney","reason":"CircuitOpenError","scope":"asset_list"}]}
        """.data(using: .utf8)!
        let list = try JSONDecoder().decode(AssetListDTO.self, from: listJSON)
        XCTAssertEqual(list.degraded?.count, 1)
        XCTAssertEqual(formatDegradedEntries(list.degraded), "东方财富（熔断保护中）")

        let detailJSON = """
        {"symbol":"FUT:AU0","asset_class":"futures","degraded":["custom note",{"adapter":"yahoo","reason":"TimeoutError"}]}
        """.data(using: .utf8)!
        let detail = try JSONDecoder().decode(AssetDetailDTO.self, from: detailJSON)
        XCTAssertEqual(detail.degraded?.count, 2)
        XCTAssertEqual(formatDegradedEntries(detail.degraded), "custom note、Yahoo Finance（请求超时）")
    }

    func testOverviewDecodesFractionalCountsAndIsolatesBrokenBoardItems() throws {
        let json = """
        {"market":"CN","as_of":"2026-12-24T09:00:00Z","source":"MarketDataFacade","stale":false,"warnings":[],
         "breadth":{"up":2943,"down":2383,"flat":258,"total":5584,"limit_up":63,"limit_down":16,
                    "median_pct":0.15,"turnover_amount":1205812990000.0,
                    "buckets":[{"key":"up","label":"0~5%","count":2654}]},
         "industries":[
           {"board_id":"b1","name":"机械设备","change_pct":2.42,"up_count":389.0,"member_count":543.0},
           {"board_id":"b2","name":"坏板块","up_count":"not-a-number","change_pct":"broken"},
           "garbage-string"
         ],
         "concepts":[]}
        """.data(using: .utf8)!
        let dto = try JSONDecoder().decode(ObservatoryOverviewDTO.self, from: json)
        XCTAssertEqual(dto.breadth?.up, 2943)
        XCTAssertEqual(dto.breadth?.limitUp, 63)
        XCTAssertEqual(dto.industries?.count, 1)
        XCTAssertEqual(dto.industries?.first?.upCount, 389.0)
        XCTAssertEqual(dto.industries?.first?.memberCount, 543.0)
    }

    func testAssetListRowDecodesSnakeCaseFieldsNonNil() throws {
        let etfJSON = """
        {"symbol":"sz159930","name":"能源ETF","category":"industry","category_label":"行业主题",
         "price":1.72,"change_pct":-1.6,"turnover_amount":56086611.0,"turnover_pct":7.3,"unit_label":"元",
         "previous_close":1.748,"asset_class":"etf"}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(AssetListRowDTO.self, from: etfJSON)
        XCTAssertEqual(row.categoryLabel, "行业主题")
        XCTAssertEqual(row.turnoverAmount ?? 0, 56086611.0, accuracy: 0.01)
        XCTAssertEqual(row.turnoverPct ?? 0, 7.3, accuracy: 0.001)
        XCTAssertEqual(row.previousClose ?? 0, 1.748, accuracy: 0.001)

        let futJSON = """
        {"symbol":"FUT:AG0","name":"白银连续","price":10136.0,"previous_close":9853.0,"open_interest":276154.0,
         "volume":975846.0,"change_pct":2.87,"change_basis":"prev_settle","unit_label":"元/千克"}
        """.data(using: .utf8)!
        let fut = try JSONDecoder().decode(AssetListRowDTO.self, from: futJSON)
        XCTAssertEqual(fut.openInterest ?? 0, 276154.0, accuracy: 0.01)
        XCTAssertEqual(fut.changeBasis, "prev_settle")
        XCTAssertEqual(fut.unitLabel, "元/千克")
    }
}
