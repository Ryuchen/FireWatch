import XCTest
@testable import FireWatch

@MainActor
extension XCTestCase {
    func samplePlan(_ action: DecisionAction = .watch, symbol: String = "sh600017") -> DecisionPlan {
        var plan = DecisionPlan(symbol: symbol, thesis: "营收能否转成现金流", reason: "核对公告", counter: "尚缺现金流数据",
                                invalidation: "经营现金流下降", action: action)
        plan.evidence = [.init(text: "测试依据")]
        plan.due = "2099-03-15"
        if action.needsBudget {
            plan.quantity = 100
            plan.budgetCents = 120_000
            plan.expires = plan.due
        }
        return plan
    }

    @discardableResult
    func decide(_ client: APIClient, _ operation: DecisionEdit, account: String = "default", request: UUID = UUID()) async throws -> DecisionRef {
        try await client.requestCodable("/api/decisions",method: "POST",
            body: .encoding(DecisionRequest(request: request,operation: operation)), account: account)
    }

    func files(_ client: APIClient, account: String = "default") async throws -> [DecisionFile] {
        try await client.requestCodable("/api/decisions",account: account)
    }
}

@MainActor
final class DecisionTests: XCTestCase {
    func testPickingAnotherStrategyOrTaskIgnoresOlderResponse() async throws {
        let client = APIClient(clientID:"test") { path,_,_,_ in
            let old = path.contains("/old/")
            if old { try await Task.sleep(for:.milliseconds(75)) }
            let id = old ? 1 : 2
            if path.contains("/plans") {
                return Data(#"[{"id":"\#(id)","signal_day":"2026-06-01","execution_day":"2026-06-02","can_execute":false,"orders":[],"skipped":[]}]"#.utf8)
            }
            if path.hasSuffix("/runs") {
                return Data(#"{"runs":[{"id":\#(id),"has_result":true}]}"#.utf8)
            }
            return Data(#"{"result":{"artifact":{"rows":[]},"report":"\#(id)"}}"#.utf8)
        }
        let paper = PaperStore(apiProvider:{client})
        let tracking = TrackingStore(apiProvider:{client})
        let plans = Task { await paper.loadPlans(strategyID:"old",account:"default") }
        let runs = Task { await tracking.loadRuns(taskID:"old",before:nil,account:"default") }
        let result = Task { await tracking.loadRunResult(taskID:"old",runID:1,account:"default") }
        try await Task.sleep(for:.milliseconds(12))
        await paper.loadPlans(strategyID:"new",account:"default")
        await tracking.loadRuns(taskID:"new",before:nil,account:"default")
        await tracking.loadRunResult(taskID:"new",runID:2,account:"default")
        await plans.value
        await runs.value
        await result.value
        XCTAssertEqual(paper.plans.map(\.id),["2"])
        XCTAssertEqual(tracking.runs.map(\.id),[2])
        XCTAssertEqual(tracking.runResult?.report,"2")
    }

    func testSwitchClearsDecisionSourcesAndLatePaperResponses() async throws {
        let model = AppModel()
        let (api,_,_) = try await clients()
        let source = PaperStore(apiProvider:{ api })
        try await source.submitFund(amountCents:12345,currency:"CNY",account:"default")
        let payload = try JSONEncoder().encode(try await api.request("/api/paper/chain",account:"default"))
        model.api = APIClient(clientID:"test") { _,_,_,_ in
            try await Task.sleep(for:.milliseconds(80))
            return payload
        }
        let paper = model.paperStore
        let reading = Task { await paper.loadChain(account:"default",transferCurrency:nil) }
        model.researchDataStore.status = "第一账户简报"
        model.backtestStore.status = "第一账户回测"
        model.evolutionStore.selectedCampaignID = "sample"
        model.marketStore.pool.query = "账户一"
        model.decisionStore.reviewQuery = "第一账户"
        model.decisionStore.researchQuery = "第一账户"
        model.assistantOpen = true
        model.messages = [ChatMessage(role:.user,text:"账户一")]
        model.sourceTarget = (.paper,"fill")
        model.detailSymbol = "sh600017"
        try await Task.sleep(for:.milliseconds(10))
        model.activeAccountID = "second"
        await reading.value
        XCTAssertNotNil(paper.chain)
        XCTAssertNil(model.paperStore.chain)
        XCTAssertNil(model.researchDataStore.status)
        XCTAssertNil(model.backtestStore.status)
        XCTAssertNil(model.evolutionStore.selectedCampaignID)
        XCTAssertTrue(model.marketStore.pool.query.isEmpty)
        XCTAssertTrue(model.decisionStore.reviewQuery.isEmpty)
        XCTAssertTrue(model.decisionStore.researchQuery.isEmpty)
        XCTAssertNil(model.sourceTarget)
        XCTAssertNil(model.detailSymbol)
        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertFalse(model.assistantOpen)
        XCTAssertEqual(model.decisionStore.account,"second")
    }

    func testQuoteEvidenceRequiresMatchingCurrencyTimeAndSource() throws {
        var row: [String:JSONValue] = ["symbol":.text("sh600017"),"price":.number(11.2),"source":.text("样本"),
                                      "as_of":.text("2026-07-21T16:10:00Z"),"currency":.text("CNY")]
        let first = try XCTUnwrap(DecisionEvidence.market(Quote(value:.object(row))))
        XCTAssertEqual(first.kind,.fact)
        XCTAssertTrue(first.origin.contains("交易日 2026-07-22"))
        for (key,value) in ["currency":JSONValue.text("USD"),"as_of":.text("invalid"),"source":.text(""),"stale":.bool(true)] {
            var copy = row
            copy[key] = value
            XCTAssertEqual(DecisionEvidence.market(Quote(value:.object(copy)))?.kind,.gap)
        }
        row["price"] = .number(13)
        XCTAssertTrue(first.text.contains("11.2"))
    }

    func testDirectReportSearchKeepsPerReplySourcesWithoutModel() async throws {
        let (api,_,_) = try await clients()
        let local = await api.reports
        let reports = try XCTUnwrap(local)
        let index = try await reports.search(query:"",institution:"",limit:1,offset:0)
        let record = try XCTUnwrap(index["items"]?.arrayValue?.first)
        let id = try XCTUnwrap(record["id"]?.stringValue)
        let model = AppModel()
        model.api = api
        model.messages = [ChatMessage(role:.user,text:"/研报 [[report:\(id)]]")]
        await model.askResearch()
        let first = try XCTUnwrap(model.messages.last)
        XCTAssertEqual(model.researchEvidence.first?["id"],.text(id))
        XCTAssertNil(first.answer,"索引直查不产生模型推断")
        let citation = try XCTUnwrap(first.citations?.first)
        XCTAssertEqual(citation.key,first.id.uuidString)
        XCTAssertTrue(citation.text.contains(try XCTUnwrap(record["institution"]?.stringValue)))
        XCTAssertEqual(first.researchPreview,citation.text)
        XCTAssertEqual(citation.reportURL?.absoluteString,record["url"]?.stringValue)
        var untrusted = citation
        for url in ["file:///Users/test","https://name:pass@example.invalid","http://example.invalid"] {
            untrusted.origin = url
            XCTAssertNil(untrusted.reportURL)
        }
        model.messages.append(ChatMessage(role:.user,text:"/研报 " + UUID().uuidString))
        await model.askResearch()
        XCTAssertTrue(model.researchEvidence.isEmpty)
        XCTAssertEqual(model.messages.last?.citations,[])
        XCTAssertNil(model.messages.last?.answer)
        _ = try await api.request("/api/workspace-docs/native-research-history",method:"PUT",
                                  body:.object(["value":try .encoding(model.messages)]),account:"default")
        var plan = samplePlan()
        plan.evidence = [citation]
        try await decide(api,.save(id:UUID().uuidString.lowercased(),edit:0,base:0,plan:plan,publish:false))
        let stored = try await files(api)
        XCTAssertEqual(stored.first?.draft?.evidence.first?.key,first.id.uuidString)
    }

    func testMessageOwnershipRevisionsAndGraph() async throws {
        let (api,_,root) = try await clients()
        var first = ChatMessage(role: .assistant, text: "第一次")
        var second = ChatMessage(role: .assistant, text: "第二次")
        XCTAssertNil(first.answer)
        first.complete(with: [.object(["symbol": .text("sh600017"), "channel": .text("daily")])])
        second.complete(with: [.object(["symbol": .text("sz000001"), "channel": .text("daily")])])
        let path = "/api/workspace-docs/native-research-history"
        _ = try await api.request(path, method: "PUT", body: .object(["value": try .encoding([first,second])]), account: "default")
        var plan = samplePlan()
        plan.evidence = [try XCTUnwrap(first.citations?.first), try XCTUnwrap(first.answer)]
        let id = UUID().uuidString.lowercased()
        let save = DecisionEdit.save(id: id, edit: 0, base: 0, plan: plan, publish: false)
        let (guest,_) = await windows(root)
        do { try await decide(guest,save); XCTFail("跨用户引用") } catch APIError.http(status:404,detail:_) {}
        try await decide(api,save)
        let drafts = try await files(api)
        let saved = try XCTUnwrap(drafts.first?.draft)
        XCTAssertEqual(saved.evidence.first?.key, first.id.uuidString)
        XCTAssertEqual(saved.evidence.first?.version,1)
        XCTAssertTrue(saved.evidence.first?.text.contains("sh600017") == true)
        _ = try await api.request(path, method: "DELETE", account: "default")
        let ref = try await decide(api,.save(id:id,edit:1,base:0,plan:saved,publish:true))
        let graph = MindGraphEngine(accountID: "sample")
        graph.build(stocks: [],messages: [first,second],notes: [],decisions: try await files(api))
        let key = "decision:\(id):1"
        XCTAssertEqual(graph.nodes[key]?.decision,ref)
        XCTAssertTrue(graph.edges.contains { $0.from == "run:" + first.id.uuidString && $0.to == key })
        XCTAssertFalse(graph.edges.contains { $0.from == "run:" + second.id.uuidString && $0.to == key })
    }

    func testDecisionStoreDropsLateRead() async throws {
        let (api,_,_) = try await clients()
        try await decide(api,.save(id: UUID().uuidString.lowercased(), edit:0, base:0,plan:samplePlan(),publish:true))
        let data = try JSONEncoder().encode(try await files(api))
        let delayed = APIClient(clientID:"test") { _,_,_,_ in
            try await Task.sleep(for: .milliseconds(80))
            return data
        }
        let store = DecisionStore(apiProvider: { delayed })
        let response = Task { await store.load() }
        try await Task.sleep(for: .milliseconds(10))
        store.reset("other")
        await response.value
        XCTAssertTrue(store.files.isEmpty)
        XCTAssertNil(store.selection)
    }

    func testEditorPreservesPrecision() throws {
        var editor = DecisionDraft(plan: samplePlan(.buy))
        editor.budget = "2000.03"
        editor.note = "待复核的证据"
        let plan = try editor.parsed()
        XCTAssertEqual(plan.budgetCents,200003)
        XCTAssertEqual(plan.evidence.last?.text,editor.note)
        editor.budget = "2.001"
        XCTAssertThrowsError(try editor.parsed())
    }

    func testTwoWindowsAndNoTradeReview() async throws {
        let (a,b,home) = try await clients()
        let id = UUID().uuidString.lowercased(), second = UUID().uuidString.lowercased()
        let request = UUID()
        var plan = samplePlan()
        let edit = DecisionEdit.save(id: id,edit: 0,base: 0,plan: plan,publish: true)
        let first = try await decide(a,edit,request: request)
        let retry = try await decide(b,edit,request: request)
        XCTAssertEqual(first,retry)
        do { try await decide(b,edit); XCTFail("覆盖并发发布") } catch APIError.http(status:409,detail:_) {}
        var alternate = samplePlan()
        alternate.evidence[0].text = "另一份档案的独立依据"
        let other = try await decide(a,.save(id:second,edit:0,base:0,plan:alternate,publish:true))
        let previous = try await files(a)
        plan.change = "新披露信息不足"
        plan.action = .pass
        plan.evidence[0].text = "第二版依据"
        let next = DecisionEdit.save(id:id,edit:1,base:1,plan:plan,publish:true)
        do { try await decide(b,next,request:request); XCTFail("重复请求换参") } catch APIError.http(status:409,detail:_) {}
        let current = try await decide(b,next)
        let review = DecisionReview(discipline: .none,result: "放弃，等待现金流披露",lesson: "只看营收不足")
        try await decide(b,.review(current,review))
        let owner = await a.clientID
        let (reopened,_) = await windows(home,id:owner)
        let list = try await files(reopened)
        XCTAssertEqual(list.count,2)
        let file = try XCTUnwrap(list.first { $0.id == id })
        XCTAssertEqual(file.versions.map(\.revision),[2,1])
        XCTAssertEqual(file.current?.document.action,.pass)
        XCTAssertEqual(file.versions.last?.document.evidence.first?.text,"测试依据")
        for ref in [first,other] {
            let original = try XCTUnwrap(previous.first { $0.id == ref.id }?.current)
            let stored = try XCTUnwrap(list.first { $0.id == ref.id }?.versions.last)
            XCTAssertEqual(stored.document,original.document)
            XCTAssertEqual(stored.published,original.published)
        }
        XCTAssertEqual(file.reviews.first?.result,review.result)
        XCTAssertTrue(file.links.isEmpty)
        XCTAssertTrue(list.first { $0.id == other.id }?.reviews.isEmpty == true)
        XCTAssertTrue(file.timeline.contains { $0.revision == 1 && $0.text.contains("观望") })
        XCTAssertTrue(file.timeline.contains { $0.revision == 2 && $0.text.contains(review.result) })
        try await decide(reopened,.archive(id:id,edit:file.edit,closed:true))
        let closed = try await files(b).first { $0.id == id }
        XCTAssertEqual(closed?.status(at:Date()),"已归档")
        do {
            try await decide(a,.archive(id:id,edit:file.edit,closed:false))
            XCTFail("旧窗口恢复归档")
        } catch APIError.http(status:409,detail:_) {}
        try await decide(b,.archive(id:id,edit:try XCTUnwrap(closed?.edit),closed:false))
        let reopenedFile = try await files(a).first { $0.id == id }
        XCTAssertEqual(reopenedFile?.status(at:Date()),"修订中")
        XCTAssertEqual(reopenedFile?.draft?.change,"")
        XCTAssertEqual(reopenedFile?.current?.document.change,plan.change)
        XCTAssertEqual(reopenedFile?.latestReview(2)?.result,review.result)
        XCTAssertEqual(reopenedFile?.ref,current)
        XCTAssertEqual(reopenedFile?.archiveEvents.map(\.text),["归档","重新研究"])
        let cash = try await reopened.request("/api/paper",account:"default")
        XCTAssertEqual(cash["fills"],.array([]))
        let different = try await files(reopened,account:"another")
        XCTAssertTrue(different.isEmpty)
        let (guest,_) = await windows(home)
        let unrelated = try await files(guest)
        XCTAssertTrue(unrelated.isEmpty)
        do { try await decide(guest,.review(current,review)); XCTFail("跨访客") } catch APIError.http(status:404,detail:_) {}
    }

    func testAtomicFillRetryAndCorrection() async throws {
        let (a,b,_) = try await clients()
        let store = PaperStore(apiProvider: { a })
        let account = "default"
        try await store.submitFund(amountCents: 200_000,currency:"CNY",account:account)
        func make(_ action: DecisionAction) async throws -> DecisionRef {
            var plan = samplePlan(action)
            plan.referencePrice = action == .buy ? "10" : "11"
            return try await decide(a,.save(id: UUID().uuidString.lowercased(),edit:0,base:0,plan:plan,publish:true))
        }
        let buy = try await make(.buy), sell = try await make(.reduce)
        let request = UUID()
        func record(_ ref: DecisionRef) async throws {
            try await store.submitFill(symbol:"sh600017",side:"buy",quantity:100,price:"10",feeCents:500,note:"",account:account,requestID:request,decision:ref)
        }
        do { try await record(sell); XCTFail("错误方向") } catch APIError.http(status:422,detail:_) {}
        let before = try await a.request("/api/paper",account:account)
        XCTAssertEqual(before["wallets"]?.arrayValue?.first?["cash"],.number(200_000))
        XCTAssertEqual(before["fills"],.array([]))
        try await record(buy)
        try await record(buy)
        do {
            try await store.submitFill(symbol:"sh600017",side:"buy",quantity:100,price:"10",feeCents:501,note:"",
                                       account:account,requestID:request,decision:buy)
            XCTFail("访客不能用原流水改费")
        } catch APIError.http(status:409,detail:_) {}
        let another = try await make(.buy)
        do { try await record(another); XCTFail("重试换档案") } catch APIError.http(status:409,detail:_) {}
        try await store.submitFill(symbol:"sh600017",side:"sell",quantity:40,price:"12",feeCents:200,note:"",account:account,requestID:UUID(),decision:sell)
        let after = try await b.request("/api/paper",account:account)
        XCTAssertEqual(after["wallets"]?.arrayValue?.first?["cash"],.number(147300))
        XCTAssertEqual(after["positions"]?.arrayValue?.first?["quantity"],.number(60))
        XCTAssertEqual(after["positions"]?.arrayValue?.first?["basis"],.number(60300))
        XCTAssertEqual(after["fills"]?.arrayValue?.count,2)
        let list = try await files(b)
        let link = try XCTUnwrap(list.first { $0.id == buy.id }?.links.first)
        XCTAssertEqual(list.first { $0.id == sell.id }?.links.first?.fill?.realized,7600)
        let sold = try XCTUnwrap(list.first { $0.id == sell.id })
        let summary = DecisionComparison.summary(try XCTUnwrap(sold.current?.document),links:sold.links)
        for (label,amount) in [("净现金差额",-62200),("数量",-66000),("价格",4000),("费用",-200),("未解释",0)] {
            XCTAssertTrue(summary.contains(label + " " + Money.format(amount)),summary)
        }
        do { try await decide(b,.attach(another,kind:.paper,target:link.target)); XCTFail("重复归属") } catch APIError.http(status:409,detail:_) {}
        try await decide(b,.detach(buy,seq:link.seq,reason:"更正"))
        try await decide(b,.attach(another,kind:.paper,target:link.target))
        try await record(buy)
        let corrected = try await files(a)
        XCTAssertEqual(corrected.first { $0.id == buy.id }?.links.first?.reason,"更正")
        XCTAssertEqual(corrected.first { $0.id == another.id }?.links.first?.fill?.quantity,100)
        let unchanged = try await a.request("/api/paper",account:account)
        XCTAssertEqual(unchanged,after)
    }
}
