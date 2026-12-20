import XCTest
@testable import FireWatch

final class ModelTests: XCTestCase {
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

    func testWorkspaceCoversEveryNativeBusinessSection() {
        XCTAssertEqual(WorkspaceSection.allCases.map(\.rawValue), [
            "overview", "stocks", "briefs", "research", "mind", "skills", "paper", "portfolio", "dataSources", "settings",
        ])
        XCTAssertEqual(WorkspaceSection.overview.title, "市场观测台")
        XCTAssertEqual(WorkspaceSection.portfolio.title, "策略回测")
        XCTAssertEqual(WorkspaceSection.dataSources.title, "数据源")
    }

    func testMarketAndStrategyIdentifiersMatchBackendContracts() {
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
    func testNativeClientIdentifierMatchesBackendContract() async {
        let model = AppModel()
        let id = await model.api.clientID
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(id, id.lowercased())
    }

    func testAPIErrorKeepsActionableChineseMessages() {
        XCTAssertEqual(APIError.unauthorized.message, "登录已失效，请重新登录。")
        XCTAssertEqual(APIError.http(status: 409, detail: "版本冲突").message, "版本冲突")
        XCTAssertEqual(APIError.http(status: 503, detail: nil).message, "本地服务暂时不可用，请确认后端已启动后重试。")
        XCTAssertEqual(APIError.offline.message, "无法连接本地后端，请确认服务已启动。")
    }
}
