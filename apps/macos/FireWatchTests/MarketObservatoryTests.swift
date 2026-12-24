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
}