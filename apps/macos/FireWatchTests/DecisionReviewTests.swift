import XCTest
@testable import FireWatch

@MainActor
final class DecisionReviewTests: XCTestCase {
    func testReplayExplainsIncompletePricesAndUnrecordedCorporateActions() async throws {
        let (api,_,home) = try await clients()
        let db = try WorkspaceDatabase(file:home.appendingPathComponent("tracking.sqlite3"),write:true)
        let payload = try JSONDecoder().decode(JSONValue.self,from:Data(contentsOf:home.appendingPathComponent("sample.json")))
        let result = try await api.request("/api/research/portfolio-backtests",method:"POST",body:payload,account:"default")
        let key = try XCTUnwrap(result["id"]?.stringValue)
        let ref = try await decide(api,.save(id:UUID().uuidString.lowercased(),edit:0,base:0,plan:samplePlan(),publish:true))
        try await decide(api,.attach(ref,kind:.backtest,target:key))
        let snapshot = try PortfolioOperation.snapshot(key).execute(db,scope:[await api.clientID,"default"])
        var history = try XCTUnwrap(snapshot["history"]?.objectValue)
        let original = try XCTUnwrap(snapshot["result"]?.objectValue)
        // Only the fixture's archive changes. Both review attempts must leave the underlying paper book untouched.
        func review(_ report: [String:JSONValue]) async throws -> String {
            let data = try PortfolioHistory.encoded(.object(history))
            var record = report
            record["input_hash"] = PortfolioHistory.digest(data)
            try db.rows("UPDATE portfolio_runs SET input=?2,result=?3 WHERE id=?1",[key],
                        blobs:[try PortfolioHistory.pack(data),try PortfolioHistory.pack(JSONEncoder().encode(record))])
            try await decide(api,.review(ref,.init(result:"核验冻结样本")))
            let list = try await files(api)
            return try XCTUnwrap(list.first?.reviews.first?.comparison)
        }
        let before = try await api.request("/api/paper",account:"default")
        var missing = original
        missing["coverage"] = .array([.object(["missing_sessions":.array([.text("2026-11-10")])])])
        let incomplete = try await review(missing)
        XCTAssertTrue(incomplete.contains("— 历史价格覆盖不完整"),incomplete)
        let buy = try XCTUnwrap(original["variants"]?.arrayValue?.flatMap { $0["fills"]?.arrayValue ?? [] }.first { $0["side"] == .text("buy") })
        let code = try XCTUnwrap(buy["symbol"]?.stringValue)
        var instruments = try XCTUnwrap(history["instruments"]?.objectValue)
        var instrument = try XCTUnwrap(instruments[code]?.objectValue)
        var bars = try XCTUnwrap(instrument["qfq"]?.arrayValue)
        let index = try XCTUnwrap(bars.firstIndex { $0["date"] == buy["date"] })
        var bar = try XCTUnwrap(bars[index].objectValue)
        for field in ["open","close","high","low"] { bar[field] = .number(try XCTUnwrap(bar[field]?.doubleValue) - 0.5) }
        bars[index] = .object(bar)
        instrument["qfq"] = .array(bars)
        instruments[code] = .object(instrument)
        history["instruments"] = .object(instruments)
        let adjusted = try await review(original)
        XCTAssertTrue(adjusted.contains("—") && adjusted.contains("缺少权益事件流水"),adjusted)
        let saved = try await files(api)
        XCTAssertEqual(saved.first?.reviews.last?.comparison,incomplete)
        let after = try await api.request("/api/paper",account:"default")
        XCTAssertEqual(before,after)
    }

    func testUnfilledPendingAndZeroReturnAreDistinct() throws {
        let plan = samplePlan(.reduce)
        var order = DecisionLink(seq:1,revision:1,kind:.order,target:"p/o",label:"样本",attached:"",removed:nil,reason:nil,origin:"manual")
        order.state = "unfilled"
        XCTAssertTrue(DecisionComparison.summary(plan,links:[order]).contains("模拟成交 0 股"))
        var pending = order
        pending.state = "pending"
        XCTAssertTrue(DecisionComparison.summary(plan,links:[order,pending]).contains("模拟成交 —"))
        XCTAssertTrue(DecisionComparison.summary(plan,links:[]).contains("模拟成交 —"))
        XCTAssertTrue(DecisionComparison.summary(plan,links:[],discipline:DecisionReview.Discipline.none).contains("模拟成交 0 股"))
        var zero = DecisionLink(seq:2,revision:1,kind:.paper,target:"2",label:"样本",attached:"",removed:nil,reason:nil,origin:"manual")
        zero.fill = DecisionFill(id:2,symbol:plan.symbol,currency:plan.currency,side:"sell",price:"10",quantity:100,
                                 amount:100000,fee:0,realized:0,recorded:"",occurred:nil,source:nil)
        XCTAssertEqual(DecisionComparison.realized([zero],kind:.paper),0)
        let detail = DecisionComparison.summary(plan,links:[zero])
        XCTAssertTrue(detail.contains("费用 " + Money.format(0)))
        XCTAssertTrue(detail.contains("已实现盈亏 " + Money.format(0)))
        XCTAssertTrue(detail.contains("缺少发生时间"))
    }

