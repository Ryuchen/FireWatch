import XCTest
@testable import FireWatch

@MainActor
final class DecisionCheckTests: XCTestCase {
    let symbol = "sh600017"
    let day = "2026-07-22"

    private func tick(_ time: String) throws -> Date {
        try ResearchDataset.time(.text("2026-07-" + time + ":00+08:00"))
    }

    private func bar(_ day: String, _ close: Double, _ volume: Double = 100) -> JSONValue {
        .object(["time":.text(day),"close":.number(close),"open":.number(10),"low":.number(10),"high":.number(12),"volume":.number(volume)])
    }

    private func prices(_ rows: [JSONValue], _ overrides: [String:JSONValue] = [:]) -> DecisionPrices {
        var data: [String:JSONValue] = ["symbol":.text(symbol),"period":.text("day"),"source":.text("样本"),
            "stale":.bool(false),"currency":.text("CNY"),"adjustment":.text("raw"),"rows":.array(rows)]
        data.merge(overrides) { _, new in new }
        return DecisionPrices(.object(data), symbol: symbol)
    }

    private func job(_ plan: DecisionPlan, _ balance: DecisionBalance? = nil) -> DecisionClaim {
        DecisionClaim(ref:.init(id:"x",revision:1),lease:"",plan:plan,start:day,cursor:nil,days:[day],gaps:[],
                      balances: balance.map { [day:$0] } ?? [:],due:false,expired:false,disclosures:plan.announcements)
    }

    func testPriceAndClock() throws {
        var plan = samplePlan()
        plan.closeAbove = "11.00"
        let claim = job(plan)
        let calendar = try DecisionDay()
        for (clock,phase) in [("22T09:00",DecisionDay.Phase.pre), ("22T13:32",.trading), ("22T15:00",.post), ("25T10:00",.closed)] {
            XCTAssertEqual(calendar.phase(try tick(clock)),phase)
        }
        func status(_ price: DecisionPrices) -> DecisionCheck.Status? { claim.evaluate([symbol:price],calendar:calendar).first?.status }
        XCTAssertEqual(status(prices([bar(day,11)])),.clear)
        XCTAssertEqual(status(prices([bar(day,11.20)])),.hit)
        XCTAssertEqual(status(prices([bar("2026-07-21",12)])),.unknown)
        XCTAssertEqual(status(prices([])),.unknown)
        for input in [["stale":JSONValue.bool(true)], ["currency":.text("USD")], ["adjustment":.text("qfq")],
                      ["symbol":.text("sz000001")],["period":.text("week")]] {
            XCTAssertEqual(status(prices([bar(day,12)],input)),.unknown)
        }
    }

    func testWarehouseRejectsPrematureFutureOrInvalidClose() async throws {
        let root = try fixture()
        let workspace = NativeWorkspace(database:root.appendingPathComponent("tracking.sqlite3"))
        let db = try WorkspaceDatabase(file:workspace.marketURL,write:true)
        let symbol = "sz002815"
        let after = try tick("22T15:30")
        func lookup(_ now: Date) async throws -> DecisionPrices.Point? {
            let prices = try await DecisionPrices.load(symbol:symbol,feed:nil,workspace:workspace,now:now,days:[day])
            return prices.prices[day]
        }
        func sync(_ time: String) throws {
            try db.rows("INSERT OR REPLACE INTO bar_coverage VALUES(?,'raw',?,?,1,'fixture',?)",[symbol,day,day,day+"T"+time+":00+08:00"])
        }
        try db.rows("INSERT OR REPLACE INTO bars VALUES(?,'qfq',?,10,20,10,19,100,NULL,'fixture')",[symbol,day])
        try db.rows("INSERT OR REPLACE INTO bars VALUES(?,'raw',?,10,12,10,11.2,100,NULL,'fixture')",[symbol,day])
        for time in ["14:59","15:31"] {
            try sync(time)
            let invalid = try await lookup(after)
            XCTAssertNil(invalid)
        }
        try sync("15:10")
        let early = try await lookup(tick("22T14:59"))
        XCTAssertNil(early)
        let valid = try await lookup(after)
        XCTAssertEqual(valid?.close,11.2)
        XCTAssertEqual(valid?.volume,100)
        XCTAssertEqual(valid?.source,"fixture")
        try db.rows("UPDATE bars SET high=11 WHERE symbol=? AND basis='raw' AND ts=?",[symbol,day])
        let invalid = try await lookup(after)
        XCTAssertNil(invalid)
    }

