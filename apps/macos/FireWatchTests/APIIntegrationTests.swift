import XCTest
@testable import FireWatch

final class APIIntegrationTests: XCTestCase {
    func testNativeAPIContractsAndFrozenReplay() async throws {
        guard let raw = ProcessInfo.processInfo.environment["FIREWATCH_NATIVE_API"],
              let url = URL(string: raw),
              let sample = ProcessInfo.processInfo.environment["FIREWATCH_NATIVE_SAMPLE"] else {
            throw XCTSkip("仅在显式提供隔离验收后端与行情样例时运行")
        }
        let client = APIClient(baseURL: url, clientID: UUID().uuidString.lowercased())
        let account = "native-smoke"
        let library = try await client.request("/api/research/portfolio-backtests/definitions", account: account)
        XCTAssertEqual(library["templates"]?.objectValue?.count, 4)
        XCTAssertEqual(library["factor_catalog"]?.arrayValue?.count, 27)

        let snapshot = try await client.request("/api/paper", account: account)
        XCTAssertNotNil(snapshot["wallets"]?.arrayValue)
        let data = try Data(contentsOf: URL(fileURLWithPath: sample))
        let sampleDocument = try JSONDecoder().decode(JSONValue.self, from: data)
        let dataset = try XCTUnwrap(sampleDocument["dataset"])
        let input: JSONValue = .object(["start": .text("2026-11-09"), "end": .text("2026-11-13"),
            "capital": .text("200000"), "label": .text("原生验收"), "symbols": .array([]),
            "require_complete_ranking": .boolean(false), "dataset": dataset])
        let run = try await client.request("/api/research/portfolio-backtests", method: "POST", body: input, account: account, timeout: 120)
        let id = try XCTUnwrap(run["id"]?.stringValue)
        XCTAssertNotNil(run["performance"]?["variants"]?["top"]?["summary"]?["sharpe"]?.doubleValue)
        let verification = try await client.request("/api/research/portfolio-backtests/\(id)/verify", method: "POST", body: .object([:]), account: account, timeout: 120)
        XCTAssertEqual(verification["verified"]?.boolValue, true)
    }
}
