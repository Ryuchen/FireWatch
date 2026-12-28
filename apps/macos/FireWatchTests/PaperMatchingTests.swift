import Foundation
import XCTest
@testable import FireWatch

final class PaperMatchingTests: XCTestCase {
    @MainActor
    func testOnlySelectedOrderLinksToOriginalDecisionAfterRevision() async throws {
        let (api,_,home) = try await clients()
        let account = "opening"
        let sample = try JSONDecoder().decode(JSONValue.self,from:Data(contentsOf:home.appendingPathComponent("sample.json")))
        let archive = try await api.request("/api/research/portfolio-backtests",method:"POST",body:sample,account:account)
        let run = try XCTUnwrap(archive["id"]?.stringValue)
        let db = try WorkspaceDatabase(file:home.appendingPathComponent("tracking.sqlite3"),write:true)
        let scope = [await api.clientID,account]
        let now = try ResearchDataset.time(.text("2026-11-16T09:32:00+08:00"))
        let service = PaperStrategies(db:db,scope:scope,at:now,market:home.appendingPathComponent("market.sqlite3"))
        let paper = NativePaper(db:db,owner:scope[0],account:account)
        _ = try paper.execute(.fund,body:.object(["currency":.text("CNY"),"initial":.text("100000")]))
        let deployed = try service.execute(.deploy,input:.object(["run":.text(run),"variant":.text("all")]))
        let strategy = try XCTUnwrap(deployed["id"]?.stringValue)
        let plan = UUID().uuidString.lowercased()
        let symbols = ["sh600017","sh600018"]
        let orders = symbols.map { code in
            JSONValue.object(["symbol":.text(code),"side":.text("buy"),"reference":.number(10),"reason":.text("验证部分成交"),
                              "id":.text(UUID().uuidString.lowercased()),"level":.number(9.8)])
        }
        let payload = JSONValue.object(["capital":.number(10_000_000),"revision":.number(1),"orders":.array(orders)])
        try db.rows("""
            INSERT INTO paper_strategy_plans(id,strategy,signal_day,execution_day,payload)
            VALUES(?,?,'2026-11-13','2026-11-16',?)
            """,[plan,strategy,try service.json(payload)])
        var quotes = [String:Quote]()
        for order in orders {
            let symbol = try XCTUnwrap(order["symbol"]?.stringValue)
            try db.rows("""
                INSERT INTO paper_strategy_order_events(plan,order_id,symbol,side,state,at,data) VALUES(?,?,?,'buy','pending',?,?)
                """,[plan,try XCTUnwrap(order["id"]?.stringValue),symbol,service.stamp,try service.json(order)])
            quotes[symbol] = Quote(value:.object(["symbol":.text(symbol),"quote_currency":.text("CNY"),"source":.text("tencent"),
                "as_of":.text("2026-11-16T09:31:58+08:00"),"previous_close":.number(10),"open":.number(10),"volume":.number(4000),
                "ask":.array([.object(["price":.number(9.99),"size":.number(250)])])]))
        }
        let serviceDecision = NativeDecision(db:db,scope:scope,now:now.addingTimeInterval(-60))
        func save(_ operation: DecisionEdit) throws -> DecisionRef {
            try db.transaction(write:true) {
                try serviceDecision.execute(write:true,body:.encoding(DecisionRequest(operation:operation))).decoded(DecisionRef.self)
            }
        }
        var buy = samplePlan(.buy)
        buy.quantity = 500
        let id = UUID().uuidString.lowercased()
        let ref = try save(.save(id:id,edit:0,base:0,plan:buy,publish:true))
        let target = plan + "/" + (try XCTUnwrap(orders[0]["id"]?.stringValue))
        let other = plan + "/" + (try XCTUnwrap(orders[1]["id"]?.stringValue))
        XCTAssertThrowsError(try save(.attach(ref,kind:.order,target:other)))
        _ = try save(.attach(ref,kind:.order,target:target))
        buy.change = "数量复核"
        buy.quantity = 300
        _ = try save(.save(id:id,edit:1,base:1,plan:buy,publish:true))
        func execute() throws -> JSONValue {
            try db.transaction(write:true) {
                try service.opening(strategy,plan,preview:false,input:.object(["revision":.number(1),"matching":.text("book_ioc")]),quotes:quotes)
            }
        }
        try db.rows("CREATE TEMP TRIGGER fail_bind BEFORE INSERT ON decision_links WHEN NEW.kind='paper' BEGIN SELECT RAISE(ABORT,'test'); END")
        XCTAssertThrowsError(try execute())
        XCTAssertTrue(try db.rows("SELECT 1 FROM paper_fills WHERE account=?",[account]).isEmpty)
        try db.rows("DROP TRIGGER fail_bind")
        let result = try execute()
        XCTAssertEqual(try execute(),result)
        let list = try await files(api,account:account)
        let file = try XCTUnwrap(list.first)
        XCTAssertTrue(file.activeLinks(2).isEmpty)
        XCTAssertEqual(file.activeLinks(1).filter { $0.kind == .order }.map(\.state),["partial"])
        XCTAssertEqual(file.activeLinks(1).filter { $0.kind == .backtest }.map(\.target),[run])
        XCTAssertEqual(file.activeLinks(1).compactMap(\.fill).map(\.symbol),["sh600017"])
        XCTAssertEqual(file.activeLinks(1).compactMap(\.fill).map(\.quantity),[200])
        XCTAssertEqual(try db.rows("SELECT 1 FROM paper_fills WHERE account=?",[account]).count,2)
    }