    func testProfitLossAndProcessAreIndependent() async throws {
        let (api,_,_) = try await clients()
        let paper = PaperStore(apiProvider:{api})
        try await paper.submitFund(amountCents:400000,currency:"CNY",account:"default")
        try await paper.submitFill(symbol:"sh600017",side:"buy",quantity:200,price:"10",feeCents:0,note:"",
                                   account:"default",requestID:UUID())
        func publish(_ action: DecisionAction, _ quantity: Int?) async throws -> DecisionRef {
            var plan = samplePlan(action)
            plan.quantity = quantity
            plan.probability = 70
            plan.criterion = "截止日核对现金流"
            return try await decide(api,.save(id:UUID().uuidString.lowercased(),edit:0,base:0,plan:plan,publish:true))
        }
        let profit = try await publish(.reduce,50)
        let loss = try await publish(.exit,100)
        for (ref,price) in [(profit,"12"),(loss,"9")] {
            try await paper.submitFill(symbol:"sh600017",side:"sell",quantity:100,price:price,feeCents:0,note:"",
                                       account:"default",requestID:UUID(),decision:ref)
        }
        try await decide(api,.review(profit,.init(verdict:.no,discipline:.missed,result:"超量但盈利",paperRealizedCents:99)))
        try await decide(api,.review(loss,.init(verdict:.yes,discipline:.followed,result:"按计划退出但亏损")))
        let watch = try await publish(.watch,nil)
        try await decide(api,.review(watch,.init(discipline:.none,result:"保留观察",ledgerRealizedCents:123)))
        _ = try await publish(.buy,100)
        let samples = DecisionSample.all(try await files(api))
        let a = try XCTUnwrap(samples.first { $0.id == profit })
        let b = try XCTUnwrap(samples.first { $0.id == loss })
        let c = try XCTUnwrap(samples.first { $0.id == watch })
        XCTAssertEqual(a.review?.paperRealizedCents,20000)
        XCTAssertEqual(a.review?.discipline,.missed)
        XCTAssertEqual(a.execution,"超量")
        XCTAssertEqual(b.review?.paperRealizedCents,-10000)
        XCTAssertEqual(b.review?.discipline,.followed)
        XCTAssertEqual(b.execution,"完成")
        XCTAssertEqual(c.execution,"观望")
        XCTAssertNil(c.review?.paperRealizedCents)
        XCTAssertNil(c.review?.ledgerRealizedCents)
        let end = try PortfolioHistory.parseDay("2099-03-16")
        let report = DecisionSummary(samples:samples,now:end).lines.joined(separator:"\n")
        XCTAssertTrue(report.contains("到期复盘　3/4"))
        XCTAssertTrue(report.contains("按量按时完成　1/2"))
        XCTAssertTrue(report.contains("无法核验 1"))
        XCTAssertTrue(report.contains("实际成立 1/2"))
        XCTAssertTrue(report.contains("排除 2"))
    }

    func testFindOppositeOutcomesAndCiteAsNewDraft() async throws {
        let (api,_,_) = try await clients()
        let verdicts = DecisionReview.Verdict.allCases
        for verdict in verdicts {
            var plan = samplePlan()
            plan.tags = "现金回收 营运能力"
            let ref = try await decide(api, .save(id: UUID().uuidString.lowercased(), edit: 0, base: 0, plan: plan, publish: true))
            let review = DecisionReview(verdict: verdict, discipline: .none, result: "观察记录", lesson: "核对回款",
                                        applies: "年度", exception: "季节性回款", pending: "等待下一期")
            try await decide(api,.review(ref,review))
        }
        let cases = DecisionSample.all(try await files(api)).filter { $0.matches("现金回收") }
        XCTAssertEqual(cases.count,3)
        XCTAssertEqual(Set(cases.compactMap { $0.review?.verdict.rawValue }), Set(verdicts.map(\.rawValue)))
        let source = try XCTUnwrap(cases.first { $0.review?.verdict == .no })
        let item = try XCTUnwrap(source.review?.evidence(for:source.plan))
        XCTAssertTrue(item.localOnly)
        XCTAssertTrue(item.text.contains("季节性回款"))
        XCTAssertTrue(item.origin.contains("不成立"))
        var draft = DecisionPlan(symbol:"sz000001",evidence:[item])
        func cite(account: String = "default") async throws {
            try await decide(api,.save(id: UUID().uuidString.lowercased(),edit:0,base:0,plan:draft,publish:false),account:account)
        }
        try await cite()
        do { try await cite(account:"other"); XCTFail("跨账户引用") } catch APIError.http(status:422,detail:_) {}
        draft.evidence[0].kind = .fact
        do { try await cite(); XCTFail("篡改来源") } catch APIError.http(status:422,detail:_) {}
        draft.evidence = [item]
        let list = try await files(api)
        XCTAssertEqual(list.count,4)
        XCTAssertEqual(list.first { $0.revision == 0 }?.draft?.evidence.first?.key,item.key)
        XCTAssertEqual(list.first { $0.id == source.id.id }?.edit,source.file.edit)
        let correction = DecisionReview(result:"原结论撤销",lesson:"失效",invalidated:true,correction:source.review?.id)
        try await decide(api,.review(source.id,correction))
        do { try await cite(); XCTFail("已更正经验") } catch APIError.http(status:422,detail:_) {}
        let corrected = try await files(api)
        XCTAssertEqual(corrected.count,4)
        XCTAssertEqual(corrected.first { $0.id == source.id.id }?.reviews.count,2)
        XCTAssertNil(corrected.first { $0.id == source.id.id }?.latestReview(1)?.evidence(for:source.plan))
    }

