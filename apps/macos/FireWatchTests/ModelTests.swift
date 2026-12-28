import XCTest
@testable import FireWatch

final class ModelTests: XCTestCase {
    @MainActor func testStopResearchDropsOnlyAnEmptyReply() async {
        let model = AppModel()
        let question = ChatMessage(role: .user, text: "查看来源")
        model.messages = [question, ChatMessage(role: .assistant, text: "")]
        model.researchBusy = true
        model.stopResearch()
        XCTAssertFalse(model.researchBusy)
        XCTAssertEqual(model.messages.map(\.text), [question.text])
        model.messages.append(ChatMessage(role: .assistant, text: "已收到的内容"))
        model.stopResearch()
        XCTAssertEqual(model.messages.map(\.text), [question.text, "已收到的内容"])

        model.messages = [question]
        model.researchBusy = true
        await model.askResearch()
        XCTAssertEqual(model.messages.count, 1)
        model.stopResearch()
    }

    func testJSONValueSupportsNestedBusinessPayloads() throws {
        let data = Data(#"{"symbol":"sh600519","price":1468.5,"active":true,"tags":["CN","蓝筹"],"meta":{"stale":false}}"#.utf8)
        let value = try JSONDecoder().decode(JSONValue.self, from: data)
        XCTAssertEqual(value["symbol"]?.stringValue, "sh600519")
        XCTAssertEqual(value["price"]?.doubleValue, 1468.5)
        XCTAssertEqual(value["active"]?.boolValue, true)
        XCTAssertEqual(value["tags"]?.arrayValue?.count, 2)
        XCTAssertEqual(value["meta"]?["stale"]?.boolValue, false)
    }

    func testMoneyUsesExactCentsAndNeverFloats() {
        XCTAssertEqual(Money.cents(from: "200000"), 20_000_000)
        XCTAssertEqual(Money.cents(from: "0.01"), 1)
        XCTAssertEqual(Money.cents(from: "12.34"), 1_234)
        XCTAssertNil(Money.cents(from: "1.234"))
        XCTAssertNil(Money.cents(from: "-1"))
        XCTAssertEqual(Money.format(20_000_000, currency: "CNY"), "¥200,000.00")
    }

    func testFillUsesExactUnitPriceAndRoundsOnlyTheTotal() {
        XCTAssertEqual(Money.decimalString(7), "0.07")
        XCTAssertEqual(Money.decimalString(123_045), "1230.45")
        XCTAssertEqual(Money.fillCents(price: "7.8125", quantity: 100), 78_125)
        XCTAssertEqual(Money.fillCents(price: "1.005", quantity: 1), 101)
        XCTAssertEqual(Money.fillCents(price: "10000", quantity: 10_000_000), 10_000_000_000_000)
        XCTAssertNil(Money.fillCents(price: "1", quantity: 0))
        XCTAssertNil(Money.fillCents(price: "1", quantity: 10_000_001))
        for price in ["0", "-1", "0.00001", "nan", "1e2", "9999999999.9999"] {
            XCTAssertNil(Money.fillCents(price: price, quantity: 10_000_000))
        }
    }

    func testPaperLedgerDisplaysShareCountsPricesAndMinorUnits() throws {
        let data = Data(#"{"symbol":"hk00700","side":"buy","filled_at":"2026-12-18 10:05","currency":"HKD","quantity":"100","price":"7.8125","amount":78125,"realized":null}"#.utf8)
        let fill = try JSONDecoder().decode(PaperFillDTO.self, from: data)
        let row = try XCTUnwrap(jsonRows([fill]).first)
        let currency = row["currency"]?.stringValue
        XCTAssertEqual(currency, "HKD")
        XCTAssertEqual(RecordText.value(row["quantity"], key: "quantity"), "100")
        XCTAssertEqual(RecordText.value(row["price"], key: "price"), "7.8125")
        XCTAssertEqual(RecordText.value(row["amount"], key: "amount", currency: currency), "HK$781.25")
        XCTAssertEqual(RecordText.value(row["realized"], key: "realized"), "—")
        XCTAssertEqual(RecordText.value(.number(0), key: "contributed", currency: "SGD"), "S$0.00")
        let rate = try JSONDecoder().decode(FlexibleDouble.self, from: Data(#""2.5""#.utf8))
        XCTAssertEqual(jsonRows([rate]).first?.doubleValue, 2.5)
    }

    func testWorkspaceCoversEveryNativeBusinessSection() {
        XCTAssertEqual(WorkspaceSection.allCases.map(\.rawValue), [
            "today", "decisions", "statements", "reviews",
            "overview", "stocks", "briefs", "research", "mind", "skills", "paper", "portfolio", "allocation", "evolution", "tracking", "dataSources", "settings",
        ])
        XCTAssertEqual(WorkspaceSection.overview.title, "市场观测台")
        XCTAssertEqual(Set(WorkspaceSection.groups.flatMap { $0 }), Set(WorkspaceSection.allCases))
        XCTAssertEqual(WorkspaceSection.groups.flatMap { $0 }.count, WorkspaceSection.allCases.count)
        XCTAssertTrue(WorkspaceSection.allCases.allSatisfy { $0.lucideIcon != "lucide-inbox" })
        XCTAssertEqual(WorkspaceSection.tracking.title, "跟踪任务")
        XCTAssertEqual(WorkspaceSection.portfolio.title, "策略回测")
        XCTAssertEqual(WorkspaceSection.allocation.title, "组合优化")
        XCTAssertEqual(WorkspaceSection.dataSources.title, "数据源")
    }

    func testMarketAndStrategyIdentifiersMatchStorageContracts() {
        XCTAssertEqual(Market.allCases.map(\.rawValue), ["CN", "US", "HK", "JP", "KR", "SG"])
        XCTAssertEqual(StrategyTemplate.allCases.map(\.rawValue),
                       ["breakout", "ma_cross", "rsi_reversion", "boll_reversion"])
        XCTAssertEqual(StrategyTemplate.rsiReversion.title, "RSI 均值回归")
    }

    func testResearchMessageKeepsStableIdentityAcrossPersistence() throws {
        let original = ChatMessage(role: .assistant, text: "保留证据")
        let data = try JSONEncoder().encode(original)
        XCTAssertEqual(try JSONDecoder().decode(ChatMessage.self, from: data), original)
    }

    @MainActor
    func testNativeClientIdentifierMatchesStorageContract() async {
        let model = AppModel()
        let id = await model.api.clientID
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(id, id.lowercased())
    }

    func testAPIErrorKeepsActionableChineseMessages() {
        XCTAssertEqual(APIError.unauthorized.message, "登录已失效，请重新登录。")
        XCTAssertEqual(APIError.http(status: 409, detail: "版本冲突").message, "版本冲突")
        XCTAssertEqual(APIError.http(status: 503, detail: nil).message, "暂时无法完成操作，请稍后重试。")
        XCTAssertEqual(APIError.offline.message, "暂时无法取得所需数据，请检查网络和本机数据。")
    }

    func testQuoteParsesCatalogSnapshotFields() throws {
        let data = Data(#"{"symbol":"sh600519","name":"贵州茅台","price":1500.0,"change_pct":2.5,"volume":12345678,"turnover_amount":18518517000,"market_cap":1885000000000,"float_cap":1885000000000,"pe":28.5,"pb":8.2,"turnover_pct":0.42,"amplitude_pct":3.1,"relative_volume":1.8,"open":1470.0,"high":1510.0,"low":1465.0,"previous_close":1463.4,"currency":"CNY","quote_currency":"CNY","as_of":"2026-12-20T15:00:00+08:00","source":"tencent","stale":false,"bid":[{"price":1499.5,"size":100},{"price":1499.0,"size":200}],"ask":[{"price":1500.5,"size":150}]}"#.utf8)
        let value = try JSONDecoder().decode(JSONValue.self, from: data)
        let quote = try XCTUnwrap(Quote(value: value))
        XCTAssertEqual(quote.symbol, "sh600519")
        XCTAssertEqual(quote.name, "贵州茅台")
        XCTAssertEqual(quote.price, 1500.0)
        XCTAssertEqual(quote.changePct, 2.5)
        XCTAssertEqual(quote.volume, 12_345_678)
        XCTAssertEqual(quote.turnoverAmount, 18_518_517_000)
        XCTAssertEqual(quote.marketCap, 1_885_000_000_000)
        XCTAssertEqual(quote.floatCap, 1_885_000_000_000)
        XCTAssertEqual(quote.pe, 28.5)
        XCTAssertEqual(quote.pb, 8.2)
        XCTAssertEqual(quote.turnoverPct, 0.42)
        XCTAssertEqual(quote.amplitudePct, 3.1)
        XCTAssertEqual(quote.relativeVolume, 1.8)
        XCTAssertEqual(quote.open, 1470.0)
        XCTAssertEqual(quote.high, 1510.0)
        XCTAssertEqual(quote.low, 1465.0)
        XCTAssertEqual(quote.previousClose, 1463.4)
        XCTAssertEqual(quote.currency, "CNY")
        XCTAssertEqual(quote.bid.map(\.price), [1499.5, 1499.0])
        XCTAssertEqual(quote.bid.map(\.size), [100, 200])
        XCTAssertEqual(quote.ask.map(\.price), [1500.5])
        XCTAssertEqual(quote.ask.map(\.size), [150])
    }

    func testPoolMetricUnitsAndFactorsMatchCatalog() {
        XCTAssertEqual(PoolMetric.pe.label, "市盈率")
        XCTAssertEqual(PoolMetric.marketCap.unit, "亿")
        XCTAssertEqual(PoolMetric.marketCap.factor, 1e8)
        XCTAssertEqual(PoolMetric.turnoverAmount.factor, 1e4)
        XCTAssertEqual(PoolMetric.turnoverPct.unit, "%")
        XCTAssertEqual(PoolMetric.relativeVolume.unit, "倍")
        XCTAssertTrue(PoolMetric.pe.isRangeable)
        XCTAssertFalse(PoolMetric.name.isRangeable)
    }

    func testCoverageBySymbolAggregatesRawAndQFQAndLatestSync() throws {
        let json = #"[{"symbol":"sh600519","basis":"qfq","first":"2026-01-05","last":"2026-06-20","rows":100,"provider":"tencent","synced_at":"2026-06-20T15:00:00"},{"symbol":"sh600519","basis":"raw","first":"2026-01-04","last":"2026-06-19","rows":99,"provider":"tencent","synced_at":"2026-06-19T15:00:00"}]"#
        let coverage = try JSONDecoder().decode([CoverageDTO].self, from: Data(json.utf8))
        let entries = coverageBySymbol(coverage)
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.symbol, "sh600519")
        XCTAssertEqual(entry.qfq?.first, "2026-01-05")
        XCTAssertEqual(entry.raw?.first, "2026-01-04")
        XCTAssertEqual(entry.syncedAt, "2026-06-20T15:00:00")
    }

    func testCoverageWindowFallsBackToNinetyDaysWhenEmpty() {
        let (start, end) = coverageWindow(nil)
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd"
        let endDate = formatter.date(from: end)!
        let startDate = formatter.date(from: start)!
        let days = Calendar.current.dateComponents([.day], from: startDate, to: endDate).day!
        XCTAssertEqual(days, 90)
    }

    func testCalendarLineParsesArrayAndObjectHoles() throws {
        let json = #"{"market":"CN","reference":"sh000001","start":"2026-01-01","end":"2026-01-10","open_days":["2026-01-05","2026-01-06"],"holes":[["2026-01-01","2026-01-02"],{"from":"2026-01-07","to":"2026-01-08"}]}"#
        let payload = try JSONDecoder().decode(CalendarDTO.self, from: Data(json.utf8))
        let line = calendarLine(payload, marketName: "A 股")
        XCTAssertTrue(line.head.contains("A 股"))
        XCTAssertTrue(line.head.contains("sh000001"))
        XCTAssertEqual(line.holes.count, 2)
        XCTAssertTrue(line.holes[0].hasPrefix("2026-01-01"))
        XCTAssertTrue(line.holes[1].hasPrefix("2026-01-07"))
        XCTAssertFalse(line.wholeRange)
    }

    func testTradedDaysCountsWeekdaysOnly() {
        XCTAssertEqual(tradedDays(from: "2026-12-14", to: "2026-12-20"), 5) // Mon-Fri
        XCTAssertEqual(tradedDays(from: "2026-12-19", to: "2026-12-20"), 0) // Sat-Sun
    }

    func testQuantityFormatUsesChineseUnits() {
        XCTAssertEqual(Quantity.format(12345), "1.23万")
        XCTAssertEqual(Quantity.format(123456789), "1.23亿")
        XCTAssertEqual(Quantity.format(1234567890123), "1.23万亿")
        XCTAssertEqual(Quantity.format(999), "999")
        XCTAssertEqual(Quantity.format(nil), "—")
    }

    func testQuantityFormatCoversTurnoverAndMarketCapMagnitudes() {
        XCTAssertEqual(Quantity.format(18_518_517_000), "185.19亿")
        XCTAssertEqual(Quantity.format(1_885_000_000_000), "1.89万亿")
        XCTAssertEqual(Quantity.format(12_345_678), "1234.57万")
    }

    func testFinancialsPayloadParsesAndFormats() {
        let payload: JSONValue = .object([
            "provider": .text("sina"),
            "items": .array([
                .object([
                    "date": .text("2024-09-30"),
                    "kind": .text("三季报"),
                    "published": .text("2024-10-31"),
                    "currency": .text("CNY"),
                    "revenue": .number(1234567890),
                    "revenue_yoy": .number(12.34),
                    "profit": .number(98765432),
                    "roe": .number(8.5),
                    "eps": .number(1.23),
                ]),
                .object([
                    "date": .text("2024-06-30"),
                    "kind": .text("半年报"),
                    "published": .text("2024-08-30"),
                    "currency": .text("CNY"),
                    "revenue": .number(800000000),
                    "revenue_yoy": .number(8.5),
                    "profit": .number(60000000),
                ]),
            ]),
        ])
        let items = payload["items"]?.arrayValue ?? []
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?["kind"]?.stringValue, "三季报")
        XCTAssertEqual(Quantity.format(items.first?["revenue"]?.doubleValue), "12.35亿")
        XCTAssertEqual(Money.percent(items.first?["revenue_yoy"]?.doubleValue), "+12.34%")
        XCTAssertEqual(Money.percent(items.first?["roe"]?.doubleValue), "+8.50%")
        XCTAssertEqual(items.first?["eps"]?.displayText, "1.23")
        XCTAssertNil(items.last?["eps"])
        XCTAssertEqual(Quantity.format(items.last?["revenue"]?.doubleValue), "8.00亿")
    }

    func testFlowPayloadParsesAndFormats() {
        let payload: JSONValue = .object([
            "currency": .text("CNY"),
            "items": .array([
                .object([
                    "date": .text("2026-12-20"),
                    "main": .number(12345678),
                    "extra_large": .number(5000000),
                    "large": .number(7345678),
                    "medium": .number(-2000000),
                    "small": .number(-1000000),
                    "ratios": .object(["main": .number(5.23)]),
                ]),
                .object([
                    "date": .text("2026-12-19"),
                    "main": .number(-8000000),
                    "extra_large": .number(-3000000),
                    "large": .number(-5000000),
                    "medium": .number(1000000),
                    "small": .number(2000000),
                    "ratios": .object(["main": .number(-3.45)]),
                ]),
            ]),
        ])
        let items = payload["items"]?.arrayValue ?? []
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?["date"]?.stringValue, "2026-12-20")
        XCTAssertEqual(Quantity.format(items.first?["main"]?.doubleValue), "1234.57万")
        XCTAssertEqual(Quantity.format(items.last?["main"]?.doubleValue), "-800.00万")
        XCTAssertEqual(Money.percent(items.first?["ratios"]?.objectValue?["main"]?.doubleValue), "+5.23%")
        XCTAssertEqual(Money.percent(items.last?["ratios"]?.objectValue?["main"]?.doubleValue), "-3.45%")
    }

    func testHoldersPayloadParsesAndFormats() {
        let payload: JSONValue = .object([
            "counts": .array([
                .object(["date": .text("2024-09-30"), "count": .number(123456), "change_pct": .number(-2.5), "average_shares": .number(15000)]),
            ]),
            "institutional_history": .array([
                .object(["date": .text("2024-09-30"), "count": .number(245), "shares": .number(98765432), "ratio": .number(8.5), "added": .number(12), "reduced": .number(8)]),
            ]),
            "positions": .array([
                .object(["date": .text("2024-09-30"), "name": .text("大股东 A"), "shares": .number(50000000), "ratio": .number(25.0), "change": .number(0)]),
            ]),
            "events": .array([
                .object(["date": .text("2024-10-15"), "name": .text("董事 B"), "change": .number(-100000), "shares": .number(500000), "ratio": .number(0.25), "note": .text("减持")]),
            ]),
        ])
        let keys = ["counts", "institutional_history", "positions", "float_positions", "events"]
        XCTAssertTrue(keys.contains { key in
            guard let array = payload[key]?.arrayValue else { return false }
            return !array.isEmpty
        })
        XCTAssertEqual(RecordText.value(payload["institutional_history"]?.arrayValue?.first?["ratio"], key: "ratio"), "8.50%")
        XCTAssertEqual(RecordText.value(payload["counts"]?.arrayValue?.first?["change_pct"], key: "change_pct"), "-2.50%")
        XCTAssertEqual(Quantity.format(payload["positions"]?.arrayValue?.first?["shares"]?.doubleValue), "5000.00万")
    }

    func testNewsPayloadParses() {
        let payload: JSONValue = .object([
            "items": .array([
                .object([
                    "title": .text("公司发布三季度报告"),
                    "url": .text("https://example.com/news/1"),
                    "date": .text("2026-12-20T10:30:00"),
                    "media": .text("财经网"),
                ]),
                .object([
                    "title": .text("股东大会通过议案"),
                    "date": .text("2026-12-18T14:00:00"),
                ]),
            ]),
        ])
        let items = payload["items"]?.arrayValue ?? []
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?["title"]?.stringValue, "公司发布三季度报告")
        XCTAssertEqual(items.first?["url"]?.stringValue, "https://example.com/news/1")
        XCTAssertEqual(items.first?["date"]?.stringValue?.prefix(16), "2026-12-20T10:30")
        XCTAssertEqual(items.first?["media"]?.stringValue, "财经网")
        XCTAssertNil(items.last?["url"]?.stringValue)
    }

    func testRecordTextRecognizesHolderPercentageKeys() {
        XCTAssertEqual(RecordText.value(.number(8.5), key: "ratio"), "8.50%")
        XCTAssertEqual(RecordText.value(.number(-2.5), key: "change_pct"), "-2.50%")
    }

    func testPerformanceDrawdownPointsInvertSign() {
        let series: JSONValue = .array([
            .object(["date": .text("2026-12-18"), "strategy_index": .number(100), "benchmark_index": .number(100), "drawdown_pct": .number(-2.5)]),
            .object(["date": .text("2026-12-19"), "strategy_index": .number(98), "benchmark_index": .number(99), "drawdown_pct": .number(-5.0)]),
            .object(["date": .text("2026-12-20"), "strategy_index": .number(102), "benchmark_index": .number(101), "drawdown_pct": .number(0)]),
        ])
        let drawdown = series.arrayValue?.compactMap { row -> (String, Double)? in
            guard let date = row["date"]?.stringValue, let value = row["drawdown_pct"]?.doubleValue else { return nil }
            return (date, -value)
        } ?? []
        XCTAssertEqual(drawdown.count, 3)
        XCTAssertEqual(drawdown.first?.1, 2.5)
        XCTAssertEqual(drawdown.last?.1, 0)
    }
}