    @MainActor
    func testPrepareFromWarehouseAndRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        try WorkspaceDatabase.prepare(in:directory)
        let workspace = NativeWorkspace(database:directory.appendingPathComponent("tracking.sqlite3"))
        let db = try WorkspaceDatabase(file:workspace.database,write:true)
        let market = try WorkspaceDatabase(file:workspace.marketURL,write:true)
        let scope = [UUID().uuidString.lowercased(),"test"]
        let now = try Date("2026-06-09T15:01:00+08:00",strategy:.iso8601)
        let service = PaperStrategies(db:db,scope:scope,at:now,market:workspace.marketURL)
        let atOpen = PaperStrategies(db:db,scope:scope,at:now.addingTimeInterval(66540),market:workspace.marketURL)
        XCTAssertThrowsError(try atOpen.planDays())
        let spec = try NativeStrategy.spec(.object([:]))
        let code = "sh600017"
        let config = JSONValue.object(["names":.object([code:.text("示例")]),"groups":.array([])])
        let version = try PortfolioSimulation.version(config,engine:1,spec:spec,top:false,walk:false,rules:try XCTUnwrap(spec["rules"]?.objectValue))
        try db.rows("INSERT INTO paper_strategies VALUES('s',?,?,'r','all','test',?,?)",
                    scope+[try XCTUnwrap(version.stringValue),try service.json(config)])
        let paper = NativePaper(db:db,owner:scope[0],account:scope[1])
        _ = try paper.execute(.fund,body:.object(["currency":.text("CNY"),"initial":.text("100000")]))
        let input = try service.preparation("s")
        XCTAssertEqual(input["execution"],.text("2026-06-10"))
        do {
            _ = try await PaperStrategies.generate(input,workspace:workspace,feed:nil)
            XCTFail("空仓库不能生成计划")
        } catch PortfolioHistory.Missing.market {}
        try market.transaction(write:true,schema:0) {
            for i in 0...34 {
                let stamp = now.addingTimeInterval(Double(-i*86400)).ISO8601Format(PortfolioHistory.dayFormat)
                for (id,basis) in [(code,"raw"),(code,"qfq"),(PortfolioHistory.benchmark,"raw")] {
                    let confirmed = i == 0 && id == code
                    try market.rows("INSERT INTO bars VALUES(?,?,?,10,?,9,?,?,NULL,'tencent')",
                                    [id,basis,stamp,confirmed ? "11":"10",confirmed ? "11":"10",confirmed ? "200":"100"])
                }
            }
        }
        let payload = try await PaperStrategies.generate(input,workspace:workspace,feed:nil)
        XCTAssertEqual(payload["orders"]?.arrayValue?.count,1)
        try db.rows("UPDATE paper_wallets SET initial=initial+1")
        XCTAssertThrowsError(try db.transaction(write:true) { try service.savePlan("s",expected:input,payload:payload) })
        try db.rows("UPDATE paper_wallets SET initial=initial-1")
        let result = try db.transaction(write:true) { try service.savePlan("s",expected:input,payload:payload) }
        let decoded = try JSONDecoder().decode(PaperPlanDTO.self,from:JSONEncoder().encode(result))
        XCTAssertEqual(decoded.orders.first?.symbol,code)
        XCTAssertFalse(decoded.canExecute)
        XCTAssertEqual(try db.transaction(write:true) { try service.savePlan("s",expected:input,payload:payload) },result)
        XCTAssertEqual(try db.rows("SELECT * FROM paper_strategy_order_events WHERE state='pending'").count,1)