    func testBriefToDecisionToFillToNextDraft() async throws {
        let (api,_,root) = try await clients()
        let db = try WorkspaceDatabase(file:root.appendingPathComponent("tracking.sqlite3"),write:true)
        let scope = [await api.clientID,"default"]
        var engine = NativeDecision(db:db,scope:scope,now:try tick("22T08:00"))
        let brief = try NativeBrief(.object(["market":.text("CN"),"watch":.array([.text(symbol)]),"kind":.text("pre")]),now:engine.now)
        let initial = try brief.snapshot(db,scope:scope,day:nil)
        let yesterday: NativeBrief.Row = ["date":.text("2026-07-21"),"close":.number(10),"range_high":.number(11),
                                          "volume_threshold":.number(150),"source":.text("本机样本")]
        let summary = try brief.compile(initial,metrics:[brief.anchor:yesterday,symbol:yesterday],now:engine.now)
        let report = try brief.save(.object(summary),against:initial,db:db,scope:scope)
        let reportID = try XCTUnwrap(report["id"]?.intValue)
        let rows = try XCTUnwrap(try report.decoded(BriefDetailDTO.self).conditions)
        let id = UUID().uuidString.lowercased()
        var plan = samplePlan()
        plan.evidence = rows.map { $0.evidence(report:reportID) }
        plan.closeAbove = "11.00"
        plan.due = day
        let request = DecisionRequest(operation:.save(id:id,edit:0,base:0,plan:plan,publish:true))
        let other = NativeDecision(db:db,scope:[scope[0],"elsewhere"],now:engine.now)
        XCTAssertThrowsError(try db.transaction(write:true) { try other.execute(write:true,body:.encoding(request)) })
        let ref = try db.transaction(write:true) { try engine.execute(write:true,body:.encoding(request)).decoded(DecisionRef.self) }
        engine.now = try tick("22T15:05")
        let claim = try db.transaction(write:true) { try engine.scan(.claim(ref,force:false)).decoded(DecisionClaim.self) }
        let results = try claim.evaluate([symbol:prices([bar(day,11.2)])], calendar:DecisionDay())
        XCTAssertEqual(try db.transaction(write:true) { try engine.scan(.finish(claim,results)) },.bool(true))
        let before = try await files(api)
        let watch = try XCTUnwrap(before.first)
        XCTAssertEqual(watch.links.map(\.kind),[.brief])
        XCTAssertEqual(watch.checks.first { $0.rule == "price" }?.status,.hit)
        XCTAssertEqual(watch.current?.document.evidence.first?.known,report["generated_at"]?.stringValue)
        XCTAssertFalse(watch.current?.document.volumeBreakout ?? true)
        let calendar = try DecisionDay()
        for time in ["22T09:00","22T13:30","22T15:30","25T10:00"] {
            let date = try tick(time)
            XCTAssertTrue(calendar.phase(date).includes(watch,at:date))
        }
        let noOrder = try await api.request("/api/paper",account:"default")
        XCTAssertEqual(noOrder["fills"],.array([]))
        var buy = samplePlan(.buy)
        buy.change = "核对收盘突破"
        buy.evidence = try XCTUnwrap(watch.current?.document.evidence)
        buy.referencePrice = "11.20"
        let money = PaperStore(apiProvider: { api })
        try await money.submitFund(amountCents:200_000,currency:"CNY",account:"default")
        let next = try await decide(api,.save(id:id,edit:1,base:1,plan:buy,publish:true))
        let trade = UUID()
        for _ in 1...2 {
            try await money.submitFill(symbol:symbol,side:"buy",quantity:100,price:"11.2",feeCents:500,note:"",
                                       account:"default",requestID:trade,decision:next)
        }
        try await decide(api,.review(next,.init(verdict:.unknown,discipline:.followed,result:"模拟成交 100 股",lesson:"仍需核对回款")))
        let history = try await files(api)
        let file = try XCTUnwrap(history.first)
        let weekend = try tick("25T10:00")
        XCTAssertFalse(calendar.phase(weekend).includes(file,at:weekend))
        XCTAssertEqual(file.versions.last?.document,watch.current?.document)
        XCTAssertEqual(file.activeLinks(1).map(\.kind),[.brief])
        XCTAssertEqual(file.activeLinks(2).compactMap(\.fill).map(\.quantity),[100])
        let lesson = try XCTUnwrap(file.latestReview(2)?.evidence(for:buy))
        try await decide(api,.save(id:UUID().uuidString.lowercased(),edit:0,base:0,
                                    plan:DecisionPlan(symbol:symbol,evidence:[lesson]),publish:false))
        let final = try await files(api)
        XCTAssertEqual(final.count,2)
        XCTAssertEqual(final.first { $0.revision == 0 }?.draft?.evidence.first?.id,lesson.id)
        let after = try await api.request("/api/paper",account:"default")
        XCTAssertEqual(after["wallets"]?.arrayValue?.first?["cash"],.number(87500))
    }