    func testPreviewAndFrozenBudget() async throws {
        let (api,_,_) = try await clients()
        let store = PaperStore(apiProvider:{api})
        try await store.submitFund(amountCents:200_000,currency:"CNY",account:"default")
        var plan = samplePlan(.buy)
        plan.weightLimit = 45
        plan.referencePrice = "10"
        func estimate() async throws -> DecisionBudget {
            try await api.requestCodable("/api/decisions/preview",method:"POST",body:.encoding(plan),account:"default")
        }
        let initial = try await estimate()
        XCTAssertEqual(initial.cash,200000)
        XCTAssertEqual(initial.remaining,100000)
        XCTAssertEqual(initial.prior?.weightPct,0)
        XCTAssertEqual(initial.next?.weightPct,50)
        XCTAssertEqual(initial.next?.shockPct,-5)
        XCTAssertNil(initial.next?.sectorPct)
        XCTAssertTrue(initial.warnings.contains("计划后超过仓位上限"))
        plan.projection = initial
        let id = UUID().uuidString.lowercased()
        try await decide(api,.save(id:id,edit:0,base:0,plan:plan,publish:true))
        try await store.submitFill(symbol:"sz000001",side:"buy",quantity:100,price:"8",feeCents:0,note:"",account:"default",requestID:UUID())
        let partial = try await estimate()
        XCTAssertEqual(partial.remaining,20000)
        XCTAssertNil(partial.next)
        XCTAssertNil(partial.prior)
        let saved = try await files(api)
        XCTAssertEqual(saved.first?.current?.document.projection,initial)
        do {
            try await decide(api,.save(id:UUID().uuidString.lowercased(),edit:0,base:0,plan:plan,publish:true))
            XCTFail("过时的预算快照")
        } catch APIError.http(status:422,detail:_) {}
    }

