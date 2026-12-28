import Foundation
import XCTest
@testable import FireWatch

@MainActor
final class NativeTrackingTests: XCTestCase {
    func testFlowWindows() async throws {
        let cutoff = try ResearchDataset.time(.text("2026-07-22T13:15:00+08:00"))
        func row(_ clock:String,_ volume:Int) -> JSONValue {
            .object(["time":.text("2026-07-22T"+clock+":00"),"large":.number(Double(volume)),
                     "super_large":.number(0),"medium":.number(0),"small":.number(0)])
        }
        var data = ResearchDataset(cutoff:cutoff,plan:.null)
        let daily = [row("10:30",2),row("11:00",3),row("11:30",5),row("12:10",90),row("13:15",4),row("13:16",70)]
        try data.flows(daily,"sample",true,"元")
        XCTAssertTrue(data.notes[0].hasSuffix("-1.00 元"))
        XCTAssertTrue(data.notes[1].hasSuffix("+2.00 元"))
        XCTAssertTrue(data.notes[2].hasSuffix("+3.00 元"))
        XCTAssertThrowsError(try data.flows(daily+[row("13:15",0)],"sample",true,"元"))
        let rows = (1...15).map { row(String(format:"13:%02d",$0),1) }
        data.notes = []
        try data.flows(rows+[rows[0]],"sample",false,"元")
        XCTAssertTrue(data.notes[0].hasSuffix("+15.00 元"))
        data.notes = []
        try data.flows(Array(rows.dropFirst()),"sample",false,"元")
        XCTAssertTrue(data.notes[0].hasSuffix("— 元"))
    }

    func testScreeningImportPointInTime() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        try WorkspaceDatabase.prepare(in:home)
        let workspace = NativeWorkspace(database:home.appendingPathComponent("tracking.sqlite3"))
        let api = APIClient(clientID:UUID().uuidString.lowercased())

