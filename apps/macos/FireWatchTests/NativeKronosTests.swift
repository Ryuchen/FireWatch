import Foundation
import XCTest
@testable import FireWatch

@MainActor
final class NativeKronosTests: XCTestCase {
    func testPortfolioForecastUsesCentsAndKeepsMissingPrices() throws {
        func display(_ value: JSONValue) throws -> String {
            let row = try JSONValue.object(["time":.text("2026-12-28T07:00:00+00:00"),"close":value,
                                            "high":.number(100)]).decoded(ForecastRowDTO.self)
            XCTAssertEqual(row.portfolioFields["time"],.text("2026-12-28"))
            XCTAssertNil(row.portfolioFields["high"])
            return RecordText.value(row.portfolioFields["equity"],key:"equity")
        }
        XCTAssertEqual(try display(.number(123456.2)),"¥1,234.56")
        XCTAssertEqual(try display(.number(0)),"¥0.00")
        XCTAssertEqual(try display(.null),"—")
    }

    func testForecastSkipsClosedSessionsAndRejectsDuplicateDays() async throws {
        let date = try ResearchDataset.time(.text("2026-09-30T15:00:00+08:00"))
        let closes = try NativeKronos.nextCloses(after:date,count:3)
        XCTAssertEqual(closes.map { $0.ISO8601Format() },
                       ["2026-10-08T07:00:00Z","2026-10-09T07:00:00Z","2026-10-12T07:00:00Z"])
        let bar:JSONValue = .object(["time":.text("2026-09-30"),"open":.number(1),"close":.number(1),
                                    "high":.number(1),"low":.number(1),"volume":.number(1)])
        do {
            _ = try await NativeKronos.shared.forecast(.object(["bars":.array([bar,bar,bar]),"calendar":.text("CN"),"pred_len":.number(1)]))
            XCTFail("重复交易日不能作为三个观测值")
        } catch let error as APIError { XCTAssertEqual(error,KronosWeights.invalid) }
    }

    func testValidationBeforeLoading() async throws {
        for n in [0,1,1000000] {
            do {
                _ = try await NativeKronos.shared.forecast(.object(["bars":.array([.null,.null,.null]),"pred_len":.number(Double(n))]))
                XCTFail("Invalid bars")
            } catch let error as APIError { XCTAssertEqual(error,KronosWeights.invalid) }
        }
    }

    func testOfflineWeightsAgainstReference() async throws {
        guard ProcessInfo.processInfo.environment["FIREWATCH_KRONOS_LOCAL"] == "1" else { throw XCTSkip("需要本机 Kronos 权重") }
        // With a constant feature the inverse normalization restores its original units.
        for (amount,expected) in [(JSONValue.number(0),0.0),(.number(198),198.0),(.null,200.0)] {
            let bars = (21...23).map { day in
                JSONValue.object(["time":.text("2026-12-\(day)"),"open":.number(10),"high":.number(11),"low":.number(9),
                                  "close":.number(10),"volume":.number(20),"amount":amount])
            }
            let result = try await NativeKronos.shared.forecast(.object(["bars":.array(bars),"calendar":.text("CN"),
                                                                        "pred_len":.number(1),"top_p":.number(1e-7)]))
            let row = try XCTUnwrap(result["forecast"]?.arrayValue?.first)
            XCTAssertEqual(try XCTUnwrap(row["amount"]?.doubleValue),expected,accuracy:0.001)
        }
        try await compare(.small,expected:[[105.776077,106.588432,104.292213,105.792931,110.424278,11725.108398],
                        [105.450958,106.200684,104.537750,105.654778,107.751945,11313.069336],
                        [105.443878,106.190376,104.544174,105.638962,107.467766,11271.660156]])
    }

    func testAdditionalOfficialWeights() async throws {
        guard ProcessInfo.processInfo.environment["FIREWATCH_KRONOS_ALL"]=="1" else { throw XCTSkip("需要 mini 和 base 权重") }
        try await compare(.mini,expected:[[105.660065, 106.403183, 104.828995, 105.843468, 105.977158, 11092.90918], [105.654503, 106.301147, 104.753448, 105.674866, 104.295219, 10834.585938], [105.507355, 106.240059, 104.697098, 105.674561, 104.073753, 10791.357422]])
        try await compare(.base,expected:[[106.172752, 106.90313, 105.372841, 106.316826, 106.338631, 11186.629883], [106.267494, 106.974854, 105.404305, 106.355576, 105.779762, 11103.693359], [106.29438, 107.018723, 105.401459, 106.381912, 105.532249, 11068.060547]])
    }

    private func compare(_ variant:KronosWeights.Model,expected:[[Double]]) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try WorkspaceDatabase.prepare(in: folder)
        let client = APIClient(clientID: UUID().uuidString.lowercased())
        await client.useWorkspace(NativeWorkspace(database: folder.appendingPathComponent("tracking.sqlite3")))

        var bars = [JSONValue]()
        for i in 0..<16 {
            let price = Double(i)/2 + 100
            let time = String(format:"2026-06-%02dT15:00:00+08:00", i+1)
            bars.append(.object(["time":.text(time),"open":.number(price),"high":.number(price+1),"low":.number(price-1),
                                 "close":.number(price+Double(i%3)/4),"volume":.number(Double(i+100))]))
        }
        let body: JSONValue = .object(["model_id":.text(variant.id),"bars":.array(bars),"pred_len":.number(3),"top_p":.number(1e-7)])
        let result = try await client.request("/api/research/quant/kronos-forecast", method:"POST", body:body)
        let rows = try XCTUnwrap(result["forecast"]?.arrayValue)
        XCTAssertEqual(rows.count,3)
        // CPU reference with the same weights and a nucleus containing only the most likely token.
        for (i,row) in rows.prefix(3).enumerated() {
            XCTAssertEqual(row["source_url"],.text("https://huggingface.co/"+variant.id))
            XCTAssertEqual(row["time"],.text("2026-06-\(16+i)T07:00:00+00:00"))
            for (j,key) in ["open","high","low","close","volume","amount"].enumerated() {
                XCTAssertEqual(try XCTUnwrap(row[key]?.doubleValue),expected[i][j],accuracy:expected[i][j]*1e-5)
            }
        }
    }
}