    func testClosedMarketShowsOnlyDueAndUnresolvedPlans() async throws {
        let (api,_,_) = try await clients()
        try await decide(api,.save(id:UUID().uuidString.lowercased(),edit:0,base:0,plan:samplePlan(),publish:true))
        let published = try await files(api)
        let file = try XCTUnwrap(published.first)
        let saturday = try tick("25T10:00")
        XCTAssertFalse(DecisionDay.Phase.closed.includes(file,at:saturday))
        XCTAssertFalse(DecisionDay.Phase.post.includes(file,at:saturday))
        let due = try ResearchDataset.time(.text("2099-03-15T09:00:00+08:00"))
        XCTAssertTrue(DecisionDay.Phase.closed.includes(file,at:due))
        XCTAssertEqual(file.status(at:due),"待复盘")
    }

    func testTwoVolumeBasesWeightAndDisclosures() throws {
        let calendar = try DecisionDay()
        var plan = samplePlan()
        plan.volumeBreakout = true
        plan.weightLimit = 50
        plan.announcements = true
        var rows = calendar.previous20(day).enumerated().map { bar($0.element,10,$0.offset == 1 ? 500 : 100) }
        rows.append(bar(day,10,160))
        let metrics = NativeBrief.metrics(rows.compactMap(Bar.init(value:)),source:.text("固定样本"))
        XCTAssertEqual(metrics["volume_threshold"],.number(150))
        XCTAssertEqual(metrics["volume_ratio"],.number(1.6))
        let notice: JSONValue = .object(["date":.text(day),"title":.text("公告"),"url":.text("https://static.cninfo.com.cn/a.pdf")])
        let data: JSONValue = .object(["symbol":.text(symbol),"items":.array([notice]),"financials":.array([notice])])
        let results = job(plan,.init(cash:50000,positions:[symbol:100])).evaluate([symbol:prices(rows)],calendar:calendar,filings:data)
        XCTAssertEqual(results.first?.status,.clear)
        XCTAssertTrue(results.first?.detail.contains("120.0") == true)
        XCTAssertEqual(results.first { $0.rule == "weight" }?.status,.hit)
        XCTAssertEqual(results.filter { $0.rule.hasPrefix("filing-") }.count,1)
        let partial = job(plan,.init(cash:50000,positions:[symbol:100,"sz000001":10]))
        let missing = partial.evaluate([symbol:prices(Array(rows.dropFirst()))],calendar:calendar)
        XCTAssertTrue(missing.allSatisfy { $0.status == .unknown })
    }

    func testWeightCheckUsesCashAndSharesAtClose() async throws {
        let (api,_,root) = try await clients()
        let db = try WorkspaceDatabase(file:root.appendingPathComponent("tracking.sqlite3"),write:true)
        let scope = [await api.clientID,"default"]
        let paper = PaperStore(apiProvider:{api})
        try await paper.submitFund(amountCents:200000,currency:"CNY",account:"default")
        try await paper.submitFill(symbol:symbol,side:"buy",quantity:100,price:"10",feeCents:500,note:"",
                                   account:"default",requestID:UUID())
        try await paper.submitFill(symbol:symbol,side:"sell",quantity:40,price:"12",feeCents:200,note:"",
                                   account:"default",requestID:UUID())
        try await paper.submitTransfer(amountCents:50000,currency:"CNY",direction:"deposit",route:"external",
                                       account:"default",requestID:UUID())
        try db.rows("""
            UPDATE paper_fills SET filled_at=CASE side WHEN 'buy' THEN '2026-07-22T10:00:00+08:00'
                ELSE '2026-07-23T02:00:00Z' END WHERE client=? AND account=?
            """,scope)
        try db.rows("UPDATE paper_transfers SET created_at='2026-07-23T12:00:00+08:00' WHERE client=? AND account=?",scope)
        var engine = NativeDecision(db:db,scope:scope,now:try tick("22T11:00"))
        var plan = samplePlan()
        plan.weightLimit = 50
        let request = DecisionRequest(operation:.save(id:UUID().uuidString.lowercased(),edit:0,base:0,plan:plan,publish:true))
        let ref = try db.transaction(write:true) {
            try engine.execute(write:true,body:.encoding(request)).decoded(DecisionRef.self)
        }
        engine.now = try tick("23T16:00")
        let claim = try db.transaction(write:true) { try engine.scan(.claim(ref,force:false)).decoded(DecisionClaim.self) }
        XCTAssertEqual(claim.balances[day]?.cash,99500)
        XCTAssertEqual(claim.balances[day]?.positions[symbol],100)
        let next = "2026-07-23"
        XCTAssertEqual(claim.balances[next]?.cash,197300)
        XCTAssertEqual(claim.balances[next]?.positions[symbol],60)
        let checks = claim.evaluate([symbol:prices([bar(day,11.2),bar(next,11.2)])],calendar:try DecisionDay())
        XCTAssertEqual(checks.map(\.status),[.hit,.clear])
        try db.rows("UPDATE paper_transfers SET created_at='?' WHERE client=? AND account=?",scope)
        engine.now.addTimeInterval(181)
        let missing = try db.transaction(write:true) { try engine.scan(.claim(ref,force:true)).decoded(DecisionClaim.self) }
        XCTAssertTrue(missing.balances.isEmpty)
        XCTAssertTrue(missing.evaluate([:],calendar:try DecisionDay()).allSatisfy { $0.status == .unknown })
    }