        var pending = try XCTUnwrap(payload.objectValue)
        pending["pending_data"] = .text("缺行情")
        pending["revision"] = .number(1)
        try db.rows("UPDATE paper_strategy_plans SET payload=?",[try service.json(.object(pending))])
        let queue = PaperQueue(workspace:workspace,feed:NativeFeed(workspace:workspace))
        let state = try db.transaction(write:true) { try service.enqueue("s") }
        XCTAssertEqual(state["partial_plan"],.bool(true))
        let old = try XCTUnwrap(queue.claim(at:now))
        XCTAssertNil(try queue.claim(at:now))
        let retry = try XCTUnwrap(queue.claim(at:now.addingTimeInterval(120)))
        XCTAssertFalse(try queue.finish(old,at:now.addingTimeInterval(121),input:input,payload:payload))
        XCTAssertFalse(try queue.finish(retry,at:now.addingTimeInterval(121)))
        XCTAssertNil(try queue.claim(at:now.addingTimeInterval(420)))
        let again = now.addingTimeInterval(421)
        let latest = try XCTUnwrap(queue.claim(at:again))
        let checked = try queue.input(latest,at:again)
        let fresh = try await PaperStrategies.generate(checked,workspace:workspace,feed:nil)
        XCTAssertTrue(try queue.finish(latest,at:again,input:checked,payload:fresh))
        XCTAssertFalse(try queue.finish(latest,at:again,input:checked,payload:fresh))
        let final = try service.preparation("s")["existing"]
        XCTAssertEqual(final?["id"],result["id"])
        XCTAssertEqual(final?["revision"],.number(2))
        XCTAssertEqual(final?["orders"],result["orders"])
        XCTAssertEqual(try db.rows("SELECT * FROM paper_strategy_order_events").count,1)
        XCTAssertEqual(try service.jobStatus("s"),.null)

