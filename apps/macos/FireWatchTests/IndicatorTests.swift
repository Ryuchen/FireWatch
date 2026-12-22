import XCTest
@testable import FireWatch

final class IndicatorTests: XCTestCase {
    func makeBar(time: String, close: Double) -> Bar {
        let value: JSONValue = .object([
            "time": .text(time),
            "open": .number(close - 1),
            "high": .number(close + 2),
            "low": .number(close - 2),
            "close": .number(close),
            "volume": .number(1000),
        ])
        return try! XCTUnwrap(Bar(value: value))
    }

    func testSmaProducesNilUntilSpanFilled() {
        let values = [1.0, 2.0, 3.0, 4.0, 5.0]
        let result = Indicators.sma(values, span: 3)
        XCTAssertNil(result[0])
        XCTAssertNil(result[1])
        XCTAssertEqual(result[2], 2.0)
        XCTAssertEqual(result[3], 3.0)
        XCTAssertEqual(result[4], 4.0)
    }

    func testEmaStartsAfterSpan() {
        let values = [10.0, 11.0, 12.0, 13.0, 14.0]
        let result = Indicators.ema(values, span: 3)
        XCTAssertNil(result[0])
        XCTAssertNil(result[1])
        XCTAssertNotNil(result[2])
        XCTAssertNotNil(result[4])
    }

    func testBollProducesThreeLinesAfterTwentyBars() {
        let bars = (0..<25).map { makeBar(time: "2026-01-\($0 + 1)", close: Double($0)) }
        let lines = Indicators.priceStudy(bars: bars, kind: .boll)
        XCTAssertEqual(lines.map(\.label), ["BOLL中轨", "上轨", "下轨"])
        for line in lines {
            let nilPrefix = line.values.prefix(19).allSatisfy { $0 == nil }
            let nonNilTail = line.values[19...].allSatisfy { $0 != nil }
            XCTAssertTrue(nilPrefix, "\(line.label) 前 19 项应全为 nil: \(Array(line.values.prefix(19)))")
            XCTAssertTrue(nonNilTail, "\(line.label) 从第 20 项起应全非 nil: \(Array(line.values[19...]))")
        }
    }

    func testMacdReturnsDifDeaAndBars() {
        let bars = (0..<60).map { makeBar(time: "2026-01-\($0 + 1)", close: Double($0)) }
        let result = Indicators.lowerStudy(bars: bars, kind: .macd)
        XCTAssertEqual(result.lines.map(\.label), ["DIF", "DEA"])
        XCTAssertNotNil(result.bars)
        XCTAssertEqual(result.bars?.label, "MACD")
        XCTAssertEqual(result.levels, [0])
    }

    func testRsiBoundsAndLevels() {
        let bars = (0..<30).map { makeBar(time: "2026-01-\($0 + 1)", close: Double($0)) }
        let result = Indicators.lowerStudy(bars: bars, kind: .rsi)
        XCTAssertEqual(result.lines.count, 3)
        XCTAssertEqual(result.bounds, 0...100)
        XCTAssertEqual(result.levels, [30, 70])
    }

    func testKdjReturnsThreeLines() {
        let bars = (0..<20).map { makeBar(time: "2026-01-\($0 + 1)", close: Double($0)) }
        let result = Indicators.lowerStudy(bars: bars, kind: .kdj)
        XCTAssertEqual(result.lines.map(\.label), ["K", "D", "J"])
        XCTAssertEqual(result.bounds, 0...100)
        XCTAssertEqual(result.levels, [20, 80])
    }

    func testStudyLinePointsSkipsNilValues() {
        let line = StudyLine(label: "TEST", values: [nil, 1.0, nil, 2.0])
        let bars = ["a", "b", "c", "d"].map { makeBar(time: $0, close: 1) }
        let points = line.points(bars: bars)
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points.map(\.time), ["b", "d"])
    }

    func testAtrReturnsSingleLine() {
        let bars = (0..<30).map { makeBar(time: "2026-01-\($0 + 1)", close: Double($0)) }
        let result = Indicators.lowerStudy(bars: bars, kind: .atr)
        XCTAssertEqual(result.lines.count, 1)
        XCTAssertEqual(result.lines.first?.label, "ATR14")
        XCTAssertNil(result.bounds)
    }

    func testDmiReturnsThreeLinesWithBounds() {
        let bars = (0..<30).map { makeBar(time: "2026-01-\($0 + 1)", close: Double($0)) }
        let result = Indicators.lowerStudy(bars: bars, kind: .dmi)
        XCTAssertEqual(result.lines.map(\.label), ["+DI14", "−DI14", "ADX14"])
        XCTAssertEqual(result.bounds, 0...100)
    }

    func testObvAccumulatesVolume() {
        let bars = (0..<10).map { makeBar(time: "2026-01-\($0 + 1)", close: Double($0)) }
        let result = Indicators.lowerStudy(bars: bars, kind: .obv)
        XCTAssertEqual(result.lines.first?.label, "OBV")
        XCTAssertEqual(result.lines.first?.values.last??.rounded(), 10000)
    }

    func testWrBoundsAndLevels() {
        let bars = (0..<20).map { makeBar(time: "2026-01-\($0 + 1)", close: Double($0)) }
        let result = Indicators.lowerStudy(bars: bars, kind: .wr)
        XCTAssertEqual(result.lines.first?.label, "W%R14")
        XCTAssertEqual(result.bounds, -100...0)
        XCTAssertEqual(result.levels, [-80, -20])
    }

    func testCciReturnsLineWithLevels() {
        let bars = (0..<20).map { makeBar(time: "2026-01-\($0 + 1)", close: Double($0)) }
        let result = Indicators.lowerStudy(bars: bars, kind: .cci)
        XCTAssertEqual(result.lines.first?.label, "CCI14")
        XCTAssertEqual(result.levels, [-100, 100])
    }
}
