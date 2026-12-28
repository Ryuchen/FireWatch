import XCTest
@testable import FireWatch

final class DataSourcesTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    func testIndexCoverageAndNativeHealthLabels() throws {
        let rows = try decode([CoverageDTO].self,#"[{"symbol":"sh000001","basis":"raw","rows":727},{"symbol":"sh600017","basis":"raw","rows":727}]"#)
        let entries = coverageBySymbol(rows)
        let index = try XCTUnwrap(entries.first)
        XCTAssertFalse(coverageIncomplete(index))
        XCTAssertTrue(coverageLine(index).contains("前复权不适用"))
        XCTAssertTrue(coverageIncomplete(try XCTUnwrap(entries.last)))
        XCTAssertTrue(coverageIncomplete(CoverageEntry(symbol:"sz399001")))
        XCTAssertEqual(providerLabel("sina_futures"),"新浪期货")
        XCTAssertEqual(providerLabel("sse"),"上海证券交易所")
        let current = mergedHealthRows(warehouse:nil,providers:["tencent","sina_futures"])
        XCTAssertEqual(current.map(\.provider),["tencent","sina_futures"])
    }

    func testBoolValueAcceptsNumericHealthFlags() throws {
        let value = try decode(JSONValue.self, #"{"ok":1,"fail":0,"yes":true,"no":false}"#)
        XCTAssertEqual(value["ok"]?.boolValue, true)
        XCTAssertEqual(value["fail"]?.boolValue, false)
        XCTAssertEqual(value["yes"]?.boolValue, true)
        XCTAssertEqual(value["no"]?.boolValue, false)
        XCTAssertNil(value["missing"]?.boolValue)
    }

    func testMergedHealthRowsUseCanonicalOrderAndIgnoreSymbolKeysInDetail() throws {
        let warehouse = try decode(WarehouseDTO.self, #"""
        {"health":[
            {"provider":"sina","ok":1,"errors":0,"last_ok":"2026-12-22T08:00:00+08:00"},
            {"provider":"tencent","ok":0,"errors":2,"last_ok":null,"last_error":"timeout"},
            {"provider":"baostock","ok":1,"errors":0,"last_ok":"2026-12-22T09:00:00+08:00"}
        ]}
        """#)
        let feeds = try decode(FeedsDTO.self, #"""
        {"detail":{"sh000001":{"primary":"tencent","secondary":"sina","delay_seconds":5}}}
        """#)
        let rows = mergedHealthRows(warehouse: warehouse)
        XCTAssertEqual(rows.count, 11)
        XCTAssertFalse(rows.contains { $0.provider == "sh000001" })
        XCTAssertEqual(Array(rows.prefix(2)).map(\.provider), ["tencent", "sina"])
        XCTAssertEqual(rows[0].ok, false)
        XCTAssertEqual(rows[0].errors, 2)
        XCTAssertEqual(rows[1].ok, true)
        let edgar = try XCTUnwrap(rows.first { $0.provider == "edgar" })
        XCTAssertTrue(edgar.missing)
        let baostock = try XCTUnwrap(rows.last)
        XCTAssertEqual(baostock.provider, "baostock")
        XCTAssertFalse(baostock.missing)
        XCTAssertEqual(providerDelays(feeds.detail, provider: "sina"), "声明延迟 5 秒")
    }

    func testArbitrationSummaryMergesWarehouseAgreementsAndLiveDetail() throws {
        let warehouse = try decode(WarehouseDTO.self, #"""
        {"agreements":[
            {"symbol":"sh600000","primary":"tencent","secondary":"sina","diff_pct":0,"state":"agree","checked_at":"2026-12-20T15:00:00+08:00"},
            {"symbol":"sz000001","primary":"tencent","secondary":"sina","diff_pct":1.2,"state":"diverge","checked_at":"2026-12-20T15:00:00+08:00"}
        ]}
        """#)
        let feeds = try decode(FeedsDTO.self, #"""
        {"diverged":[],"detail":{
            "sz000001":{"primary":"tencent","secondary":"sina","diff_pct":0.1,"state":"agree"},
            "sh000001":{"primary":"tencent","secondary":null,"state":"single_channel"}
        }}
        """#)
        let summary = arbitrationSummary(warehouse: warehouse, feeds: feeds)
        XCTAssertEqual(summary.rows.count, 3)
        XCTAssertEqual(summary.agreeCount, 2)
        XCTAssertEqual(summary.divergedCount, 0)
        let single = try XCTUnwrap(summary.rows.first { $0.symbol == "sh000001" })
        XCTAssertEqual(dsArbStateMeta(single).label, "只有单通道")
        XCTAssertEqual(dsArbDiffText(single), "—")
        XCTAssertEqual(dsArbPairText(single), "腾讯财经")
        let changed = try XCTUnwrap(summary.rows.first { $0.symbol == "sz000001" })
        XCTAssertEqual(changed.state, "agree")
        XCTAssertEqual(dsArbDiffText(changed), "差异 0.10%")
    }

    func testMergedHealthRowsFallbackMissingRowsWhenWarehouseHealthEmpty() {
        let rows = mergedHealthRows(warehouse: nil)
        XCTAssertEqual(rows.count, providerNames.count)
        XCTAssertTrue(rows.allSatisfy(\.missing))
        let summary = arbitrationSummary(warehouse: nil, feeds: nil)
        XCTAssertTrue(summary.rows.isEmpty)
        XCTAssertEqual(summary.caption, "实时通道端点不可用 · 未读取本轮仲裁")
    }
}