        let missing = "sz000001"
        let both = JSONValue.object(["names":.object([code:.text("示例"),missing:.text("缺数")]),"groups":.array([])])
        let second = try PortfolioSimulation.version(both,engine:1,spec:spec,top:false,walk:false,rules:try XCTUnwrap(spec["rules"]?.objectValue))
        try db.rows("INSERT INTO paper_strategies VALUES('s2',?,?,'r2','all','test',?,?)",
                    scope+[try XCTUnwrap(second.stringValue),try service.json(both)])
        let initial = try service.preparation("s2")
        var strict = try XCTUnwrap(initial.objectValue)
        var header = try XCTUnwrap(strict["header"]?.objectValue)
        header["ranking_policy"] = .text("complete")
        strict["top"] = .bool(true)
        strict["header"] = .object(header)
        let blocked = try await PaperStrategies.generate(.object(strict),workspace:workspace,feed:nil,partialPlan:true)
        XCTAssertEqual(blocked["orders"],.array([]))
        XCTAssertTrue(blocked["pending_data"]?.stringValue?.contains(missing)==true)
        let partial = try await PaperStrategies.generate(initial,workspace:workspace,feed:nil,partialPlan:true)
        XCTAssertEqual(partial["orders"]?.arrayValue?.count,1)
        XCTAssertEqual(partial["skipped"]?.arrayValue?.first?["symbol"],.text(missing))
        let saved = try db.transaction(write:true) { try service.savePlan("s2",expected:initial,payload:partial) }
        let savedID = try XCTUnwrap(saved["id"]?.stringValue)
        let orderID = try XCTUnwrap(saved["orders"]?.arrayValue?.first?["id"]?.stringValue)
        XCTAssertEqual(saved["revision"],.number(1))
        XCTAssertEqual(try atOpen.jobStatus("s2")["status"],.text("expired"))
        XCTAssertNil(try queue.claim(at:now.addingTimeInterval(299)))
        let due = now.addingTimeInterval(300)
        let job = try XCTUnwrap(queue.claim(at:due))
        XCTAssertFalse(try queue.finish(job,at:due,input:initial,payload:partial))
        XCTAssertEqual(try service.jobStatus("s2")["partial_plan"],.bool(true))
        XCTAssertEqual(try service.describePlan(service.plan("s2",savedID))["revision"],.number(1))
        let cancelled = try db.transaction(write:true) {
            try service.execute(.cancel("s2",savedID,orderID),input:.object(["revision":.number(1)]))
        }
        XCTAssertEqual(cancelled["revision"],.number(2))
        try market.rows("INSERT INTO bars SELECT ?,basis,ts,open,high,low,close,volume,amount,provider FROM bars WHERE symbol=?",[missing,code])
        let later = due.addingTimeInterval(300)
        let recheck = try XCTUnwrap(queue.claim(at:later))
        let update = try queue.input(recheck,at:later)
        let ready = try await PaperStrategies.generate(update,workspace:workspace,feed:nil,partialPlan:true)
        XCTAssertNil(ready["pending_data"])
        XCTAssertTrue(try queue.finish(recheck,at:later,input:update,payload:ready))
        let revised = try service.preparation("s2")["existing"]
        XCTAssertEqual(revised?["id"],saved["id"])
        XCTAssertEqual(revised?["revision"],.number(3))
        XCTAssertEqual(try service.orders(savedID,try NativeWorkspace.decode(service.plan("s2",savedID)["payload"])).0.map { $0["symbol"] },[.text(missing)])
        XCTAssertEqual(try service.jobStatus("s2"),.null)
        try market.rows("DELETE FROM bars WHERE symbol=?",[PortfolioHistory.benchmark])
        let noBenchmark = try await PaperStrategies.generate(initial,workspace:workspace,feed:nil,partialPlan:true)
        XCTAssertEqual(noBenchmark["orders"],.array([]))
        XCTAssertTrue(noBenchmark["pending_data"]?.stringValue?.contains("深证")==true)
    }

    func testOpeningAndIOCReconciliation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        try WorkspaceDatabase.prepare(in:directory)
        let db = try WorkspaceDatabase(file:directory.appendingPathComponent("tracking.sqlite3"),write:true)
        let scope = [UUID().uuidString.lowercased(),"test"]
        let now = try Date("2026-06-10T09:32:00+08:00",strategy:.iso8601)
        let service = PaperStrategies(db:db,scope:scope,at:now,market:directory.appendingPathComponent("market.sqlite3"))
        let paper = NativePaper(db:db,owner:scope[0],account:scope[1])
        _ = try paper.execute(.fund,body:.object(["currency":.text("CNY"),"initial":.text("100000")]))
        let code = "sh600017"
        let spec = try NativeStrategy.spec(.object(["rules":.object(["gross_exposure_pct":.number(30)])]))
        let config = JSONValue.object(["definition":.object(["spec":spec])])
        let version = try PortfolioSimulation.version(config,engine:1,spec:spec,top:true,walk:false,rules:try XCTUnwrap(spec["rules"]?.objectValue))
        func create(_ strategy: String, _ plan: String, signal: String = "2026-06-09", buyID: JSONValue? = nil) throws {
            if buyID == nil {
                try db.rows("INSERT INTO paper_strategies VALUES(?,?,?,?,'top','test',?,?)",
                            [strategy]+scope+[strategy,try XCTUnwrap(version.stringValue),try service.json(config)])
            }
            var order: [String:JSONValue] = ["id":.text(UUID().uuidString.lowercased()),"symbol":.text(code),
                "side":.text(buyID == nil ? "buy":"sell"),"reference":.number(10),"level":.number(9.8),"reason":.text("测试")]
            order["buy_id"] = buyID
            let payload: JSONValue = .object(["capital":.number(10000000),"orders":.array([.object(order)]),"revision":.number(1)])
            try db.rows("INSERT INTO paper_strategy_plans(id,strategy,signal_day,execution_day,payload) VALUES(?,?,?,'2026-06-10',?)",
                        [plan,strategy,signal,try service.json(payload)])
        }
        let level: JSONValue = .object(["price":.number(9.99),"size":.number(250)])
        func quote(_ ask: [JSONValue], time:String = "09:31:58") throws -> Quote {
            try XCTUnwrap(Quote(value:.object(["symbol":.text(code),"quote_currency":.text("CNY"),"source":.text("tencent"),
                "as_of":.text("2026-06-10T"+time+"+08:00"),"previous_close":.number(10),"open":.number(10),"volume":.number(4000),
                "ask":.array(ask),"bid":.array([.object(["price":.number(10),"size":.number(1000)])])])))
        }
        let book = try quote([level])
        func run(_ strategy:String,_ id:String,_ q:Quote?,preview:Bool = false, revision:Int = 1, mode:String = "book_ioc") throws -> JSONValue {
            try db.transaction(write:!preview) {
                try service.opening(strategy,id,preview:preview,input:.object(["revision":.number(Double(revision)),"matching":.text(mode)]),
                                    quotes:q.map { [code:$0] } ?? [:])
            }
        }
        try create("one","buy")
        let preview = try run("one","buy",book,preview:true)
        let pending = preview["orders"]?.arrayValue?.first
        XCTAssertEqual(pending?["state"],.text("partial_ready"))
        XCTAssertEqual(pending?["quantity"],.number(200))
        XCTAssertEqual(pending?["risk"]?["matched_quantity"],.number(200))
        let decoded = try JSONDecoder().decode(PlanPreviewDTO.self,from:JSONEncoder().encode(preview))
        XCTAssertEqual(decoded.orders.first?.price?.value,9.99)
        XCTAssertEqual(decoded.orders.first?.book?.side,"ask")
        XCTAssertEqual(decoded.matching,"book_ioc")
        XCTAssertThrowsError(try run("one","buy",book,revision:0))
        XCTAssertThrowsError(try run("one","buy",nil))
        for invalid in [try quote([.null,level]),try quote([level],time:"09:32:01"),try quote([level],time:"09:30:10")] {
            let blocked = try run("one","buy",invalid,preview:true)
            XCTAssertEqual(blocked["orders"]?.arrayValue?.first?["state"],.text("blocked"))
        }
        try db.rows("CREATE TEMP TRIGGER stop_receipt BEFORE INSERT ON paper_strategy_order_events BEGIN SELECT RAISE(ABORT,'receipt failure'); END")
        XCTAssertThrowsError(try run("one","buy",book))
        try db.rows("DROP TRIGGER stop_receipt")
        XCTAssertTrue(try db.rows("SELECT * FROM paper_fills").isEmpty)
        XCTAssertTrue(try db.rows("SELECT * FROM paper_strategy_lots").isEmpty)
        XCTAssertEqual(try db.rows("SELECT cash FROM paper_wallets").first?["cash"],preview["cash_before"])
        let saved = try run("one","buy",book)
        let fill = try XCTUnwrap(saved["outcome"]?.arrayValue?.first)
        XCTAssertEqual(fill["state"],.text("partial"))
        XCTAssertEqual(try run("one","buy",nil),saved)
        XCTAssertThrowsError(try run("one","buy",book,preview:true))
        XCTAssertEqual(try db.rows("SELECT cash FROM paper_wallets").first?["cash"],preview["cash_after"])
        try create("one","sell",signal:"2026-06-08",buyID:fill["fill_id"])
        let sale = try run("one","sell",book,mode:"open")
        XCTAssertEqual(sale["outcome"]?.arrayValue?.first?["state"],.text("filled"))
        XCTAssertTrue(try db.rows("SELECT * FROM paper_positions").isEmpty)
        try create("two","again")
        let next = try run("two","again",book)
        XCTAssertEqual(next["outcome"]?.arrayValue?.first?["state"],.text("unfilled"))
        XCTAssertEqual(next["outcome"]?.arrayValue?.first?["book"]?["used_shares"],.number(200))
        XCTAssertEqual(try db.rows("SELECT id FROM paper_fills").count,2)
        let url = try XCTUnwrap(URLComponents(string:"/orders?sort=day&direction=asc"))
        let initial = try service.orderHistory("one",url:url)
        let cursor = try XCTUnwrap(initial["through"]?.intValue)
        let fixed = try XCTUnwrap(URLComponents(string:"/orders?sort=day&direction=asc&through=\(cursor)&as_of=2026-06-10T09:32:00%2B08:00"))
        try db.rows("INSERT INTO paper_strategy_order_events(plan,order_id,symbol,side,state,at,data) VALUES('sell','extra','sh600017','sell','pending','2026-06-10T09:32:01+08:00','{}')")
        let later = PaperStrategies(db:db,scope:scope,at:now.addingTimeInterval(3600),market:service.market)
        XCTAssertEqual(try later.orderHistory("one",url:fixed),initial)
        let expired = try later.orderHistory("one",url:XCTUnwrap(URLComponents(string:"/orders?state=expired")))
        XCTAssertEqual(expired["items"]?.arrayValue?.first?["id"],.text("extra"))
        XCTAssertEqual(try later.events("one",planID:"sell",order:"extra")["events"]?.arrayValue?.last?["state"],.text("expired"))
        XCTAssertThrowsError(try later.orderHistory("one",url:XCTUnwrap(URLComponents(string:"/orders?sort=bad"))))
    }
}
