import XCTest
@testable import FireWatch

final class AccountFeesTests: XCTestCase {
    func testAccountFeeInputParsesBpsAndIntegerCentsAndRejectsBadPrecision() {
        let ok = AccountFeeInput.parse(buy: "2.5", sell: "3.25", minimumYuan: "5.00")
        XCTAssertEqual(ok, AccountFeeInput(buyBps: 2.5, sellBps: 3.25, minimumCents: 500))
        let zero = AccountFeeInput.parse(buy: "0", sell: "0", minimumYuan: "0")
        XCTAssertEqual(zero, AccountFeeInput(buyBps: 0, sellBps: 0, minimumCents: 0))
        XCTAssertNil(AccountFeeInput.parse(buy: "2.555", sell: "3", minimumYuan: "5.00"))
        XCTAssertNil(AccountFeeInput.parse(buy: "-1", sell: "3", minimumYuan: "5.00"))
        XCTAssertNil(AccountFeeInput.parse(buy: "10001", sell: "3", minimumYuan: "5.00"))
        XCTAssertNil(AccountFeeInput.parse(buy: "2.5", sell: "3", minimumYuan: "5.001"))
    }

    @MainActor
    func testSessionAccountDecodesPerBrokerageFeesAndLabels() {
        let json = JSONValue.object([
            "id": .text("acct-b"),
            "name": .text("普通账户B"),
            "broker": .text("华泰证券"),
            "buy_bps": .number(3.5),
            "sell_bps": .number(4.0),
            "minimum": .number(800),
            "stocks": .array([]),
        ])
        let account = AppModel.account(from: json)
        XCTAssertEqual(account?.buyBps, 3.5)
        XCTAssertEqual(account?.sellBps, 4.0)
        XCTAssertEqual(account?.minimumCents, 800)
        XCTAssertEqual(account?.shortLabel, "华泰证券 · 普通账户B")
        XCTAssertTrue(account?.feeSummaryText.contains("最低 8.00 元") == true)
    }

    func testMinimumCentsBodyEncodesAsJSONInteger() throws {
        let input = try XCTUnwrap(AccountFeeInput.parse(buy: "2.5", sell: "2.5", minimumYuan: "5.00"))
        let body = JSONValue.object([
            "buy_bps": .number(input.buyBps),
            "sell_bps": .number(input.sellBps),
            "minimum": .number(Double(input.minimumCents)),
        ])
        let data = try JSONEncoder().encode(body)
        let raw = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(raw.contains("\"minimum\":500"), raw)
        XCTAssertFalse(raw.contains("500.0"), raw)
    }
}
