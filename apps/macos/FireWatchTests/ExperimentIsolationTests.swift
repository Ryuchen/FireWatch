import XCTest
@testable import FireWatch

@MainActor
final class ExperimentIsolationTests: XCTestCase {
    func testLockedRulesHoldoutRecheckAndOverlap() async throws {
        let (api,_,root) = try await clients()
        let workspace = NativeWorkspace(database:root.appendingPathComponent("tracking.sqlite3"))
        let db = try WorkspaceDatabase(file:workspace.database,write:true)
        let scope = [await api.clientID,"default"]
        let file = try JSONDecoder().decode(JSONValue.self,from:Data(contentsOf:root.appendingPathComponent("sample.json")))
        let dataset = try XCTUnwrap(file["dataset"])
        let historyPath = "/api/research/portfolio-backtests"
        let request: JSONValue = .object(["start":.text("2026-11-02"),"end":.text("2026-11-06"),
            "symbols":.array([]),"capital":.text("200000"),"label":.text("检验前已锁定"),"dataset":dataset])
        let run = try await api.request(historyPath,method:"POST",body:request,account:"default")
        let key = try XCTUnwrap(run["id"]?.stringValue)
        let id = UUID().uuidString.lowercased()
        let ref = try await decide(api,.save(id:id,edit:0,base:0,plan:samplePlan(),publish:true))
        try await decide(api,.attach(ref,kind:.backtest,target:key))
        let first = DecisionTrial(id:UUID(),run:key,variant:"top",start:"2026-11-09",end:"2026-11-13",question:"是否高于同期市场基准")
        var engine = NativeDecision(db:db,scope:scope,now:try ResearchDataset.time(.text("2026-11-06T17:00:00+08:00")))
        try db.transaction(write:true) { try engine.lock(ref,trial:first) }
        XCTAssertThrowsError(try engine.experiment(.prepare(first.id)))
        let selectionBefore = try PortfolioOperation.snapshot(key).execute(db,scope:scope)
        let original = try XCTUnwrap(try engine.experiments()[id]?.first?.lock)
        XCTAssertTrue(original.prospective)
        engine.now = try ResearchDataset.time(.text("2026-11-13T16:00:00+08:00"))
        let task = try engine.experiment(.prepare(first.id))
        let header = try XCTUnwrap(task["header"])
        let sample = try PortfolioHistory.freeze(header,dataset:dataset,workspace:workspace,requireFull:true)
        let result = try DecisionExperiment.evaluate(sample,lock:original)
        var changed = try XCTUnwrap(sample.objectValue)
        var benchmark = try XCTUnwrap(sample["benchmark"]?.arrayValue)
        var last = try XCTUnwrap(benchmark.last?.objectValue)
        last["close"] = .number(9000)
        last["high"] = .number(10000)
        benchmark[benchmark.count - 1] = .object(last)
        changed["benchmark"] = .array(benchmark)
        let other = try DecisionExperiment.evaluate(.object(changed),lock:original)
        XCTAssertNotEqual(other.inputHash,result.inputHash)
        XCTAssertNotEqual(other.benchmarkPct,result.benchmarkPct)
        XCTAssertEqual(try engine.experiments()[id]?.first?.lock,original)
        XCTAssertEqual(try PortfolioOperation.snapshot(key).execute(db,scope:scope),selectionBefore)
        let packed = try PortfolioHistory.pack(PortfolioHistory.encoded(sample))
        XCTAssertThrowsError(try engine.experiment(.finish(first.id,other,packed)))
        var early = engine
        early.now = try ResearchDataset.time(.text("2026-11-13T14:59:59+08:00"))
        XCTAssertThrowsError(try early.experiment(.finish(first.id,result,packed)))
        _ = try engine.experiment(.failed(first.id,"测试失败记录"))
        let done = try engine.experiment(.finish(first.id,result,packed)).decoded(DecisionExperiment.Result.self)
        XCTAssertTrue(done.independent)
        let replay = try await api.evaluateExperiment(first.id,account:"default")
        XCTAssertEqual(done,replay)
        let second = DecisionTrial(id:UUID(),run:key,variant:"all",start:"2026-11-09",end:"2026-11-13",question:"相同区间的另一变体")
        engine.now = try ResearchDataset.time(.text("2026-11-07T11:00:00+08:00"))
        try engine.lock(ref,trial:second)
        engine.now = try ResearchDataset.time(.text("2026-11-13T16:00:00+08:00"))
        let secondLock = try XCTUnwrap(try engine.experiments()[id]?.first { $0.id == second.id }?.lock)
        let reused = try DecisionExperiment.evaluate(.object(changed),lock:secondLock)
        let outcome = try engine.experiment(.finish(second.id,reused,PortfolioHistory.pack(PortfolioHistory.encoded(.object(changed)))))
        XCTAssertEqual(outcome["independent"],.bool(false))
        let records = try await files(api)
        XCTAssertEqual(records.first?.experiments.count,2)
        XCTAssertEqual(records.first?.experiments.first { $0.id == first.id }?.failures.count,1)
        XCTAssertEqual(try PortfolioOperation.snapshot(key).execute(db,scope:scope),selectionBefore)
        let (guest,_) = await windows(root)
        do { _ = try await guest.evaluateExperiment(first.id,account:"default"); XCTFail("读取其他访客的实验") }
        catch APIError.http(status:404,detail:_) {}
    }
}
