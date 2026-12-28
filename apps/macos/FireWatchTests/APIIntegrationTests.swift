import XCTest
@testable import FireWatch

final class APIIntegrationTests: XCTestCase {
    static func compare(_ actual: JSONValue, _ expected: JSONValue, path: String = "") throws {
        switch (actual, expected) {
        case (.object(let a), .object(let b)):
            XCTAssertEqual(Set(a.keys), Set(b.keys), path)
            for (key, value) in b { try compare(XCTUnwrap(a[key]), value, path: path + "." + key) }
        case (.array(let a), .array(let b)):
            XCTAssertEqual(a.count, b.count, path)
            for (i, pair) in zip(a, b).enumerated() { try compare(pair.0, pair.1, path: path + "[\(i)]") }
        case (.number(let a), .number(let b)):
            XCTAssertEqual(a, b, accuracy: 1e-8, path)
        default: XCTAssertEqual(actual, expected, path)
        }
    }

    @MainActor
    func testPaperFormsMatchIsolatedLedger() async throws {
        let (client,_,_) = try await clients()
        let store = PaperStore(apiProvider: { client })
        let account = "native-test-" + UUID().uuidString
        try await store.submitFund(amountCents: 100_000, currency: "CNY", account: account)
        await store.loadChain(account: account, transferCurrency: "CNY")
        XCTAssertNil(store.error)
        XCTAssertTrue(store.transfers.isEmpty)
        let wallet = UUID(), transfer = UUID(), fill = UUID()
        for _ in 0..<2 {
            try await store.submitWallet(amountCents: 2_000, currency: "CNY", direction: "topup",
                                         account: account, requestID: wallet)
            try await store.submitTransfer(amountCents: 1_000, currency: "CNY", direction: "deposit",
                                           route: "wallet", account: account, requestID: transfer)
            try await store.submitFill(symbol: "sh600000", side: "buy", quantity: 100, price: "7.8125",
                                       feeCents: 5, note: "隔离测试", account: account, requestID: fill)
        }
        await store.loadChain(account: account, transferCurrency: "CNY")
        XCTAssertNil(store.error)
        XCTAssertEqual(store.transfers.count, 1)
        XCTAssertEqual(store.transfers.first?.delta?.int, 1_000)
        XCTAssertEqual(store.chain?.wallet?.wallets.first?.balance?.int, 1_000)
        let ledger = try XCTUnwrap(store.chain?.account)
        XCTAssertEqual(ledger.wallets.first?.cash?.int, 22_870)
        XCTAssertEqual(ledger.positions.first?.quantity?.int, 100)
        XCTAssertEqual(ledger.positions.first?.basis?.int, 78_130)
        XCTAssertEqual(ledger.fills.count, 1)
        XCTAssertEqual(ledger.fills.first?.price?.displayText, "7.8125")
        await store.loadChain(account: account, transferCurrency: "USD")
        XCTAssertNil(store.error)
        XCTAssertTrue(store.transfers.isEmpty)
    }

    @MainActor func testNativeAPIContractsAndFrozenReplay() async throws {
        let (client,native,home) = try await clients()
        let sample = home.appendingPathComponent("sample.json").path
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
        let run = try await client.request("/api/research/portfolio-backtests", method: "POST", body: input, account: account)
        let id = try XCTUnwrap(run["id"]?.stringValue)
        XCTAssertNotNil(run["performance"]?["variants"]?["top"]?["summary"]?["sharpe"]?.doubleValue)
        let verification = try await client.request("/api/research/portfolio-backtests/\(id)/verify", method: "POST", body: .object([:]), account: account)
        XCTAssertEqual(verification["verified"]?.boolValue, true)

        do {
            let path = "/api/research/portfolio-backtests"
            let strategyID = UUID().uuidString.lowercased()
            _ = try await client.request(path + "/definitions", method: "POST", body: .object([
                "id": .text(strategyID), "base_revision": .number(0),
                "name": .text("验收策略"), "spec": .object([:])
            ]), account: account)
            for target in [path, path + "/definitions"] {
                let expected = try await client.request(target, account: account)
                let offline = try await native.request(target, account: account)
                XCTAssertEqual(offline, expected)
            }
            let current = try await native.request(path + "/" + id, account: account)
            let archived = try await client.request(path + "/" + id, account: account)
            try Self.compare(current, archived)
            let check = try await native.request(path + "/" + id + "/verify", method: "POST", body: .object([:]), account: account)
            XCTAssertEqual(check, verification)
            let created = try await native.request(path, method: "POST", body: input, account: account)
            let createdID = try XCTUnwrap(created["id"]?.stringValue)
            var comparable = try XCTUnwrap(created.objectValue)
            comparable["id"] = run["id"]
            comparable["created"] = run["created"]
            try Self.compare(.object(comparable), run)
            let version = try await native.request(path + "/" + createdID + "/compare-version", method: "POST",
                body: .object(["definition": .object(["id": .text(strategyID), "revision": .number(1)]),
                               "baseline_variant": .text("top")]), account: account)
            let versionID = try XCTUnwrap(version["id"]?.stringValue)
            for key in [createdID, versionID] {
                for engine in [client, native] {
                    let result = try await engine.request(path + "/" + key + "/verify", method: "POST", body: .object([:]), account: account)
                    XCTAssertEqual(result["verified"], .bool(true), key)
                }
            }
            do {
                _ = try await native.request(path + "/" + id, account: "other")
                XCTFail("Read another account's run")
            } catch APIError.http(status: 404, detail: _) {}
            let other = try await native.request(path, account: "other")
            XCTAssertEqual(other, .array([]))
        }
    }
}
