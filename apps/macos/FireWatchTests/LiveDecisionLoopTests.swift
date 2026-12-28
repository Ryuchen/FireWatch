import XCTest
@testable import FireWatch

@MainActor
extension WorkspaceCopyTests {
    func testLiveDecisionLoop() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["FIREWATCH_DECISION_LIVE"] == "1" else { throw XCTSkip("需显式启用副本、公开行情和本机模型联验") }
        guard env["FIREWATCH_VERIFY_LOCAL_COPY"] == "1",env["FIREWATCH_TENCENT_LIVE"] == "1",
              env["FIREWATCH_KRONOS_LOCAL"] == "1",let port = Int(env["FIREWATCH_MODEL_PORT"] ?? ""),
              (1024...65535).contains(port),let model = env["FIREWATCH_MODEL_NAME"],!model.isEmpty else {
            return XCTFail("联验缺少授权开关或本机模型设置")
        }
        let root = try copiedWorkspace()
        let workspace = NativeWorkspace(database:root.appendingPathComponent("tracking.sqlite3"))
        let feed = NativeFeed(workspace:workspace)
        let api = APIClient(clientID:UUID().uuidString.lowercased())
        await api.useWorkspace(workspace,feed:feed)
        let credentials:JSONValue = .object(["username":.text(UUID().uuidString),"password":.text(UUID().uuidString)])
        var registration = try XCTUnwrap(credentials.objectValue)
        registration["broker"] = .text("隔离验收")
        _ = try await api.request("/api/identity/register",method:"POST",body:.object(registration))
        let session = try await api.request("/api/identity/session")
        let account = try XCTUnwrap(session["accounts"]?.arrayValue?.first?["id"]?.stringValue)
        let owner = "user:" + (try XCTUnwrap(session["user"]?["id"]?.stringValue))
        await api.updateClientID(owner)