    func testClaimRetryMissingDayAndSupersededVersion() throws {
        let root = try fixture()
        let db = try WorkspaceDatabase(file: root.appendingPathComponent("tracking.sqlite3"),write:true)
        let scope = [UUID().uuidString.lowercased(),"default"]
        var native = NativeDecision(db:db,scope:scope,now:try tick("17T15:10"))
        var plan = samplePlan()
        plan.closeAbove = "11"
        plan.due = "2026-07-22"
        func save(_ op: DecisionEdit) throws -> DecisionRef {
            try db.transaction(write:true) {
                try native.execute(write:true,body:.encoding(DecisionRequest(operation:op))).decoded(DecisionRef.self)
            }
        }
        let id = UUID().uuidString.lowercased()
        let ref = try save(.save(id:id,edit:0,base:0,plan:plan,publish:true))
        func scan(_ op: DecisionScan) throws -> JSONValue {
            try db.transaction(write:true) { try native.scan(op) }
        }
        func checks() throws -> [DecisionCheck] {
            let files = try native.execute(write:false,body:nil).decoded([DecisionFile].self)
            return try XCTUnwrap(files.first).checks
        }
        native.now = try tick("22T15:10")
        let first = try scan(.claim(ref,force:false)).decoded(DecisionClaim.self)
        XCTAssertEqual(first.days,["2026-07-20","2026-07-21",day])
        XCTAssertEqual(try scan(.claim(ref,force:true)),.null)
        native.now.addTimeInterval(181)
        let next = try scan(.claim(ref,force:false)).decoded(DecisionClaim.self)
        XCTAssertEqual(try scan(.finish(first,[])),.bool(false))
        let calendar = try DecisionDay()
        XCTAssertEqual(try scan(.finish(next,next.evaluate([:],calendar:calendar))),.bool(true))
        let initial = try checks()
        XCTAssertEqual(initial.count,4)
        let due = try XCTUnwrap(initial.first { $0.rule == "due" })
        _ = try save(.reminder(ref,rule:due.rule,day:day,checked:due.checked,later:true))
        let later = try XCTUnwrap(checks().first { $0.rule == "due" })
        XCTAssertFalse(later.pending(at:native.now))
        XCTAssertTrue(later.pending(at:native.now.addingTimeInterval(3601)))
        _ = try save(.reminder(ref,rule:due.rule,day:day,checked:due.checked,later:false))
        native.now.addTimeInterval(901)
        let retry = try scan(.claim(ref,force:false)).decoded(DecisionClaim.self)
        let values = retry.days.map { bar($0,$0 == day ? 11.2 : 11) }
        XCTAssertEqual(try scan(.finish(retry,retry.evaluate([symbol:prices(values)],calendar:calendar))),.bool(true))
        let results = try checks()
        XCTAssertEqual(results.count,4)
        let hit = try XCTUnwrap(results.first { $0.pending(at:native.now) })
        XCTAssertEqual(hit.rule,"price")
        XCTAssertNotEqual(hit.first_at,hit.checked)
        XCTAssertTrue(hit.history.contains("无法核验"))
        let old = try scan(.claim(ref,force:true)).decoded(DecisionClaim.self)
        XCTAssertTrue(old.days.isEmpty)
        plan.change = "改日再查"
        _ = try save(.save(id:id,edit:1,base:1,plan:plan,publish:true))
        XCTAssertEqual(try scan(.finish(old,old.evaluate([:],calendar:calendar))),.bool(false))
        XCTAssertEqual(try scan(.claim(ref,force:true)),.null)
        XCTAssertTrue(try db.rows("SELECT * FROM paper_fills WHERE client=?", [scope[0]]).isEmpty)
    }
}
