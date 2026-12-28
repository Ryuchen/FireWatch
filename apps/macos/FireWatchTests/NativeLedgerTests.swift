import SwiftUI
import XCTest
@testable import FireWatch

@MainActor
final class NativeLedgerTests: XCTestCase {
    func testCSVAndJSON() throws {
        let text = "\u{feff}request_id,symbol,quantity,note\r\n流水1,sh600017,200,\"中文,\"\"A\"\"\r\nB\"\r\n"
        let parsed = try StatementFile(Data(text.utf8),csv:true)
        XCTAssertEqual(parsed.records.first?["quantity"],.number(200))
        XCTAssertEqual(parsed.records.first?["note"],.text("中文,\"A\"\r\nB"))
        let roundtrip = try StatementFile(JSONEncoder().encode(parsed.body),csv:false)
        XCTAssertEqual(roundtrip.records,parsed.records)
        for invalid in ["request_id,request_id\na,b","request_id,quantity\na,1.1","request_id\na,b",
                        "request_id,note\n1,\"unfinished","request_id,note\n1","quantity\n1"] {
            XCTAssertThrowsError(try StatementFile(Data(invalid.utf8),csv:true))
        }
        XCTAssertThrowsError(try StatementFile(Data(repeating:32,count:24001),csv:true))
    }

    func testAuditStockETFAndMissingClose() throws {
        let now = try Date("2026-06-10T16:00:00+08:00",strategy:.iso8601)
        let audit = try LedgerAudit(now:now)
        let stock = "sh600017", fund = "sz159915"
        let position: JSONValue = .object(["currency":.text("CNY"),"quantity":.number(100),"basis":.number(100000)])
        let buy: JSONValue = .object(["currency":.text("CNY"),"side":.text("buy"),"symbol":.text(stock),"price":.text("10.00"),
                                      "amount":.number(100000),"fee":.number(5),"filled_at":.text("2026-06-10T06:01:30.184567+00:00")])
        let flow: JSONValue = .object(["currency":.text("CNY"),"kind":.text("deposit"),"delta":.number(250000),
                                       "created_at":.text("2026-06-10T03:00:00Z")])
        let data: JSONValue = .object(["totals":.object(["CNY":.object(["cash":.number(50000)])]),"fills":.array([buy]),
                                       "positions":.object([stock:position,fund:position]),"cash_flows":.array([flow])])
        func bar(_ close:Double, day:String = "2026-06-10") throws -> Bar {
            try XCTUnwrap(Bar(value:.object(["time":.text(day),"close":.number(close),"high":.number(15),"low":.number(5),"open":.number(10)])))
        }
        let bars = try (0..<20).map { i in
            try bar(12,day:now.addingTimeInterval(-86400*Double(19-i)).ISO8601Format(PortfolioHistory.dayFormat))
        }
        let plan = JSONValue.object(["symbol":.text(stock),"reference":.number(12)])
        let full = try audit.report(data,account:"test",histories:[stock:[try bar(9)],fund:bars],plan:[plan])
        XCTAssertEqual(full["stock_stop_losses_triggered"]?.arrayValue?.first?["return_pct"],.number(-10))
        XCTAssertEqual(full["etf_drawdowns_triggered"]?.arrayValue?.first?["return_pct"],.number(-20))
        XCTAssertEqual(full["tier_allocation"]?.arrayValue?.count,3)
        XCTAssertEqual(full["monthly_turnover"]?["turnover_pct"],.number(40))
        XCTAssertEqual(full["out_of_plan_flags"]?.arrayValue?.count,1)
        let partial = try audit.report(data,account:"test",histories:[stock:[try bar(9,day:"2026-06-09")],fund:[try bar(12)]],plan:nil)
        XCTAssertEqual(partial["missing_quotes"],.array([.text(stock)]))
        XCTAssertEqual(partial["missing_drawdown_history"],.array([.text(fund)]))
        XCTAssertEqual(partial["tier_allocation"],.array([]))
        XCTAssertEqual(partial["per_name_caps_exceeded"],.array([]))
        XCTAssertEqual(partial["unplanned_count"],.null)
    }
}