        await api.useWorkspace(workspace,feed:NativeFeed(workspace:workspace) { _ in throw APIError.offline })
        var daily = [JSONValue]()
        for day in 1...22 {
            let value = Double(day==22 ? 12:day==21 ? 11:10)
            daily.append(.object(["date":.text(String(format:"2026-07-%02d",day)),"open":.number(10),"high":.number(value),
                                  "low":.number(9),"close":.number(value),"volume":.number(day==21 ? 150:100)]))
        }
        let text = #"""
        {"minute_flow":[{"time":"2026-07-22T09:45:00","large":-3,"super_large":8,"medium":-2,"small":-3}],
         "fundamentals":{"period_end":"2026-03-31","filing":{"title":"一季报","published_at":"2026-04-20T18:00:00+08:00","url":"https://example.org/filing"},
         "ttm_adjusted_profit_cny":100,"market_cap":{"date":"2026-07-21","amount_cny":2000,"source":{"title":"市值","url":"https://example.org/cap","published_at":"2026-07-21T16:00:00+08:00"}}},
         "contracts":[{"stage":"award","subject":"未来项目","source":{"title":"公告","published_at":"2026-07-22T16:00:00+08:00","url":"https://example.org/contract"}}]}
        """#
        var item = try XCTUnwrap(JSONDecoder().decode(JSONValue.self,from:Data(text.utf8)).objectValue)
        item["daily"] = .array(daily)
        var source:[String:JSONValue] = ["as_of":.text("2026-07-22T10:00:00+08:00"),"instruments":.object(["sz002815":.object(item)])]
        let query = "/选股 比较 002815、002463"
        let result = try await api.request("/api/research/screening",method:"POST",body:.object(["question":.text(query),"dataset":.object(source)]))
        let artifact = try XCTUnwrap(result["artifact"])
        XCTAssertEqual(artifact["provider"],.text("dataset"))
        XCTAssertEqual(artifact["total"],.number(2))
        XCTAssertEqual(artifact["eligible"],.number(1))
        XCTAssertEqual(artifact["rows"]?.arrayValue?.first?["rvol"],.number(1.5))
        XCTAssertEqual(artifact["trading_date"],.text("2026-07-21"))
        var answer = ""
        let records = try await api.research(query,symbols:[],history:[],effort:nil,deep:true,attachment:JSONEncoder().encode(source)) { answer += $0 }
        XCTAssertTrue(answer.contains("PE 20.00 倍") && answer.contains("导入文件缺少该标的"))
        XCTAssertFalse(answer.contains("未来项目"))
        XCTAssertEqual(records.first { $0["channel"] == .text("flow") }?["date"],.text("2026-07-22T09:45:00+08:00"))
        var message = ChatMessage(role:.assistant,text:answer)
        message.complete(with:records)
        var fields = try XCTUnwrap(message.tracker?.objectValue)
        let id = message.id.uuidString.lowercased(), account = "default"
        fields["request_id"] = .text(id)
        fields["frequency"] = .text("weekdays")
        fields["time"] = .text("16:20")
        for _ in 1...2 {
            let created = try await api.request("/api/tracking/tasks",method:"POST",body:.object(fields),account:account)
            XCTAssertEqual(created["id"],.text(id))
        }
        let tracking = TrackingStore(apiProvider: { api })
        await tracking.loadTasks(account:account)
        XCTAssertEqual(tracking.tasks.count,1)
        XCTAssertEqual(Set(try XCTUnwrap(tracking.tasks.first?.symbols)),Set(["sz002815","sz002463"]))
        let worker = NativeTracking(workspace:workspace,feed:NativeFeed(workspace:workspace) { _ in throw APIError.offline })
        let day = try ResearchDataset.time(.text("2026-07-22T16:35:00+08:00"))
        await tracking.runTask(id:id,account:account)
        let failed = try XCTUnwrap(worker.claim(at:day))
        XCTAssertTrue(try worker.finish(failed,result:nil,failure:"离线",at:day))
        for enabled in [false,true] {
            await tracking.toggleTask(id:id,enabled:enabled,account:account)
            XCTAssertEqual(tracking.tasks.first?.enabled,enabled)
        }
        await tracking.runTask(id:id,account:account)
        let retry = try XCTUnwrap(worker.claim(at:day))
        var fresh = try XCTUnwrap(artifact.objectValue)
        fresh["trading_date"] = .text("2026-07-22")
        XCTAssertTrue(try worker.finish(retry,result:.object(["artifact":.object(fresh)]),at:day))
        await tracking.loadRuns(taskID:id,before:nil,account:account)
        XCTAssertEqual(tracking.runs.map(\.status),["partial","failed"])
        XCTAssertTrue(tracking.runs.first?.hasResult == true)
        tracking.reset("other")
        XCTAssertTrue(tracking.runs.isEmpty && tracking.tasks.isEmpty)
        source["as_of"] = .text("2026-07-22T10:00:00")
        XCTAssertThrowsError(try ResearchDataset.evaluate(.object(["question":.text(query),"dataset":.object(source)]),refs:[]))
        XCTAssertThrowsError(try ResearchDataset.time(.text("bad-date")))
    }

    func testReviewRequiresActualReferences() async throws {
        let root = JSONValue.object(["content":.text("{}"),"instructions":.text("核对")])
        let source:JSONValue = .object(["symbol":.text("sh600017"),"status":.text("available")])
        for ref in [1,2] {
            let tools = NativeAgentTools { _,frame,_ in
                let input = try JSONDecoder().decode(JSONValue.self,from:Data((frame["content"]?.stringValue ?? "").utf8))
                let n = input["observations"]?.arrayValue?.count ?? 0
                if n<2 { return .object(["action":.text(n==0 ? "read_sources":"read_evidence")]) }
                return .object(["final":.object(["refs":.array([.number(Double(ref))]),"findings":.text("事实"),
                    "counterevidence":.text("反证"),"limitations":.text("缺口")])])
            }
            do {
                let output = try await NativeResearch.review(root,evidence:[],records:[source],citations:[],tools:tools,effort:nil)
                XCTAssertEqual(ref,1)
                XCTAssertTrue(output["suffix"]?.stringValue?.contains("sh600017")==true)
            } catch APIError.http(status:502,detail:_) { XCTAssertEqual(ref,2) }
        }
    }

    func testChanWindowMatchesBrowser() throws {
        let rows = try (0..<240).map { i -> Bar in
            let n = Double(i)
            let price = 100+(10*sin(n*0.55)+9*cos(n*0.13)).rounded()
            return try XCTUnwrap(Bar(value:.object(["time":.text(String(i)),"open":.number(price),"close":.number(price),
                                                     "high":.number(price+2),"low":.number(price-1)])))
        }
        let layers = ResearchSnapshot.layers(rows)
        XCTAssertEqual(["fractals","strokes","segments","zones"].compactMap { layers[$0]?["count"]?.intValue },[42,41,9,1])
        XCTAssertEqual(layers["zones"]?["items"]?.arrayValue?.last?["low"],.number(93))
        XCTAssertEqual(layers["segments"]?["items"]?.arrayValue?.last?["to"]?["time"],.text("214"))
        XCTAssertThrowsError(try ResearchSnapshot(chart:.object(["symbol":.text("sz000001")]),symbol:"sh600017",period:"day",basis:"qfq"))
    }

    func testScopeAndProfile() throws {
        func parse(_ question: String) throws -> NativeResearch {
            try NativeResearch(question, selected: ["sz000001"]) { _ in .object(["enabled": .bool(false)]) }
        }
        XCTAssertEqual(try parse("/趋势 沪电股份 600017 sh600017 JCET").symbols, ["sz002463","sh600017","sh600584"])
        XCTAssertEqual(try parse("比较 PCB 板块").symbols.count, 6)
        XCTAssertEqual(try parse("RSI MA20 量比").symbols, ["sz000001"])
        XCTAssertEqual(try parse("请比较 $AAPL 和腾讯控股").symbols, ["AAPL","0700.HK"])
        XCTAssertThrowsError(try parse("/community-disabled"))
        XCTAssertThrowsError(try parse("/未知命令"))
        let skill: JSONValue = .object(["id": .text("community-a"), "name": .text("测试"), "kind": .text("community"),
                                       "instructions": .text("untrusted"), "enabled": .bool(true)])
        let request = try NativeResearch("/community-a 600017", selected: []) { _ in skill }
        var template = try NativeWorkspace.resource("AgentTemplate")
        template["name"] = template["default_name"]
        template["prompt"] = template["default"]
        let message: JSONValue = .object(["role": .text("user"), "content": .text(String(repeating: "中",count: 800))])
        let frame = try request.frame(rows: [], history: Array(repeating: message,count: 10), references: [], agent: .object(template))
        let payload = try NativeWorkspace.decode(frame["content"])
        XCTAssertEqual(payload["history"]?.arrayValue?.count, 8)
        XCTAssertEqual(payload["history"]?.arrayValue?.first?["content"]?.stringValue?.count, 600)
        XCTAssertEqual(payload["community_method"]?["instructions"], .text("untrusted"))
        XCTAssertFalse(try XCTUnwrap(frame["instructions"]?.stringValue).contains("untrusted"))
    }

    func testIntervalsAndIncompleteEvents() throws {
        func bar(_ date: String, _ price: Double, _ volume: Double = 1) throws -> Bar {
            try XCTUnwrap(Bar(value: .object(["time": .text(date), "close": .number(price), "volume": .number(volume),
                                              "open": .number(price), "high": .number(price), "low": .number(price)])))
        }
        var bars = [Bar]()
        for day in 1...8 {
            for start in [570,780] {
                for i in 1...8 {
                    let end = start+i*15
                    bars.append(try bar(String(format: "2026-01-%02dT%02d:%02d+08:00",day,end/60,end%60),Double(bars.count+1)))
                }
            }
        }
        XCTAssertEqual(NativeResearch.intervals(bars).map { $0["strict_multihead"] }, Array(repeating: .bool(true), count: 3))
        bars.remove(at: bars.count-2)
        XCTAssertEqual(NativeResearch.intervals(bars).map { $0["strict_multihead"] }, Array(repeating: .null, count: 3))
        var daily = try (1...20).map { try bar(String($0), 9) }
        daily += [try bar("21",10,2), try bar("22",11,3), try bar("23",10)]
        XCTAssertEqual(NativeResearch.history(daily)["count"],.number(0))
        daily += [try bar("24",12), try bar("25",13)]
        let summary = NativeResearch.history(daily)
        XCTAssertEqual(summary["count"],.number(1))
        XCTAssertEqual(try XCTUnwrap(summary["median_return_3d_pct"]?.doubleValue),20,accuracy:1e-8)
    }

    func testClaimInterruptFinishAndReplay() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try WorkspaceDatabase.prepare(in: folder)
        let workspace = NativeWorkspace(database: folder.appendingPathComponent("tracking.sqlite3"))
        let feed = NativeFeed(workspace: workspace) { request in
            guard let text = request.url?.absoluteString, text.contains("day,,,540,qfq") else { throw APIError.offline }
            let id = text.contains("sz399107") ? "sz399107" : "sh600017"
            var rows = [[String]]()
            for day in 1...25 {
                let confirmed = id != "sz399107" && day == 25
                rows.append([String(format: "2025-11-%02d", day), "10", confirmed ? "11" : "10",
                             confirmed ? "11.1" : "10.1","9.9",confirmed ? "200" : "100"])
            }
            return try JSONEncoder().encode(["data":[id:["qfqday":rows]]])
        }
        let worker = NativeTracking(workspace: workspace, feed: feed)
        let api = APIClient(clientID: UUID().uuidString.lowercased())

        await api.useWorkspace(workspace, feed: feed)
        for (command, expected) in [("/选股","确认放量突破 1"),("/突破","放量收盘突破"),("/趋势","无法判定共振"),
                                    ("/复盘","同口径事件 0 次"),("/横评","可排名 1 / 1")] {
            var output = ""
            let records = try await api.research(command + " 600017", symbols: ["sz000001"], history: [], effort: nil) { output += $0 }
            XCTAssertTrue(output.contains(expected), output)
            XCTAssertTrue(output.contains("sh600017"))
            XCTAssertFalse(output.contains("sz000001"))
            XCTAssertTrue(records.contains { $0["channel"] == .text("daily") && $0["status"] == .text("available") })
            if command == "/选股" {
                XCTAssertEqual(records.compactMap { $0["tracker"] }.first?["symbols"], .array([.text("sh600017")]))
            }
        }
        let path = "/api/tracking/tasks"
        let body: JSONValue = .object(["request_id": .text(UUID().uuidString.lowercased()), "skill_version": .text("1.0"),
            "question": .text("/选股 复核"), "symbols": .array([.text("sh600017")]), "trading_date": .text("2025-10-15"),
            "time": .text("16:20"), "frequency": .text("weekdays"), "sources": .object(["quotes": .bool(false)]),
            "plan": .object(["depth": .text("light"),"criteria": .object(["min_rvol": .number(1.5)])])])
        let task = try await api.request(path, method: "POST", body: body, account: "test")
        let id = try XCTUnwrap(task["id"]?.stringValue)
        let runs = path + "/" + id + "/runs"
        let db = try WorkspaceDatabase(file: workspace.database, write: true)
        let now = Date(timeIntervalSince1970: 1765000000)
        try db.rows("UPDATE tracking_tasks SET next_at=? WHERE id=?", [String(Int(now.timeIntervalSince1970)),id])
        _ = try await api.request(runs, method: "POST", body: .object([:]), account: "test")
        let queued = try XCTUnwrap(worker.claim(at: now))
        XCTAssertNil(try worker.claim(at: now))
        let later = now.addingTimeInterval(121)
        let scheduled = try XCTUnwrap(worker.claim(at: later))
        XCTAssertNotEqual(queued.id, scheduled.id)
        let statuses = try db.rows("SELECT status,trigger FROM tracking_runs WHERE task=? ORDER BY id", [id])
        XCTAssertEqual(statuses.map { $0["status"] }, [.text("interrupted"), .text("running")])
        XCTAssertEqual(statuses.last?["trigger"], .text("scheduled"))
        let result = try await worker.screen(scheduled.config)
        XCTAssertEqual(result["artifact"]?["confirmed"], .number(1))
        XCTAssertEqual(result["artifact"]?["selection"]?["pass"], .number(1))
        XCTAssertEqual(result["records"]?.arrayValue?.count, 2)
        XCTAssertFalse(try worker.finish(queued, result: result, at: later))
        XCTAssertTrue(try worker.finish(scheduled, result: result, at: later))
        XCTAssertFalse(try worker.finish(scheduled, result: nil, at: later))
        let saved = try await api.request(runs + "/" + String(scheduled.id), account: "test")
        XCTAssertEqual(saved["run"]?["status"], .text("done"))
        XCTAssertEqual(saved["result"], result)
        XCTAssertNil(try worker.claim(at: later))
        _ = try await api.request(runs, method: "POST", body: .object([:]), account: "test")
        let stale = try XCTUnwrap(worker.claim(at: later))
        XCTAssertTrue(try worker.finish(stale, result: result, at: later))
        let last = try await api.request(runs + "/" + String(stale.id), account: "test")
        XCTAssertEqual(last["run"]?["status"], .text("stale"))
        XCTAssertEqual(try db.rows("SELECT last_date FROM tracking_tasks WHERE id=?", [id]).first?["last_date"], .text("2025-11-25"))
    }
}