    func testLedgerTimesSplitFillsAndCorrections() async throws {
        let (api,b,root) = try await clients()
        let registration: JSONValue = .object(["username":.text(UUID().uuidString),"password":.text(UUID().uuidString),"broker":.text("测试")])
        _ = try await api.request("/api/identity/register",method:"POST",body:registration)
        let session = try await api.request("/api/identity/session")
        let account = try XCTUnwrap(session["accounts"]?.arrayValue?.first?["id"]?.stringValue)
        let user = "user:" + (try XCTUnwrap(session["user"]?["id"]?.stringValue))
        await api.updateClientID(user)
        await b.updateClientID(user)
        let path = "/api/ledger/" + account
        let paper = PaperStore(apiProvider:{api})
        try await paper.submitFund(amountCents:200000,currency:"CNY",account:account)
        let before = try await b.request("/api/paper",account:account)
        var plan = samplePlan(.buy)
        plan.referencePrice = "10"
        let ref = try await decide(api,.save(id:UUID().uuidString.lowercased(),edit:0,base:0,plan:plan,publish:true),account:account)
        let source = """
        request_id,kind,currency,amount,symbol,side,quantity,price,order,occurred_at
        d,deposit,CNY,5000,,,,,,2026-06-09T00:00:00Z
        a,fill,CNY,,sh600017,buy,40,10.1,p,2026-06-10T10:00:00+08:00
        b,fill,CNY,,sh600017,buy,30,10.2,p,
        bad,fill,CNY,,sh600017,buy,1,10.2,p,2026-06-10T11:00:00
        """
        let file = try StatementFile(Data(source.utf8),csv:true)
        let original = try await api.request(path+"/import",method:"POST",body:file.body,account:account)
        let retry = try await b.request(path+"/import",method:"POST",body:file.body,account:account)
        XCTAssertEqual(original,retry)
        XCTAssertEqual(original["conflicts"]?.arrayValue?.count,1)
        let fills = try XCTUnwrap(original["snapshot"]?["fills"]?.arrayValue)
        XCTAssertEqual(fills.count,2)
        XCTAssertEqual(fills[0]["occurred_at"],.text("2026-06-10T10:00:00+08:00"))
        XCTAssertNotEqual(fills[0]["occurred_at"],fills[0]["filled_at"])
        XCTAssertEqual(fills[1]["occurred_at"],.null)
        XCTAssertEqual(fills[1]["commission"],.number(0))
        let conflicting = try StatementFile(Data(source.replacingOccurrences(of:"10:00:00+",with:"10:01:00+").utf8),csv:true)
        let conflict = try await api.request(path+"/import",method:"POST",body:conflicting.body)
        XCTAssertEqual(conflict["conflicts"]?.arrayValue?.count,2)
        for fill in fills {
            let key = String(try XCTUnwrap(fill["id"]?.intValue))
            for _ in 0...1 { try await decide(api,.attach(ref,kind:.ledger,target:key),account:account) }
        }
        try await decide(api,.review(ref,.init(verdict:.yes,discipline:.partial,result:"实际成交 70 股")),account:account)
        let saved = try await files(api,account:account)
        let ledger = try XCTUnwrap(saved.first)
        XCTAssertEqual(ledger.links.count,2)
        let report = try XCTUnwrap(ledger.reviews.first?.comparison)
        XCTAssertTrue(report.contains("70 股") && report.contains("差额 30 股") && report.contains("缺少发生时间"),report)
        let patch: JSONValue = .object(["request_id":.text("b"),"occurred_at":.text("2026-06-10T11:00:00+08:00"),
                                       "source":.text("测试文件"),"expected":.null])
        let corrected = try await b.request(path+"/occurrence",method:"PUT",body:patch)
        let repeated = try await b.request(path+"/occurrence",method:"PUT",body:patch)
        XCTAssertEqual(repeated,corrected)
        let fix: JSONValue = .object(["request_id":.text("b"),"occurred_at":.text("2026-06-10T11:01:00+08:00"),
            "source":.text("更正"),"expected":corrected["fills"]?.arrayValue?.last?["recorded_at"] ?? .null])
        let fixed = try await b.request(path+"/occurrence",method:"PUT",body:fix)
        XCTAssertTrue(fixed["fills"]?.arrayValue?.last?["time_history"]?.stringValue?.contains("11:00:00") == true)
        do { _ = try await api.request(path+"/occurrence",method:"PUT",body:patch); XCTFail("旧版本覆盖更正") }
        catch APIError.http(status:409,detail:_) {}
        let seq = try XCTUnwrap(ledger.links.first?.seq)
        try await decide(b,.detach(ref,seq:seq,reason:"错误归属"),account:account)
        let updated = try await files(api,account:account)
        XCTAssertEqual(updated.first?.reviews.first?.comparison,report)
        XCTAssertEqual(updated.first?.activeLinks(1).count,1)
        let after = try await api.request("/api/paper",account:account)
        XCTAssertEqual(after,before)
        let (guest,_) = await windows(root)
        do { _ = try await files(guest,account:account); XCTFail("跨账户读取") } catch APIError.unauthorized {}
        do { _ = try await guest.request(path+"/occurrence",method:"PUT",body:patch); XCTFail("跨账户改动") } catch APIError.unauthorized {}
        let credentials: JSONValue = .object(["username":.text(UUID().uuidString),"password":.text(UUID().uuidString),"broker":.text("另一用户")])
        _ = try await guest.request("/api/identity/register",method:"POST",body:credentials)
        let identity = try await guest.request("/api/identity/session")
        let second = try XCTUnwrap(identity["accounts"]?.arrayValue?.first?["id"]?.stringValue)
        await guest.updateClientID("user:" + (try XCTUnwrap(identity["user"]?["id"]?.stringValue)))
        do { _ = try await files(guest,account:account); XCTFail("其他用户读取原账户") } catch APIError.http(status:404,detail:_) {}
        let draft = try await decide(guest,.save(id:ref.id,edit:0,base:0,plan:plan,publish:true),account:second)
        let otherKey = String(try XCTUnwrap(fills.first?["id"]?.intValue))
        do { try await decide(guest,.attach(draft,kind:.ledger,target:otherKey),account:second); XCTFail("挂入其他账户成交") }
        catch APIError.http(status:404,detail:_) {}
    }
}