        let symbol = "sh600519"
        let query = try XCTUnwrap(NativeSeries("/api/market/series?symbol=\(symbol)&period=day&adjustment=raw"))
        let daily = try await feed.series(query)
        guard daily["symbol"] == .text(symbol),daily["stale"] == .bool(false),daily["adjustment"] == .text("raw"),
              daily["source"]?.stringValue?.hasPrefix("https://web.ifzq.gtimg.cn/") == true,
              let bars = daily["rows"]?.arrayValue,bars.count > 60,
              let day = bars.last?["time"]?.stringValue,let close = bars.last?["close"]?.doubleValue else {
            return XCTFail("未取得可核验的腾讯日线")
        }
        let calendar = try DecisionDay()
        let latest = try PortfolioHistory.parseDay(day).addingTimeInterval(54000)
        let now = Date(), today = now.ISO8601Format(PortfolioHistory.dayFormat)
        let expected = calendar.phase(now) == .post ? today : calendar.previous20(today).last
        guard calendar.phase(now) != .unknown, calendar.phase(latest) == .post, day == expected, latest <= now else {
            return XCTFail("需要最近一个已收盘交易日的完整日线，盘中请在收盘后重跑")
        }
        let prior = calendar.previous20(day)
        guard prior.count == 20, bars.dropLast().suffix(20).compactMap({ $0["time"]?.stringValue }) == prior else {
            return XCTFail("最近 20 个交易日有缺口")
        }
        let price = String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),close)
        let amount = try XCTUnwrap(Money.fillCents(price:price,quantity:100))
        print("Decision loop · Tencent",symbol,day,"raw CNY",price,"rows",bars.count)

        // Replay the opening with only the preceding daily bar as evidence. No market or wallet timestamps are rewritten.
        var before = try XCTUnwrap(daily.objectValue)
        before["rows"] = .array(Array(bars.dropLast().suffix(1)))
        let evidence = try XCTUnwrap(DecisionEvidence.chart(.object(before),symbol:symbol,period:"day"))
        XCTAssertEqual(evidence.kind,.fact)
        let threshold = try XCTUnwrap(bars.dropLast().last?["low"]?.doubleValue)
        let watch = DecisionPlan(symbol:symbol,origin:"历史日线回放",thesis:"收盘能否守住上一交易日低点",reason:"先观察当日收盘",
            counter:"收盘价不能证明后续走势",invalidation:"收盘不高于前低",evidence:[evidence],due:day,closeAbove:String(threshold))
        let id = UUID().uuidString.lowercased()
        let db = try WorkspaceDatabase(file:workspace.database,write:true)
        let opening = NativeDecision(db:db,scope:[owner,account],now:latest.addingTimeInterval(-6*3600))
        let save = DecisionRequest(operation:.save(id:id,edit:0,base:0,plan:watch,publish:true))
        let ref = try db.transaction(write:true) { try opening.execute(write:true,body:.encoding(save)).decoded(DecisionRef.self) }
        let changed = try await api.checkDecision(ref,account:account,force:true)
        XCTAssertTrue(changed)
        let observed = try await files(api,account:account)
        let first = try XCTUnwrap(observed.first)
        let check = try XCTUnwrap(first.checks.first { $0.rule == "price" && $0.day == day })
        XCTAssertEqual(check.status,close > threshold ? .hit:.clear)
        XCTAssertTrue(check.detail.contains("tencent"))
        let reminder = try XCTUnwrap(first.checks.first { $0.rule == "due" })
        try await decide(api,.reminder(ref,rule:reminder.rule,day:reminder.day,checked:reminder.checked,later:false),account:account)
        print("Decision loop · V1",day,check.status.rawValue)
        let store = BacktestStore(apiProvider:{api})
        await store.forecastKronos(bars:Array(bars.suffix(32)),steps:1,account:account)
        XCTAssertNil(store.error)
        let forecast = try XCTUnwrap(store.forecastResult?.forecast.first)
        let next = try ResearchDataset.time(.text(forecast.time))
        XCTAssertGreaterThan(next,latest)
        XCTAssertEqual(calendar.phase(next),.post)
        XCTAssertEqual(calendar.previous20(next.ISO8601Format(PortfolioHistory.dayFormat)).last,day)
        let predicted = try XCTUnwrap(forecast.close?.value)
        XCTAssertTrue(predicted.isFinite)
        print("Decision loop · Kronos-small",forecast.time)

        let answer = try await challenge(api,account:account,ref:ref,evidence:evidence,port:port,model:model)
        let unchanged = try await files(api,account:account)
        XCTAssertEqual(unchanged.first?.current?.document,first.current?.document)
        let empty = try await api.request("/api/paper",account:account)
        XCTAssertEqual(empty["fills"],.array([]))
        let paper = PaperStore(apiProvider:{api})
        let cash = amount*2,fee = 500
        try await SettingsStore(apiProvider:{api}).saveFees(accountID:account,buyBps:0,sellBps:0,minimumCents:fee)
        try await paper.submitFund(amountCents:cash,currency:"CNY",account:account)
        var buy = watch
        buy.action = .buy
        buy.change = "核对条件和反证后手动确认，仅验证模拟记账"
        buy.due = buy.day(Date().addingTimeInterval(7*86400))
        buy.expires = buy.due
        buy.quantity = 100
        buy.referencePrice = price
        buy.budgetCents = amount+fee
        buy.closeAbove = ""
        buy.evidence = [evidence,try XCTUnwrap(DecisionEvidence.chart(daily,symbol:symbol,period:"day")),answer,
            .init(kind:.inference,text:"Kronos-small 收盘预测 \(predicted) CNY，仅作待验证情景",origin:"本机 · \(day) 不复权日线",
                  occurred:forecast.time,known:Date().ISO8601Format())]
        let preview:DecisionBudget = try await api.requestCodable("/api/decisions/preview",method:"POST",body:.encoding(buy),account:account)
        XCTAssertEqual(preview.cash,cash)
        XCTAssertEqual(preview.amount,amount)
        XCTAssertEqual(preview.fee,fee)
        XCTAssertEqual(preview.remaining,cash-amount-fee)
        buy.projection = preview
        let order = try await decide(api,.save(id:id,edit:first.edit,base:1,plan:buy,publish:true),account:account)
        XCTAssertEqual(order.revision,2)
        let pending = try await api.request("/api/paper",account:account)
        XCTAssertEqual(pending["fills"],.array([]))
        XCTAssertEqual(pending["wallets"]?.arrayValue?.first?["cash"]?.intValue,cash)
        let attempt = UUID()
        // A registered account always uses its saved fee schedule, even if the client sends another fee.
        for clientFee in [0,fee+1] {
            try await paper.submitFill(symbol:symbol,side:"buy",quantity:100,price:price,feeCents:clientFee,note:"按历史收盘价模拟",
                                       account:account,requestID:attempt,decision:order)
        }
        do {
            try await paper.submitFill(symbol:symbol,side:"buy",quantity:101,price:price,feeCents:0,note:"按历史收盘价模拟",
                                       account:account,requestID:attempt,decision:order)
            XCTFail("同一流水改数量重试应拒绝")
        } catch APIError.http(status:409,detail:_) {}
        let position = try await api.request("/api/paper",account:account)
        XCTAssertEqual(position["fills"]?.arrayValue?.count,1)
        XCTAssertEqual(position["fills"]?.arrayValue?.first?["fee"]?.intValue,fee)
        XCTAssertEqual(position["wallets"]?.arrayValue?.first?["cash"]?.intValue,cash-amount-fee)
        print("Decision loop · V2 cents",cash,amount,fee,cash-amount-fee)

        let history = "/api/research/portfolio-backtests"
        let run = try await api.request(history,method:"POST",body:.object([
            "symbols":.array([.text(symbol)]),"start":.text(prior[10]),"end":.text(prior[15]),
            "capital":.text(Money.decimalString(cash)),"label":.text("实际日线隔离回放")
        ]),account:account)
        let key = try XCTUnwrap(run["id"]?.stringValue)
        try await decide(api,.attach(order,kind:.backtest,target:key),account:account)
        let trial = DecisionTrial(id:UUID(),run:key,variant:"top",start:prior[16],end:day,question:"固定规则后与基准对照")
        try await decide(api,.lock(order,trial),account:account)
        let result = try await api.evaluateExperiment(trial.id,account:account)
        XCTAssertEqual(result.sessions,5)
        XCTAssertFalse(result.independent)
        let review = DecisionReview(verdict:.unknown,discipline:.followed,result:"模拟买入 100 股，尚未卖出",
            lesson:"触发条件只意味着需要复核",applies:"收盘数据完整时",exception:"除权时先核对价格口径")
        let request = UUID()
        for _ in 1...2 { try await decide(api,.review(order,review),account:account,request:request) }
        let reviewed = try await files(api,account:account)
        let file = try XCTUnwrap(reviewed.first)
        XCTAssertEqual(file.reviews.count,1)
        XCTAssertTrue(file.reviews.first?.comparison.contains("冻结输入复跑一致") == true)
        XCTAssertEqual(file.activeLinks(2).compactMap(\.fill).map(\.quantity),[100])
        let lesson = try XCTUnwrap(file.latestReview(2)?.evidence(for:buy))
        let draft = DecisionPlan(symbol:symbol,evidence:[lesson])
        try await decide(api,.save(id:UUID().uuidString.lowercased(),edit:0,base:0,plan:draft,publish:false),account:account)

        let reopened = APIClient(clientID:UUID().uuidString.lowercased())
        await reopened.useWorkspace(NativeWorkspace(database:workspace.database))
        do { _ = try await files(reopened,account:account); XCTFail("未登录时读取了注册账户") }
        catch APIError.unauthorized {}
        _ = try await reopened.request("/api/identity/login",method:"POST",body:credentials)
        await reopened.updateClientID(owner)
        let replay = try await reopened.evaluateExperiment(trial.id,account:account)
        XCTAssertEqual(result,replay)
        let saved = try await reopened.request("/api/paper",account:account)
        XCTAssertEqual(saved["fills"]?.arrayValue?.count,1)
        XCTAssertEqual(saved["wallets"]?.arrayValue?.first?["cash"]?.intValue,cash-amount-fee)
        let final = try await files(reopened,account:account)
        XCTAssertEqual(final.count,2)
        let archived = try XCTUnwrap(final.first { $0.id == id })
        XCTAssertEqual(archived.versions.map(\.revision),[2,1])
        XCTAssertEqual(archived.versions.last?.document,first.current?.document)
        XCTAssertEqual(archived.current?.document.projection,preview)
        XCTAssertTrue(archived.activeLinks(1).isEmpty)
        XCTAssertEqual(final.first { $0.revision == 0 }?.draft?.evidence.first?.id,lesson.id)
        for file in [workspace.database,workspace.marketURL] {
            let db = try WorkspaceDatabase(file:file,write:false)
            XCTAssertEqual(try db.rows("PRAGMA integrity_check").first?["integrity_check"],.text("ok"))
            XCTAssertTrue(try db.rows("PRAGMA foreign_key_check").isEmpty)
        }
        print("Decision loop · reopened offline",result.sessions,result.classification)
    }

    private func challenge(_ api:APIClient,account:String,ref:DecisionRef,evidence:DecisionEvidence,
                           port:Int,model:String) async throws -> DecisionEvidence {
        _ = try await api.request("/api/model-settings",method:"PUT",body:.object([
            "provider":.text("custom"),"model":.text(model),"base_url":.text("http://127.0.0.1:\(port)/v1")]))
        let current = try await api.reviewRoute()
        let challenge = DecisionChallenge(account:account,ref:ref,route:try XCTUnwrap(current),selected:[evidence.id],objective:.counter)
        var reply = ChatMessage(role:.assistant,text:"")
        reply.localOnly = true
        let records = try await api.research("",symbols:[],history:[],effort:nil,challenge:challenge) { reply.text += $0 }
        reply.complete(with:records)
        let answer = try XCTUnwrap(reply.answer)
        XCTAssertEqual(answer.kind,.inference)
        XCTAssertEqual(reply.citations?.count,1)
        XCTAssertFalse(reply.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        _ = try await api.request("/api/workspace-docs/native-research-history",method:"PUT",
                                  body:.object(["value":try .encoding([reply])]),account:account)
        print("Decision loop · local review characters",reply.text.count)
        return answer
    }
}
