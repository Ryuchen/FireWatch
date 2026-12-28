import XCTest
@testable import FireWatch

@MainActor
final class NativeServicesTests: XCTestCase {
    func testInvalidCandidateStillNeedsValidation() async throws {
        let spec = try NativeStrategy.spec(.object([:]))
        let tools = NativeAgentTools { _,frame,_ in
            let input = try JSONDecoder().decode(JSONValue.self,from:Data((frame["content"]?.stringValue ?? "").utf8))
            let count = input["observations"]?.arrayValue?.count
            if count == 0 || count == 2 {
                return .object(["action":.text("validate_candidate_spec"),
                                "args":.object(["candidate":count == 0 ? .object([:]):spec])])
            }
            return .object(["final":.object(["thesis":.text("回放验证"),"candidate_id":.number(1)])])
        }
        let receipt = try await tools.invoke("alpha",task:.null,tools:[:],required:["validate_candidate_spec"],
                                             fields:["thesis"],effort:nil)
        XCTAssertEqual(receipt.steps.compactMap { $0["kind"]?.stringValue },["tool","final_error","tool","final"])
        XCTAssertEqual(receipt.final["spec"],spec)
    }

    func testCandidateCannotReferenceAnotherRunOrChangeParameters() async throws {
        let spec = try NativeStrategy.spec(.object([:]))
        let validations: [JSONValue] = [.object(["candidate_id":.number(2)]),
            .object(["candidate_id":.number(1),"spec":.object(["entry_day":.text("fri")])]),
            .object(["spec":.object(["entry_day":.text("fri")])])]
        for final in validations {
            let tools = NativeAgentTools { _,frame,_ in
                let input = try JSONDecoder().decode(JSONValue.self,from:Data((frame["content"]?.stringValue ?? "").utf8))
                if input["observations"] == .array([]) {
                    return .object(["action":.text("validate_candidate_spec"),"args":.object(["candidate":spec])])
                }
                return .object(["final":final])
            }
            do {
                _ = try await tools.invoke("alpha",task:.null,tools:[:],required:["validate_candidate_spec"],fields:[],effort:nil)
                XCTFail("接受了未通过校验的候选")
            } catch APIError.http(status:502,detail:_) {}
        }
    }

    func testNativeAgentGeneration() async throws {
        let (native,old,home) = try await clients()
        let account = "gen-"+UUID().uuidString
        let api = "/api/evolution/campaigns"
        let workspace = NativeWorkspace(database:home.appendingPathComponent("tracking.sqlite3"))
        let sample = try JSONDecoder().decode(JSONValue.self,from:Data(contentsOf:home.appendingPathComponent("campaign.json")))
        let campaign = try await native.request(api,method:"POST",body:sample["body"],account:account)
        let id = try XCTUnwrap(campaign["campaign"]?["id"]?.stringValue)
        let spec = try NativeStrategy.spec(.object([:]))
        let tools = NativeAgentTools { role,frame,_ in
            let request = try JSONDecoder().decode(JSONValue.self,from:Data((frame["content"]?.stringValue ?? "").utf8))
            let calls = request["observations"]?.arrayValue?.count ?? 0
            let actions:[String]
            var final:[String:JSONValue] = ["summary":.text("核验完毕")]
            switch role {
            case "alpha":
                actions = ["get_template_parameters","validate_candidate_spec"]
                final = ["spec":spec,"thesis":.text("突破"),"falsification":.text("样本外回撤")]
            case "critic":
                actions = ["inspect_candidate_rules","check_duplicate_in_campaign"]
                final = ["verdict":.text("pass"),"reasons":.array([.text("参数合法")])]
            case "validator":
                actions = ["run_portfolio_backtest","run_robustness_and_cost","get_stress_and_shadow","evaluate_hard_gate"]
            case "attribution":
                actions = ["get_validation_breakdown"]
                final["failure_mode"] = .text("alpha_confirmed")
                final["lesson"] = .text("保留压力测试")
                final["suggested_next_direction"] = .text("扩展样本")
            default:
                actions = request["task"]?["goal"] != nil && frame["instructions"]?.stringValue?.contains("get_market_regime") == true
                    ? ["get_market_regime","get_campaign_progress"]:["get_generation_outcomes"]
                final["focus_brief"] = .text("检查复现")
            }
            return calls < actions.count ? .object(["action":.text(actions[calls]),"args":.object(["candidate":spec])]) : .object(["final":.object(final)])
        }
        let job = EvolutionJob(workspace:workspace,client:await native.clientID,token:nil,account:account,id:id,feed:nil,
                               model:.object(["model":.text("fixture")]),tools:tools)
        let lease = try XCTUnwrap(job.change(.start).stringValue)
        XCTAssertThrowsError(try job.change(.start))
        _ = try job.change(.pause)
        XCTAssertThrowsError(try job.change(.stage(lease,"alpha")))
        let result = try await job.run(lease:XCTUnwrap(job.change(.start).stringValue))
        XCTAssertEqual(result["campaign"]?["status"],.text("completed"))
        XCTAssertEqual(result["hypotheses"]?.arrayValue?.last?["status"],.text("critic_rejected"))
        XCTAssertEqual(result["runs"]?.arrayValue?.count,1)
        let saved = try XCTUnwrap(result["runs"]?.arrayValue?.first)
        let checks = try XCTUnwrap(saved["gate"]?["checks"]?.arrayValue)
        XCTAssertEqual(checks.count,7)
        for check in checks {
            let legacy = try XCTUnwrap(sample["gate"]?["checks"]?.arrayValue?.first { $0["key"] == check["key"] })
            XCTAssertEqual(check["value"],legacy["value"],check["key"]?.stringValue ?? "")
            XCTAssertEqual(check["passed"],legacy["passed"])
        }
        XCTAssertEqual(saved["gate"]?["score"],sample["gate"]?["score"])
        let paper = try XCTUnwrap(saved["paper_strategy_id"]?.stringValue)
        let again = try await native.request(api+"/"+id+"/promote",method:"POST",
            body:.object(["hypothesis_id":try XCTUnwrap(saved["hypothesis_id"])]),account:account)
        XCTAssertEqual(again["paper_strategy"]?["id"],.text(paper))
        let sync = try await job.syncPaper()
        XCTAssertEqual(sync["memories_added"],.number(0))
        XCTAssertEqual(result["memories"]?.arrayValue?.count,1)
        XCTAssertEqual(result["traces"]?.arrayValue?.count,8)
        XCTAssertThrowsError(try job.change(.start))
        let reopened = try await old.request(api+"/"+id,account:account)
        XCTAssertEqual(reopened["campaign"]?["completed_generations"],.number(1))
        let run = try XCTUnwrap(result["runs"]?.arrayValue?.first?["backtest_run_id"]?.stringValue)
        let verify = try await native.request("/api/research/portfolio-backtests/"+run+"/verify",method:"POST",body:.object([:]),account:account)
        XCTAssertEqual(verify["verified"],.bool(true))

        var input = try XCTUnwrap(sample["body"]?.objectValue)
        var config = try XCTUnwrap(input["config"]?.objectValue)
        config["max_generations"] = .number(2)
        input["config"] = .object(config)
        let multi = try await native.request(api,method:"POST",body:.object(input),account:account)
        let second = try XCTUnwrap(multi["campaign"]?["id"]?.stringValue)
        let interrupt = NativeAgentTools { role,frame,effort in
            let request = try JSONDecoder().decode(JSONValue.self,from:Data((frame["content"]?.stringValue ?? "").utf8))
            if role == "cio",request["task"]?["generation"] == .number(2) { throw URLError(.networkConnectionLost) }
            return try await tools.ask(role,frame,effort)
        }
        func reopen(_ provider:NativeAgentTools) -> EvolutionJob {
            EvolutionJob(workspace:NativeWorkspace(database:home.appendingPathComponent("tracking.sqlite3")),
                         client:job.client,token:nil,account:account,id:second,feed:nil,model:job.model,tools:provider)
        }
        let interrupted = reopen(interrupt)
        do {
            _ = try await interrupted.run(lease:XCTUnwrap(interrupted.change(.start).stringValue))
            XCTFail("第二代断线应终止任务")
        } catch let error as URLError { XCTAssertEqual(error.code,.networkConnectionLost) }
        let resumed = reopen(tools)
        let before = try resumed.detail()
        XCTAssertEqual(before["campaign"]?["completed_generations"],.number(1))
        XCTAssertEqual(before["campaign"]?["status"],.text("failed"))
        let final = try await resumed.run(lease:XCTUnwrap(resumed.change(.start).stringValue))
        XCTAssertEqual(final["campaign"]?["completed_generations"],.number(2))
        XCTAssertEqual(final["runs"],before["runs"])
        XCTAssertEqual(final["hypotheses"]?.arrayValue?.count,4)
        XCTAssertEqual(final["summary_counts"]?["deployed"],.number(1))
    }

    private func receipt(_ day: String, _ side: String, _ db:WorkspaceDatabase,
                         _ owner:String, _ account:String, _ strategy:String, buy: JSONValue? = nil) throws -> JSONValue {
        let id = UUID().uuidString.lowercased(), request = UUID().uuidString.lowercased()
        let price = side == "buy" ? "10" : "11"
        let pnl = side == "buy" ? "" : "9900"
        let fill = try db.rows("""
            INSERT INTO paper_fills(request,client,account,currency,symbol,side,quantity,price,fee,amount,realized,filled_at,note,anchor)
            VALUES(?,?,?,'CNY','sh600017',?,100,?,50,?,NULLIF(?,''),?,'',?) RETURNING id
            """,[request,owner,account,side,price,price+"0000",pnl,day+"T09:35:00+08:00","strategy:"+strategy+":"+id])
        let key = try XCTUnwrap(fill.first?["id"])
        var row: [String: JSONValue] = ["id": .text(request), "symbol": .text("sh600017"), "side": .text(side),
            "price": .text(price), "reference": .number(10), "quantity": .number(100), "fee": .number(50),
            "fill_id": key, "state": .text("filled")]
        row["buy_id"] = buy
        let text = String(decoding: try JSONEncoder().encode([row]), as: UTF8.self)
        let signal = side == "buy" ? "2026-11-09" : "2026-11-10"
        try db.rows("""
            INSERT INTO paper_strategy_plans(id,strategy,signal_day,execution_day,payload,outcome)
            VALUES(?,?,?,?,?,?)
            """,[id,strategy,signal,day,"{\"orders\":"+text+"}",text])
        return key
    }

    func testPaperLearningNeedsThreeCompleteDaysAndPnL() {
        func pnl(_ days: Int, _ value: JSONValue) -> JSONValue? {
            EvolutionJob.paperPnL(.object(["summary": .object(["complete_days": .number(Double(days)), "pnl": value])]))
        }
        for day in 0...2 { XCTAssertNil(pnl(day,.number(5))) }
        XCTAssertNil(pnl(3,.null))
        XCTAssertEqual(pnl(3,.number(0)),.number(0))
        XCTAssertEqual(pnl(3,.number(-100)),.number(-100))
    }

    func testNativeExperimentRouteAndRetry() async throws {
        try await NativeHTTP.$testProtocol.withValue(ModelResponses.self) { try await exerciseExperiment() }
    }

    private func exerciseExperiment() async throws {
        let (client,_,home) = try await clients()
        let server = "https://models.invalid"
        let directory = home.appendingPathComponent("replay-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        try WorkspaceDatabase.prepare(in:directory)
        await client.useWorkspace(NativeWorkspace(database:directory.appendingPathComponent("tracking.sqlite3")))
        let path = "/api/evolution/campaigns",account = "isolated"
        let fixture = try JSONDecoder().decode(JSONValue.self,from:Data(contentsOf:home.appendingPathComponent("campaign.json")))
        var input = try XCTUnwrap(fixture["body"]?.objectValue)
        input["auto_start"] = .bool(true)
        input["wait"] = .bool(true)
        for model in ["offline-unavailable","offline-replay"] {
            _ = try await client.request("/api/model-settings",method:"PUT",body:.object(["provider":.text("custom"),
                "base_url":.text(server),"model":.text(model),"api_key":.text(UUID().uuidString)]))
            if model == "offline-unavailable" {
                do { _ = try await client.request(path,method:"POST",body:.object(input),account:account);XCTFail("outage accepted") }
                catch APIError.http(status:503,detail:_) {}
            }
        }
        let overview = try await client.request("/api/evolution/overview",account:account)
        let id = try XCTUnwrap(overview["campaigns"]?.arrayValue?.first?["id"]?.stringValue)
        let route = path+"/"+id
        let failed = try await client.request(route,account:account)
        XCTAssertEqual(failed["campaign"]?["status"],.text("failed"))
        XCTAssertEqual(failed["hypotheses"],.array([]))
        XCTAssertEqual(failed["traces"]?.arrayValue?.last?["status"],.text("error"))
        let result = try await client.request(route+"/start",method:"POST",body:.object(["wait":.bool(true)]),account:account)
        XCTAssertEqual(result["campaign"]?["status"],.text("completed"))
        XCTAssertEqual(result["summary_counts"]?["deployed"],.number(1))
        let replay = try await client.request(route+"/start",method:"POST",body:.object(["wait":.bool(true)]),account:account)
        XCTAssertEqual(result["runs"],replay["runs"])
        let synced = try await client.request(route+"/sync-paper",method:"POST",body:.object([:]),account:account)
        XCTAssertEqual(synced["memories_added"],.number(0))
        let db = try WorkspaceDatabase(file:directory.appendingPathComponent("tracking.sqlite3"),write:true)
        let owner = await client.clientID
        let strategy = try XCTUnwrap(result["runs"]?.arrayValue?.first?["paper_strategy_id"]?.stringValue)
        try db.rows("INSERT INTO paper_wallets(client,account,currency,initial,cash) VALUES(?,?,'CNY',1000000,1000000)",[owner,account])
        let buy = try receipt("2026-11-10","buy",db,owner,account,strategy)
        _ = try receipt("2026-11-11","sell",db,owner,account,strategy,buy:buy)
        for expected in [1,0] {
            let report = try await client.request(route+"/sync-paper",method:"POST",body:.object([:]),account:account)
            XCTAssertEqual(report["memories_added"]?.intValue,expected)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(report["snapshots"]?[strategy]?["summary"]?["complete_days"]?.intValue),3)
            XCTAssertEqual(report["snapshots"]?[strategy]?["summary"]?["pnl"],.number(9900))
            let cards = report["detail"]?["memories"]?.arrayValue?.filter { $0["regime_tag"] == .text("live_paper") }
            XCTAssertEqual(cards?.count,1)
            XCTAssertEqual(cards?.first?["sample_count"],.number(1))
        }
    }

    func testEvolutionPromotion() async throws {
        let (native,old,home) = try await clients()
        let account = "evo-" + UUID().uuidString
        let api = "/api/evolution/campaigns"
        let config:JSONValue = .object(["start":.text("2026-01-05"),"end":.text("2026-06-10"),
                                      "symbols":.array([.text("sh600017")]),"auto_start":.bool(false)])
        let created = try await native.request(api,method:"POST",body:config,account:account)
        let campaign = try XCTUnwrap(created["campaign"]?["id"]?.stringValue)
        let route = api + "/" + campaign
        let base = "/api/research/portfolio-backtests"
        let id = UUID().uuidString.lowercased()
        let draft:JSONValue = .object(["id":.text(id),"base_revision":.number(0),"name":.text("候选"),"spec":.object([:])])
        let definition = try await native.request(base+"/definitions",method:"POST",body:draft,account:account)
        let data = try Data(contentsOf:home.appendingPathComponent("sample.json"))
        var body = try XCTUnwrap(JSONDecoder().decode(JSONValue.self,from:data).objectValue)
        body["definition"] = .object(["id":.text(id),"revision":.number(1)])
        let result = try await native.request(base,method:"POST",body:.object(body),account:account)
        let archive = try XCTUnwrap(result["id"]?.stringValue)
        let ref = try await decide(native,.save(id:UUID().uuidString.lowercased(),edit:0,base:0,plan:samplePlan(),publish:true),account:account)
        try await decide(native,.attach(ref,kind:.campaign,target:campaign),account:account)
        try await decide(native,.attach(ref,kind:.backtest,target:archive),account:account)
        let db = try WorkspaceDatabase(file:home.appendingPathComponent("tracking.sqlite3"),write:true)
        // Evolution archives a private candidate before it publishes a strategy definition.
        try db.rows("DELETE FROM strategy_definitions WHERE id=?",[id])
        let h = UUID().uuidString.lowercased(), run = UUID().uuidString.lowercased()
        let spec = String(decoding:try JSONEncoder().encode(definition["spec"]),as:UTF8.self)
        try db.rows("""
            INSERT INTO evolution_hypotheses(id,campaign,client,account,generation,seq,template,spec,thesis,
                falsification,generator,regime,critic,status,fingerprint,created_at)
            SELECT ?,id,client,account,1,1,'breakout',?,'a','b','c','{}','{"verdict":"reject"}','gate_passed','d',created_at
            FROM evolution_campaigns WHERE id=?
            """,[h,spec,campaign])
        let keys = try XCTUnwrap(NativeWorkspace.resource("EvolutionCatalog")["gate_fields"]?.objectValue).keys
        let checks = keys.map { JSONValue.object(["key":.text($0),"passed":.bool(true)]) }
        let gate = JSONValue.object(["passed":.bool(true),"checks":.array(checks)])
        try db.rows("""
            INSERT INTO evolution_runs(id,campaign,hypothesis,client,account,kind,backtest_run,definition_id,
                definition_revision,definition_name,metrics,gate,status,created_at)
            SELECT ?,campaign,id,client,account,'backtest',?,?,1,'候选','{}',?,'done',created_at
            FROM evolution_hypotheses WHERE id=?
            """,[run,archive,id,String(decoding:try JSONEncoder().encode(gate),as:UTF8.self),h])
        let input:JSONValue = .object(["hypothesis_id":.text(h)])
        do {
            _ = try await native.request(route+"/promote",method:"POST",body:input,account:account)
            XCTFail("Veto ignored")
        } catch APIError.http(status:422,detail:_) {}
        XCTAssertTrue(try db.rows("SELECT 1 FROM strategy_definitions WHERE id=?",[id]).isEmpty)
        try db.rows(#"UPDATE evolution_hypotheses SET critic='{"verdict":"pass"}' WHERE id=?"#,[h])
        for incomplete in [Array(checks.dropLast()), checks.map { node -> JSONValue in
            guard node == checks.first else { return node }
            return .object(["key":node["key"] ?? .null,"passed":.bool(false)])
        }] {
            let changed = JSONValue.object(["passed":.bool(true),"checks":.array(incomplete)])
            try db.rows("UPDATE evolution_runs SET gate=? WHERE id=?",[try NativeDecision.json(changed),run])
            do {
                _ = try await native.request(route+"/promote",method:"POST",body:input,account:account)
                XCTFail("检查缺项或未通过时禁止晋级")
            } catch APIError.http(status:422,detail:_) {}
            XCTAssertTrue(try db.rows("SELECT 1 FROM paper_strategies WHERE account=?",[account]).isEmpty)
        }
        try db.rows("UPDATE evolution_runs SET gate=? WHERE id=?",[try NativeDecision.json(gate),run])
        let first:PromotionDTO = try await native.requestCodable(route+"/promote",method:"POST",body:input,account:account)
        let paper = try XCTUnwrap(first.id)
        let related = try await files(old,account:account)
        XCTAssertEqual(Set(related.first?.activeLinks(1).map(\.target) ?? []), [campaign,archive])
        let version = try XCTUnwrap(result["variants"]?.arrayValue?.first?["strategy_version"]?.stringValue)
        let sample = try XCTUnwrap(DecisionSample.all(related).first)
        XCTAssertTrue(sample.matches("候选 V1"))
        XCTAssertTrue(sample.matches(String(version.prefix(12))))
        let item = try XCTUnwrap(first.detail?["runs"]?.arrayValue?.first { $0["hypothesis_id"] == .text(h) })
        XCTAssertEqual(item["paper_strategy_id"],.text(paper))
        XCTAssertEqual(item["backtest_run_id"],.text(archive))
        XCTAssertEqual(item["definition_id"],.text(id))
        XCTAssertEqual(item["definition_revision"],.number(1))
        let before = try await native.request("/api/paper",account:account)
        let reviewID = UUID()
        let review = DecisionEdit.review(ref,.init(result:"对照同一快照"))
        for engine in [native,old] { try await decide(engine,review,account:account,request:reviewID) }
        let reviews = try await files(native,account:account).first?.reviews
        XCTAssertEqual(reviews?.count,1)
        let comparison = try XCTUnwrap(reviews?.first?.comparison)
        XCTAssertTrue(comparison.contains("冻结输入复跑一致"),comparison)
        XCTAssertTrue(comparison.contains(PortfolioHistory.benchmark))
        XCTAssertTrue(comparison.contains("相差"))
        let after = try await old.request("/api/paper",account:account)
        XCTAssertEqual(before,after)
        for engine in [native,old] {
            let replay = try await engine.request(route+"/promote",method:"POST",body:input,account:account)
            XCTAssertEqual(replay["paper_strategy"]?["id"],.text(paper))
            XCTAssertEqual(replay["detail"]?["live_paper"],first.detail?["live_paper"])
        }
        XCTAssertEqual(try db.rows("SELECT 1 FROM strategy_definitions WHERE id=?",[id]).count,1)
        XCTAssertEqual(try db.rows("SELECT 1 FROM paper_strategies WHERE account=?",[account]).count,1)
    }

    func testEvolutionAcrossWindows() async throws {
        let (native,old,home) = try await clients()
        let account = "evo-" + UUID().uuidString
        let base = "/api/evolution/"
        let overview = try await native.request(base+"overview",account:account)
        let legacy = try await old.request(base+"overview",account:account)
        for key in ["gate_fields","defaults","templates","roles","campaigns","model"] {
            XCTAssertTrue(overview[key] == legacy[key], "Different \(key)")
        }
        let settings: JSONValue = .object(["reasoning_effort":.text("low"),"use_model":.bool(true)])
        _ = try await native.request(base+"roles/cio",method:"PUT",body:settings,account:account)
        let roles = try await old.request(base+"roles",account:account)
        XCTAssertEqual(roles["roles"]?.arrayValue?.first?["reasoning_effort"],.text("low"))
        let config: JSONValue = .object(["goal":.text("核对双向记录"),"start":.text("2026-01-05"),"end":.text("2026-06-10"),
                                        "symbols":.array([.text("sh600017")]),"auto_start":.bool(false)])
        let route = base+"campaigns"
        for (writer,reader) in [(native,old),(old,native)] {
            let created = try await writer.request(route,method:"POST",body:config,account:account)
            let campaign = try XCTUnwrap(created["campaign"])
            let id = try XCTUnwrap(campaign["id"]?.stringValue)
            let path = route + "/" + id
            let detail = try await reader.request(path,account:account)
            XCTAssertEqual(detail["campaign"],campaign)
            let db = try WorkspaceDatabase(file:home.appendingPathComponent("tracking.sqlite3"),write:true)
            let trace = UUID().uuidString
            try db.rows("""
                INSERT INTO evolution_agent_traces(id,campaign,client,account,role,generation,status,model,steps,tool_calls,trace,created_at)
                SELECT ?,id,client,account,'critic',1,'done','{}',1,0,'[{"step":1}]',created_at FROM evolution_campaigns WHERE id=?
                """,[trace,id])
            let first = try await native.request(path+"/traces/"+trace,account:account)
            let second = try await old.request(path+"/traces/"+trace,account:account)
            XCTAssertEqual(first,second)
            let full = try await native.request(path,account:account)
            let other = try await old.request(path,account:account)
            for key in ["traces","runs","hypotheses","memories","summary_counts","edges"] { XCTAssertEqual(full[key],other[key]) }
            do {
                _ = try await native.request(path,method:"DELETE",account:"other")
                XCTFail("Wrong account")
            } catch APIError.http(status:404,detail:_) {}
            _ = try await reader.request(path,method:"DELETE",account:account)
            XCTAssertTrue(try db.rows("SELECT 1 FROM evolution_agent_traces WHERE id=?",[trace]).isEmpty)
        }
    }

    func testStatementAcrossWindows() async throws {
        let (native,old,_) = try await clients()
        let registration: JSONValue = .object(["username":.text(UUID().uuidString),"password":.text(UUID().uuidString),"broker":.text("测试")])
        _ = try await old.request("/api/identity/register",method:"POST",body:registration)
        let session = try await native.request("/api/identity/session")
        let owner = "user:" + (try XCTUnwrap(session["user"]?["id"]?.stringValue))
        let account = try XCTUnwrap(session["accounts"]?.arrayValue?.first?["id"]?.stringValue)
        await native.updateClientID(owner)
        await old.updateClientID(owner)
        let path = "/api/ledger/" + account
        let fees: JSONValue = .object(["transfer_fee_cents":.number(4),"cny_buy_schedule":.bool(true)])
        _ = try await native.request(path+"/fees",method:"PUT",body:fees)
        let deposit: JSONValue = .object(["request_id":.text("deposit"),"currency":.text("CNY"),"kind":.text("deposit"),"amount":.text("90000.36")])
        func trade(_ key:String,_ count:Int,_ buy:Bool = true) -> JSONValue {
            .object(["request_id":.text(key),"symbol":.text("sh600017"),"side":.text(buy ? "buy":"sell"),
                     "quantity":.number(Double(count)),"price":.text(buy ? "10.0050":"11.04"),"order":.text(buy ? "a":"b")])
        }
        let initial: JSONValue = .object(["records":.array([deposit,trade("1",300)])])
        let second: JSONValue = .object(["records":.array([trade("2",200),trade("3",100,false)])])
        let first = try await native.request(path+"/import",method:"POST",body:initial)
        let fromDisk = try await old.request(path)
        XCTAssertEqual(first["snapshot"],fromDisk)
        let updated = try await old.request(path+"/import",method:"POST",body:second)
        let replay = try await native.request(path+"/import",method:"POST",body:second)
        XCTAssertEqual(replay["snapshot"],updated["snapshot"])
        let conflict: JSONValue = .object(["records":.array([trade("1",200),trade("4",500,false),trade("5",400,false)])])
        let response = try await native.request(path+"/import",method:"POST",body:conflict)
        XCTAssertEqual(response["conflicts"]?.arrayValue?.count,2)
        let end = try await old.request(path)
        XCTAssertEqual(end,response["snapshot"])
        XCTAssertEqual(end["positions"],.object([:]))
        XCTAssertEqual(end["fills"]?.arrayValue?.count,4)
        let endpoint = "/api/eod-audit/" + account + "/audit"
        let swiftAudit = try await native.request(endpoint,method:"POST",body:.object([:]))
        let savedAudit = try await old.request(endpoint,method:"POST",body:.object([:]))
        var a = try XCTUnwrap(swiftAudit.objectValue), b = try XCTUnwrap(savedAudit.objectValue)
        a.removeValue(forKey:"generated_at")
        b.removeValue(forKey:"generated_at")
        XCTAssertEqual(a,b)
        let swiftHistory = try await native.request(endpoint+"/history?limit=2")
        let savedHistory = try await old.request(endpoint+"/history?limit=2")
        XCTAssertEqual(swiftHistory,savedHistory)
        XCTAssertEqual(swiftHistory["history"]?.arrayValue?.count,2)
        let combined = try await native.request(path+"/merged?currency=CNY")
        let baseline = try await old.request(path+"/merged?currency=CNY")
        XCTAssertEqual(combined,baseline)
        do {
            _ = try await native.request(path+"/import",method:"POST",body:initial,account:"other")
            XCTFail("Cross-account import")
        } catch APIError.unauthorized {}
    }

    func testIdentityWrites() async throws {
        let (native, old, home) = try await clients()
        let prefix = "/api/identity/"
        let name = UUID().uuidString
        let secret = UUID().uuidString, next = UUID().uuidString
        let registration: JSONValue = .object(["username": .text(name), "password": .text(secret), "broker": .text("测试")])
        _ = try await old.request(prefix + "register", method: "POST", body: registration)
        let session = try await native.request(prefix + "session")
        let owner = "user:" + (try XCTUnwrap(session["user"]?["id"]?.stringValue))
        let account = try XCTUnwrap(session["accounts"]?.arrayValue?.first?["id"]?.stringValue)
        await native.updateClientID(owner)
        await old.updateClientID(owner)
        let another = APIClient(clientID: owner)
        await another.useWorkspace(NativeWorkspace(database:home.appendingPathComponent("tracking.sqlite3")))
        _ = try await another.request(prefix + "login", method: "POST", body: registration)
        let db = try WorkspaceDatabase(file: home.appendingPathComponent("tracking.sqlite3"), write: true)
        _ = try db.transaction(write: true) {
            try db.rows("INSERT INTO brokerage_reference(account,payload) VALUES(?,?)", [account, #"{"version":2,"amount":0}"#])
        }
        let updated = try await native.request(prefix + "session")
        XCTAssertEqual(updated["accounts"]?.arrayValue?.first?["has_reference"], .bool(true))
        let ref = prefix + "accounts/" + account + "/reference"
        let snapshot = try await native.request(ref)
        let fromAPI = try await old.request(ref)
        XCTAssertEqual(snapshot, fromAPI)
        let portfolios = prefix + "portfolios"
        let stock: JSONValue = .object(["symbol": .text("sh600017"), "sector": .text("港口")])
        let group: JSONValue = .object(["id": .text("a_1"), "name": .text("  自建  "), "stocks": .array([stock, stock])])
        let result = try await native.request(portfolios, method: "PUT",
            body: .object(["account": .text(account), "portfolios": .array([group])]))
        XCTAssertEqual(result["portfolios"]?.arrayValue?.first?["stocks"]?.arrayValue?.count, 1)
        do {
            _ = try await native.request(portfolios, method: "PUT",
                body: .object(["account": .text(account), "portfolios": .array([group,group])]))
            XCTFail("Accepted duplicate group ids")
        } catch APIError.http(status: 422, detail: _) {}
        let retained = try await old.request(portfolios, account: account)
        XCTAssertEqual(retained, result)
        do {
            _ = try await native.request(prefix + "password", method: "PUT",
                body: .object(["previous": .text(next), "password": .text(next)]))
            XCTFail("Accepted incorrect password")
        } catch APIError.http(status: 403, detail: _) {}
        _ = try await native.request(prefix + "password", method: "PUT",
            body: .object(["previous": .text(secret), "password": .text(next)]))
        let expired = try await another.request(prefix + "session")
        XCTAssertEqual(expired["user"], .null)
        let current = try await old.request(prefix + "session")
        XCTAssertEqual(current, updated)
        _ = try await another.request(prefix + "login", method: "POST", body: .object(["username": .text(name), "password": .text(next)]))
        let signedIn = try await another.request(prefix + "session")
        XCTAssertEqual(signedIn, updated)
        let other = APIClient(clientID:UUID().uuidString.lowercased())
        await other.useWorkspace(NativeWorkspace(database:home.appendingPathComponent("tracking.sqlite3")))
        _ = try await other.request(prefix + "register", method: "POST",
            body: .object(["username": .text(UUID().uuidString), "password": .text(next), "broker": .text("测试")]))
        let second = try await other.request(prefix + "session")
        await other.updateClientID("user:" + (try XCTUnwrap(second["user"]?["id"]?.stringValue)))
        do {
            _ = try await other.request(ref)
            XCTFail("Read another user's reference")
        } catch APIError.http(status: 404, detail: _) {}
        let separate = try await other.request(portfolios, account: account)
        XCTAssertEqual(separate["portfolios"], .array([]))
    }

    func testAllocation() async throws {
        let (native, old, _) = try await clients()
        let root = "/api/research/portfolio-optimization/"
        let account = "allocation"
        let symbols = ["sh600519","sh510300","sz159915"]
        var series = [String: JSONValue]()
        for (i,symbol) in symbols.enumerated() {
            var bars = [JSONValue]()
            for j in 1...90 {
                let x = Double(j), k = Double(i+1)
                let price = 100 + 0.01*x*k + sin(x*k) * k + cos(x*0.13)
                let date = String(format: "2026-%02d-%02d", (j-1)/28+1, (j-1)%28+1)
                bars.append(.object(["date": .text(date), "close": .number(price)]))
            }
            series[symbol] = .array(bars)
        }
        var body: [String: JSONValue] = ["symbols": .array(symbols.map(JSONValue.text)), "series": .object(series),
            "risk_free_rate": .number(0.01), "current_weights": .object(["sh510300": .number(0.5),"sz159915": .number(0.5)]),
            "portfolio_value": .number(100000), "prices": .object(["sh600519": .number(1000),"sh510300": .number(3),"sz159915": .number(2)]),
            "views": .array([.object(["symbols": .array([.text("sh510300")]), "weights": .array([.number(1)]),
                                    "expected_return": .number(0.04), "confidence": .number(0.6)])]),
            "scenarios": .array([.object(["name": .text("样本"), "shocks": .object(["sh600519": .number(-0.10)])])])]
        for path in [root + "models", "/api/symbols/search?q=ETF&limit=5"] {
            let a = try await native.request(path, account: account)
            let b = try await old.request(path, account: account)
            XCTAssertEqual(a,b)
        }
        let query: JSONValue = .object(["text": .text("沪深300ETF基金、货币ETF, 510300")])
        let names = try await native.request("/api/symbols/resolve", method: "POST", body: query, account: account)
        let legacy = try await old.request("/api/symbols/resolve", method: "POST", body: query, account: account)
        XCTAssertEqual(names,legacy)
        for method in ["risk_parity","min_variance","max_sharpe","kelly","black_litterman"] {
            body["method"] = .text(method)
            let expected = try await old.request(root + "optimize", method: "POST", body: .object(body))
            let actual = try await native.request(root + "optimize", method: "POST", body: .object(body))
            try APIIntegrationTests.compare(actual, expected, path: method)
            _ = try JSONDecoder().decode(OptimizationDTO.self, from: JSONEncoder().encode(actual))
        }
        body["series"] = .object(series.mapValues { .array(Array(($0.arrayValue ?? []).prefix(20))) })
        do {
            _ = try await native.request(root + "optimize", method: "POST", body: .object(body))
            XCTFail("Only 19 returns")
        } catch APIError.http(status: 400, detail: _) {}
    }

    func testPaperStrategyControls() async throws {
        let (native, old, home) = try await clients()
        let api = "/api/paper/strategies"
        let controls = api + "/controls"
        let account = "deploy-" + UUID().uuidString
        let data = try Data(contentsOf: home.appendingPathComponent("sample.json"))
        let input = try JSONDecoder().decode(JSONValue.self, from: data)
        let run = try await native.request("/api/research/portfolio-backtests", method: "POST", body: input, account: account)
        let payload = JSONValue.object(["run": try XCTUnwrap(run["id"]), "variant": .text("top")])
        let first = try await native.request(api, method: "POST", body: payload, account: account)
        let second = try await old.request(api, method: "POST", body: payload, account: account)
        XCTAssertEqual(first, second)
        let strategy = try XCTUnwrap(first["id"]?.stringValue)
        let plan = UUID().uuidString.lowercased(), order = UUID().uuidString.lowercased()
        let orders: JSONValue = .object(["orders": .array([.object(["symbol": .text("sh600017"),"id": .text(order),
            "side": .text("buy"),"reference": .number(10.8)])]), "revision": .number(1), "skipped": .array([])])
        let db = try WorkspaceDatabase(file: home.appendingPathComponent("tracking.sqlite3"), write: true)
        let json = String(decoding: try JSONEncoder().encode(orders), as: UTF8.self)
        try db.rows("INSERT INTO paper_strategy_plans(id,strategy,signal_day,execution_day,payload) VALUES(?,?,'2099-01-01','2099-01-02',?)",
                    [plan,strategy,json])
        let plans = api + "/" + strategy + "/plans"
        let store = PaperStore(apiProvider: { native })
        await store.loadStrategies(account: account)
        await store.loadPlans(strategyID: strategy, account: account)
        XCTAssertNil(store.error)
        XCTAssertEqual(store.strategies.first?.id, strategy)
        XCTAssertEqual(store.plans.first?.orders.first?.reference?.value, 10.8)
        XCTAssertNil(store.plans.first?.outcome)
        let initial = try await old.request(controls, account: account)
        let pause = JSONValue.object(["request_id": .text(UUID().uuidString.lowercased()), "action": .text("pause"),
                                      "revision": try XCTUnwrap(initial["revision"]), "reason": .text("  临时暂停  ")])
        let event = try await native.request(controls, method: "POST", body: pause, account: account)
        let repeatEvent = try await old.request(controls, method: "POST", body: pause, account: account)
        XCTAssertEqual(event, repeatEvent)
        XCTAssertEqual(event["orders"], .number(1))
        let stale = JSONValue.object(["request_id": .text(UUID().uuidString.lowercased()), "action": .text("cancel_pending"),
                                      "revision": try XCTUnwrap(event["seq"]), "pending_key": try XCTUnwrap(initial["pending_key"])])
        do {
            _ = try await native.request(controls, method: "POST", body: stale, account: account)
            XCTFail("Cancelled a new plan revision")
        } catch APIError.http(status: 409, detail: _) {}
        let paused = try await old.request(controls, account: account)
        XCTAssertEqual(paused["orders"], .number(1))
        await store.loadStrategies(account: account)
        XCTAssertNotNil(store.controls?.pausedBy?.int)
        await store.updateControls(action: "resume", reason: "恢复", account: account)
        XCTAssertNil(store.error)
        XCTAssertNil(store.controls?.pausedBy)
        await store.updateControls(action: "cancel_pending", reason: "撤销", account: account)
        XCTAssertNil(store.error)
        XCTAssertEqual(store.controls?.orders?.int, 0)
        for path in [api, controls, plans, plans + "/" + plan] {
            let a = try await native.request(path, account: account)
            let b = try await old.request(path, account: account)
            try APIIntegrationTests.compare(a,b,path: path)
        }
        let history = api + "/" + strategy + "/orders"
        let recent = try await native.request(history, account:account)
        let through = try XCTUnwrap(recent["through"]?.intValue)
        let time = try XCTUnwrap(recent["as_of"]?.stringValue).replacingOccurrences(of:"+",with:"%2B")
        let pinned = history + "?through=\(through)&as_of=\(time)&state=cancelled&sort=symbol&direction=asc"
        for path in [pinned,plans+"/"+plan+"/orders/"+order+"/events",api+"/"+strategy+"/plan-status"] {
            let a = try await native.request(path,account:account)
            let b = try await old.request(path,account:account)
            XCTAssertEqual(a,b)
        }
        let cancelled = try await old.request(plans + "/" + plan, account: account)
        XCTAssertEqual(cancelled["all_cancelled"], .bool(true))
        XCTAssertEqual(cancelled["revision"], .number(4))
        XCTAssertEqual(cancelled["orders"]?.arrayValue?.first?["cancel_reason"], .text("撤销"))
        let endpoint = api + "/" + strategy + "/performance"
        func compareLedger(_ context: String) async throws -> JSONValue {
            let actual = try await native.request(endpoint, account: account)
            let expected = try await old.request(endpoint, account: account)
            try APIIntegrationTests.compare(actual, expected, path: context)
            _ = try JSONDecoder().decode(StrategyPerformanceDTO.self, from: JSONEncoder().encode(actual))
            return actual
        }
        _ = try await compareLedger("no fills")
        let owner = await native.clientID
        try db.rows("INSERT INTO paper_wallets(client,account,currency,initial,cash) VALUES(?,?,'CNY',1000000,1000000)", [owner,account])
        let buy = try receipt("2026-11-10","buy",db,owner,account,strategy)
        let opened = try await compareLedger("open without quotes")
        XCTAssertEqual(opened["summary"]?["pnl"], .null)
        _ = try receipt("2026-11-11","sell",db,owner,account,strategy,buy: buy)
        let closed = try await compareLedger("closed")
        XCTAssertEqual(closed["summary"]?["realized"], .number(9900))
        try db.rows("UPDATE paper_fills SET fee=60 WHERE account=? AND side='sell'", [account])
        let broken = try await compareLedger("receipt mismatch")
        XCTAssertEqual(broken["issues"]?.arrayValue?.count, 1)
        XCTAssertEqual(broken["summary"]?["pnl"], .null)
        do {
            _ = try await native.request(plans, account: "other")
            XCTFail("Unscoped plan access")
        } catch APIError.http(status: 404, detail: _) {}
    }

    func testPortfolioDefinitionsAndRisk() async throws {
        let (native, old, home) = try await clients()
        let base = "/api/research/portfolio-backtests"
        let account = "definitions-" + UUID().uuidString
        let samples = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: home.appendingPathComponent("runs.json")))
        let plain = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: home.appendingPathComponent("sample.json")))
        for template in ["breakout","ma_cross","rsi_reversion","boll_reversion"] {
            let id = UUID().uuidString.lowercased()
            var spec: [String: JSONValue] = ["strategy": .object(["template": .text(template)])]
            let grouped = template == "breakout"
            if grouped {
                spec["rules"] = .object(["stock_exposure_pct": .number(7.5), "group_exposure_pct": .number(12)])
                spec["plan"] = .object(["criteria": .object(["min_rvol": .number(1)])])
            }
            let request = JSONValue.object(["id": .text(id), "base_revision": .number(0), "name": .text(template), "spec": .object(spec)])
            _ = try await old.request(base + "/definitions", method:"POST",body:request,account:account)
            var row = try XCTUnwrap((grouped ? samples[1] : plain).objectValue)
            row["definition"] = .object(["id":.text(id),"revision":.number(1)])
            let expected = try await old.request(base, method:"POST",body:.object(row),account:account)
            let actual = try await native.request(base, method:"POST",body:.object(row),account:account)
            var comparable = try XCTUnwrap(actual.objectValue)
            comparable["id"] = expected["id"]
            comparable["created"] = expected["created"]
            try APIIntegrationTests.compare(.object(comparable),expected,path:template)
            for (engine,result) in [(old,actual),(native,expected)] {
                _ = try JSONDecoder().decode(BacktestRunDTO.self,from:JSONEncoder().encode(result))
                let runID = try XCTUnwrap(result["id"]?.stringValue)
                let ack = try await engine.request(base+"/"+runID+"/verify",method:"POST",body:.object([:]),account:account)
                XCTAssertEqual(ack["verified"],.bool(true),template)
            }
        }
    }

    func testPortfolioGrid() async throws {
        let (native, old, home) = try await clients()
        let path = "/api/research/portfolio-backtests"
        let account = "grid-" + UUID().uuidString
        let data = try Data(contentsOf: home.appendingPathComponent("grid.json"))
        let input = try JSONDecoder().decode(JSONValue.self, from: data)
        let run = try await native.request(path, method: "POST", body: input, account: account)
        let id = try XCTUnwrap(run["id"]?.stringValue)
        let target = path + "/" + id + "/robustness"
        var grid: [String: JSONValue] = ["hold_sessions": .array([.number(2), .number(3)])]
        var options: [String: JSONValue] = ["training_sessions": .number(60), "test_sessions": .number(10),
            "min_trades": .number(0), "objective": .text("pnl"), "truncated_tail_sessions": .number(2), "grid": .object(grid)]
        let before = try await old.request(target, method: "POST", body: .object(options), account: account)
        let after = try await native.request(target, method: "POST", body: .object(options), account: account)
        try APIIntegrationTests.compare(after, before)
        grid["slippage_bps"] = .array([.number(1), .number(100)])
        options["grid"] = .object(grid)
        let dual = try await native.request(target, method: "POST", body: .object(options), account: account)
        let baseline = try await old.request(target, method: "POST", body: .object(options), account: account)
        try APIIntegrationTests.compare(dual, baseline)
        let rows = try XCTUnwrap(dual["grid"]?.arrayValue)
        XCTAssertEqual(rows.count, 4)
        let fees = rows.compactMap { $0["stats"]?["fees"]?.intValue }
        XCTAssertEqual(Set(fees).count, 2)
    }

    func testPortfolioReplays() async throws {
        let (native, old, home) = try await clients()
        let path = "/api/research/portfolio-backtests"
        let account = "replay-" + UUID().uuidString
        let data = try Data(contentsOf: home.appendingPathComponent("runs.json"))
        let cases = try JSONDecoder().decode([JSONValue].self, from: data)
        for (i, input) in cases.enumerated() {
            let expected = try await old.request(path, method: "POST", body: input, account: account)
            let result = try await native.request(path, method: "POST", body: input, account: account)
            var row = try XCTUnwrap(result.objectValue)
            row["id"] = expected["id"]
            row["created"] = expected["created"]
            try APIIntegrationTests.compare(.object(row), expected, path: "case-\(i)")
            let runID = try XCTUnwrap(result["id"]?.stringValue)
            let decoded: BacktestRunDTO = try await native.requestCodable(path + "/" + runID, account: account)
            XCTAssertEqual(decoded.capital?.int,result["capital"]?.intValue)
            var modified = row
            modified["label"] = .text("示例<script>alert(0)</script>")
            let hostile = try JSONDecoder().decode(BacktestRunDTO.self,from:JSONEncoder().encode(modified))
            let html = try hostile.html(arm:"top",validation:false)
            XCTAssertFalse(html.contains("<script"))
            XCTAssertTrue(html.contains("示例&lt;script&gt;"))
            XCTAssertTrue(html.contains("每日绩效数据"))
            XCTAssertTrue(html.contains("<svg"))
            if decoded.walkForward != nil {
                XCTAssertTrue(try decoded.html(arm:"walk",validation:true).contains("样本外"))
            }
            let pathStudy = path + "/" + runID + "/sensitivity"
            let config = JSONValue.object(["variant": .text("top"), "compare_coverage": .bool(true),
                "period": .text(i == 2 ? "validation" : "full"), "levels": .object([
                    "hold_sessions": .array([.number(1), .number(6)]), "position_pct": .array([.number(15)]),
                    "commission_multiple": .array([.number(2), .number(0.5)]), "slippage_bps": .array([.number(1)]),
                    "min_rvol": .array([.number(3)])])])
            let first = i % 2 == 0 ? native : old
            let second = i % 2 == 0 ? old : native
            let study = try await first.request(pathStudy, method: "POST", body: config, account: account)
            _ = try JSONDecoder().decode(SensitivityDTO.self,from:JSONEncoder().encode(study))
            let studyID = try XCTUnwrap(study["id"]?.stringValue)
            let endpoint = pathStudy + "/" + studyID
            let copy = try await second.request(endpoint, account: account)
            try APIIntegrationTests.compare(copy, study, path: "study-\(i)")
            let verify = try await second.request(endpoint + "/verify", method: "POST", body: .object([:]), account: account)
            XCTAssertEqual(verify["verified"], .bool(true), "study-\(i)")
            let repeated = try await second.request(pathStudy, method: "POST", body: config, account: account)
            XCTAssertEqual(repeated["id"], study["id"])
            XCTAssertEqual(repeated["created"], study["created"])
            let trace = endpoint + "/trace/1"
            let before = try await old.request(trace, method: "POST", body: .object([:]), account: account)
            let after = try await native.request(trace, method: "POST", body: .object([:]), account: account)
            try APIIntegrationTests.compare(after, before, path: "trace-\(i)")
            for (api, record) in [(old, result), (native, expected)] {
                let id = try XCTUnwrap(record["id"]?.stringValue)
                let check = try await api.request(path + "/" + id + "/verify", method: "POST", body: .object([:]), account: account)
                XCTAssertEqual(check["verified"], .bool(true), "case-\(i)")
            }
        }
        var invalid = try XCTUnwrap(cases.first?.objectValue)
        invalid["walk_forward"] = .object(["training_sessions": .number(5), "test_sessions": .number(2)])
        do {
            _ = try await native.request(path, method: "POST", body: .object(invalid), account: account)
            XCTFail("Accepted a validation period without any sessions")
        } catch APIError.http(status: 422, detail: _) {}
        let all = try await native.request(path, account: account)
        XCTAssertEqual(all.arrayValue?.count, cases.count * 2)
    }

    func testMarketSamplesMatchFixturesAndRejectFuturePrices() async throws {
        let (local, old, home) = try await clients()
        let stamp = try Date("2026-01-02T10:05:01+08:00", strategy: .iso8601)
        let symbol = "sh600519"
        let wire = try Data(contentsOf: home.appendingPathComponent("quote.bin"))
        let tick = try XCTUnwrap(NativeFeed.decodeQuotes(wire, wanted: [symbol], at: stamp).first)
        let expected = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: home.appendingPathComponent("quote.json")))
        for (key, value) in expected { XCTAssertEqual(tick[key], value, key) }
        let international = try Data(contentsOf: home.appendingPathComponent("international.bin"))
        let comparison = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: home.appendingPathComponent("international.json")))
        let rows = try NativeFeed.decodeQuotes(international, wanted: Set(comparison.keys), at: stamp)
        XCTAssertEqual(rows.count, comparison.count)
        for row in rows {
            let name = try XCTUnwrap(row["symbol"]?.stringValue)
            let fields = try XCTUnwrap(comparison[name]?.objectValue)
            for (key, value) in fields { XCTAssertEqual(row[key], value, name + " " + key) }
        }
        let future = try NativeFeed.decodeQuotes(wire, wanted: [symbol], at: stamp.addingTimeInterval(-20))
        XCTAssertEqual(future.first?["stale"], .bool(true))
        let model = AppModel()
        let quote = try XCTUnwrap(Quote(value: tick))
        XCTAssertEqual(model.applyFeed([quote], requested: [symbol], now: stamp.addingTimeInterval(-20)), [symbol])
        XCTAssertNil(model.quotes[symbol])
        XCTAssertEqual(model.applyFeed([quote], requested: [symbol], now: stamp.addingTimeInterval(90)), [symbol])
        XCTAssertTrue(model.applyFeed([quote], requested: [symbol], now: stamp.addingTimeInterval(6 * 3600)).isEmpty)
        let db = NativeWorkspace(database: home.appendingPathComponent("tracking.sqlite3"))
        let data = try Data(contentsOf: home.appendingPathComponent("intraday.json"))
        for sample in try JSONDecoder().decode([JSONValue].self, from: data) {
            let period = try XCTUnwrap(sample["period"]?.stringValue)
            let query = try XCTUnwrap(NativeSeries("/api/market/series?symbol=sh600519&period=\(period)&adjustment=raw"))
            let value = try query.parse(JSONEncoder().encode(sample["payload"]), workspace: db, cutoff: stamp)
            XCTAssertEqual(value["rows"], sample["rows"])
            XCTAssertEqual(value["previous_close"], sample["prior"])
        }
        for market in ["CN","HK","US"] {
            let url = "/api/market/calendar/\(market)?start=2026-02-10&end=2026-03-03"
            let expected = try await old.request(url)
            let actual = try await local.request(url)
            XCTAssertEqual(actual, expected)
        }
    }

    func testNativeChartAndOfflineWarehouse() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try WorkspaceDatabase.prepare(in: home)
        let workspace = NativeWorkspace(database: home.appendingPathComponent("tracking.sqlite3"))
        let path = "/api/market/series?symbol=sh600519&period=day&adjustment=raw"
        let bytes = Data(#"{"data":{"sh600519":{"day":[["2025-01-02",10,10,11,9,5],["2025-01-03",10,12,12,10,6],["2025-01-06",11,9,11,10,5],["2099-01-01",9,9,9,9,9]]}}}"#.utf8)
        let client = APIClient(clientID: UUID().uuidString.lowercased())
        let live = NativeFeed(workspace: workspace) { request in
            XCTAssertEqual(request.url?.host, "web.ifzq.gtimg.cn")
            return bytes
        }

        await client.useWorkspace(workspace, feed: live)
        let result = try await client.request(path)
        XCTAssertEqual(result["rows"]?.arrayValue?.count, 2)
        XCTAssertEqual(result["stale"], .bool(false))
        XCTAssertEqual(result["qc_violations"]?.arrayValue?.count, 1)
        let offline = NativeFeed(workspace: workspace) { _ in throw URLError(.cannotConnectToHost) }
        await client.useWorkspace(workspace, feed: offline)
        let cached = try await client.request(path.replacingOccurrences(of: "day&", with: "week&"))
        XCTAssertEqual(cached["stale"], .bool(true))
        XCTAssertEqual(cached["rows"]?.arrayValue?.count, 1)
        XCTAssertEqual(cached["rows"]?.arrayValue?.first?["volume"], .number(1100))
        XCTAssertEqual(cached["rows"]?.arrayValue?.first?["close"], .number(12))
    }

    func testModelConnectionsAcrossWindows() async throws {
        try await NativeHTTP.$testProtocol.withValue(ModelResponses.self) { try await exerciseModels() }
    }

    private func exerciseModels() async throws {
        let (local, old, home) = try await clients()
        let path = "/api/model-settings"
        let server = "https://models.invalid"
        func compareRuntime() async throws {
            let runtime = try await local.request("/api/agent/runtime")
            let expected = try await old.request("/api/agent/runtime")
            XCTAssertTrue(runtime == expected,"助手运行配置不一致")
            XCTAssertNil(runtime["route"]?["api_key"])
        }
        try await compareRuntime()
        let original = try await old.request(path)
        let fresh = try await local.request(path)
        XCTAssertEqual(fresh, original)
        let key = UUID().uuidString
        var input: [String: JSONValue] = ["provider": .text("custom"), "base_url": .text(server + "/"),
                                          "label": .text("本地接口"), "model": .text("A"), "api_key": .text(key)]
        let saved = try await local.request(path, method: "PUT", body: .object(input))
        let read = try await old.request(path)
        XCTAssertEqual(saved, read)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(saved), as: UTF8.self).contains(key))
        try await compareRuntime()
        let perms = try FileManager.default.attributesOfItem(atPath: home.appendingPathComponent("model-settings.json").path)
        XCTAssertEqual(perms[.posixPermissions] as? Int, 0o600)
        input.removeValue(forKey: "api_key")
        let list = try await local.request(path + "/models", method: "POST", body: .object(input))
        XCTAssertEqual(list["models"], .array([.text("A"), .text("B")]))
        try await checkCompletion(local, home: home)
        input["base_url"] = .text(server + "/changed")
        let changed = try await local.request(path, method: "PUT", body: .object(input))
        XCTAssertEqual(changed["providers"]?.arrayValue?.first { $0["id"] == .text("custom") }?["has_key"], .bool(false))
        input["base_url"] = .text(server)
        input["provider"] = .text("ollama")
        let other = try await old.request(path, method: "PUT", body: .object(input))
        let updated = try await local.request(path)
        XCTAssertEqual(other, updated)
        let tags = try await local.request(path + "/models", method: "POST", body: .object(input))
        XCTAssertEqual(tags["models"], .array([.text("local")]))
        let active = try await local.request(path + "/active/custom", method: "PUT", body: .object([:]))
        let reloaded = try await old.request(path)
        XCTAssertEqual(active, reloaded)
        for url in ["https://name:pw@host/", "file:///test", "http://localhost:0", "https://host/api/chat", "https://host?x"] {
            XCTAssertThrowsError(try NativeModels.endpoint(url))
        }
    }

    private func checkCompletion(_ client: APIClient, home: URL) async throws {
        let active = try await client.researchRoute()
        let config = try XCTUnwrap(active)
        let bundle = home.appendingPathComponent("reports.json")
        let reports = NativeReports(bundle: bundle, cache: home.appendingPathComponent("chat-cache.json")) { throw APIError.offline }
        let report = try await reports.search(query: "", institution: "", limit: 1, offset: 0)
        let id = try XCTUnwrap(report["items"]?.arrayValue?.first?["id"]?.stringValue)
        let ref = "[[report:\(id)]]"
        let links = try await reports.answer("/研报 " + ref)?.text
        XCTAssertTrue(links?.contains("](<https://") == true)
        let frame = JSONValue.object(["instructions":.text("测试"),"content":.text("请核对 "+ref)])
        let database = await client.workspace
        let workspace = try XCTUnwrap(database)
        await client.useWorkspace(workspace, reports: reports, feed: NativeFeed(workspace: workspace) { _ in
            XCTFail("仅查引用不应请求行情")
            throw APIError.offline
        })
        var reply = ""
        let records = try await client.research("请核对 " + ref, symbols: [], history: [], effort: "medium") { reply += $0 }
        let doc = try XCTUnwrap(report["items"]?.arrayValue?.first)
        var citation = try XCTUnwrap(doc.objectValue).filter { ["id","title","institution","url","published"].contains($0.key) }
        citation["channel"] = .text("report")
        citation["provider"] = .text("research-index")
        citation["status"] = .text("available")
        XCTAssertEqual(records,[.object(citation)])
        XCTAssertEqual(reply, "依据索引" + (links ?? ""))
        for (provider, expected) in [("custom","依据索引"), ("ollama","本地"), ("openai","回复")] {
            var profile = config.profile
            profile.provider = provider
            var output = ""
            try await profile.stream(frame, effort: "medium") { output += $0 }
            XCTAssertEqual(output, expected)
        }
        var interrupted = config.profile
        interrupted.model = "broken"
        do {
            try await interrupted.stream(frame, effort: "medium") { _ in }
            XCTFail("Missing stream terminator")
        } catch APIError.invalidResponse {}
        interrupted.provider = "ollama"
        interrupted.model = "truncated"
        do {
            try await interrupted.stream(frame, effort:"medium") { _ in }
            XCTFail("达到输出上限不能标记为完成")
        } catch APIError.invalidResponse {}
    }

    func testLedgerHistoryAndStableSort() async throws {
        let (client, old, _) = try await clients()
        let store = PaperStore(apiProvider: { client })
        let account = "cycle"
        try await store.submitFund(amountCents: 300_000, currency: "CNY", account: account)
        for i in 0..<32 {
            try await store.submitFill(symbol: "sh600000", side: i.isMultiple(of: 2) ? "buy" : "sell",
                                       quantity: 10, price: i.isMultiple(of: 2) ? "7.80" : "8.1", feeCents: 5,
                                       note: "模拟周期", account: account, requestID: UUID())
        }
        let top = try await client.request("/api/paper/fills?order=price&direction=desc", account: account)
        XCTAssertEqual(top["next"], .number(30))
        let through = try XCTUnwrap(top["through"]?.intValue)
        try await store.submitFill(symbol: "sh600000", side: "buy", quantity: 1, price: "99.99", feeCents: 0, note: "",
                                   account: account, requestID: UUID())
        for path in ["fills","fills/\(through)", "fills?side=buy&currency=CNY&symbol=600000&last=\(through)",
                     "fills?order=price&direction=desc&through=\(through)&offset=30",
                     "closures?currency=CNY&symbol=600000&order=profit&direction=desc", "wallet?before=1",
                     "transfers?currency=CNY&order=kind&direction=asc"] {
            let uri = "/api/paper/" + path
            let expected = try await old.request(uri, account: account)
            let actual = try await client.request(uri, account: account)
            XCTAssertEqual(actual, expected, path)
            if path.hasPrefix("closures") { XCTAssertEqual(actual["closures"]?.arrayValue?.count, 16) }
            if path.hasSuffix("offset=30") { XCTAssertEqual(actual["fills"]?.arrayValue?.count, 2) }
        }
        do {
            _ = try await client.request("/api/paper/fills?order=bad&direction=desc", account: account)
            XCTFail("Sort column must be whitelisted")
        } catch APIError.http(status: 422, detail: _) {}
    }

    func testReferencedFillUsesOnlyLiveTicksAndReplaysOnce() async throws {
        let (client, old, home) = try await clients()
        let workspace = NativeWorkspace(database: home.appendingPathComponent("tracking.sqlite3"))
        let bytes = try Data(contentsOf: home.appendingPathComponent("quote.bin"))
        let feed = NativeFeed(workspace: workspace) { _ in bytes }
        await client.useWorkspace(workspace, feed: feed)
        let account = "native-quote", path = "/api/paper/fills"
        let store = PaperStore(apiProvider: { client })
        try await store.submitFund(amountCents: 100_000, currency: "CNY", account: account)
        let batch = try await feed.quotes(["sh600519"])
        let quote = try XCTUnwrap(batch.first)
        var fields: [String: JSONValue] = ["request_id": .text(UUID().uuidString.lowercased()), "symbol": .text(quote.symbol),
                                           "quantity": .number(10), "price": .text("12.35"), "side": .text("buy"),
                                           "quote_as_of": .text(quote.asOf)]
        do {
            _ = try await client.request(path, method: "POST", body: .object(fields), account: account)
            XCTFail("Changed price accepted")
        } catch APIError.http(status: 409, detail: _) {}
        fields["price"] = .text("12.34")
        let first = try await client.request(path, method: "POST", body: .object(fields), account: account)
        await feed.retain([])
        let second = try await client.request(path, method: "POST", body: .object(fields), account: account)
        XCTAssertEqual(first, second)
        let legacy = try await old.request("/api/paper", account: account)
        XCTAssertEqual(first, legacy)
        XCTAssertEqual(legacy["fills"]?.arrayValue?.first?["quote_as_of"], .text(quote.asOf))
        fields["request_id"] = .text(UUID().uuidString.lowercased())
        do {
            _ = try await client.request(path, method: "POST", body: .object(fields), account: account)
            XCTFail("Offline cache used for execution")
        } catch APIError.http(status: 409, detail: _) {}
    }

    func testPublicTencentFeed() async throws {
        guard ProcessInfo.processInfo.environment["FIREWATCH_TENCENT_LIVE"] == "1" else {
            throw XCTSkip("联网行情测试仅在明确启用时运行")
        }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try WorkspaceDatabase.prepare(in: home)
        let workspace = NativeWorkspace(database: home.appendingPathComponent("tracking.sqlite3"))
        let feed = NativeFeed(workspace: workspace)
        let quotes = try await feed.quotes(["sh600519", "0700.HK", "AAPL"])
        for symbol in ["sh600519", "0700.HK", "AAPL"] {
            let quote = try XCTUnwrap(quotes.first { $0.symbol == symbol }, symbol)
            XCTAssertGreaterThan(try XCTUnwrap(quote.price), 0)
            XCTAssertFalse(quote.asOf.isEmpty)
        }
        let query = try XCTUnwrap(NativeSeries("/api/market/series?symbol=sh600519&period=day&adjustment=qfq"))
        let bars = try await feed.series(query)
        XCTAssertEqual(bars["adjustment"], .text("qfq"))
        XCTAssertGreaterThan(bars["rows"]?.arrayValue?.count ?? 0, 20)
    }

    func testLocalBreakoutsAndCoverage() async throws {
        let (local, old, _) = try await clients()
        for direction in ["volume_breakout", "volume_fall"] {
            let path = "/api/research/backtest?symbol=DEMO&condition=" + direction + "&end=2026-02-09"
            let expected = try await old.request(path)
            let actual = try await local.request(path)
            try APIIntegrationTests.compare(actual, expected)
            XCTAssertEqual(actual["events"]?.arrayValue?.count, 1)
            XCTAssertEqual(actual["holes"]?.arrayValue?.count, 1)
        }
    }

    func testArchivedPerformanceWithWalkForwardAndTruncation() async throws {
        let (_, _, home) = try await clients()
        let input = try Data(contentsOf: home.appendingPathComponent("input.gz"))
        let saved = try Data(contentsOf: home.appendingPathComponent("result.gz"))
        let report = try NativePerformance.detail(input: input, archived: saved)
        let expected = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: home.appendingPathComponent("performance.json")))
        try APIIntegrationTests.compare(report, expected)
        XCTAssertThrowsError(try NativePerformance.detail(input: input, archived: saved.dropLast(1)))
        XCTAssertThrowsError(try NativePerformance.detail(input: input + Data([0]), archived: saved))
    }

    func testRiskWithoutOptionalProvider() async throws {
        let body = JSONValue.object(["returns": .array([0.02, -0.01, 0.06, 0, -0.01, 0.03].map(JSONValue.number)),
                                     "risk_free": .number(0.0001)])
        let risk = try NativePerformance.risk(body, quick: false)
        XCTAssertEqual(try XCTUnwrap(risk["sharpe"]?.doubleValue), 0.544071073788465, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(risk["expected_shortfall"]?.doubleValue), 0.056489716716331476, accuracy: 1e-12)
        let check = try NativePerformance.risk(body, quick: true)
        XCTAssertEqual(try XCTUnwrap(check["t_stat"]?.doubleValue), 1.3416407864998736, accuracy: 1e-12)
        XCTAssertEqual(check["verdict"], .text("promising but unproven"))
        for values in [[0.1], [0, 0], [-1.0, 0.1]] {
            XCTAssertThrowsError(try NativePerformance.risk(.object(["returns": .array(values.map(JSONValue.number))]), quick: false))
        }
    }

    func testNativeRiskAndQuickCheck() async throws {
        let (local, old, _) = try await clients()
        let cases = [[0.02, -0.01, 0.06, 0, -0.01, 0.03], [-0.5, -0.01, -0.01], [0.001, 0.002, 0.003]]
        for (index, values) in cases.enumerated() {
            let input = JSONValue.object(["returns": .array(values.map(JSONValue.number)), "risk_free": .number(0.0001),
                                          "confidence": .number([0.95, 0.999, 0.25][index]), "periods_per_year": .number(252)])
            for path in ["/api/research/quant/qtmath-risk", "/api/research/quant/qtmath-check"] {
                let expected = try await old.request(path, method: "POST", body: input, account: "research")
                let actual = try await local.request(path, method: "POST", body: input, account: "research")
                try APIIntegrationTests.compare(actual, expected)
            }
        }
    }

    func testStrategyPublishingAcrossWindowsAndRejectsStaleWrites() async throws {
        let (local, old, _) = try await clients()
        let path = "/api/research/portfolio-backtests/definitions"
        let account = "publish"
        let spec = JSONValue.object(["strategy": .object(["template": .text("ma_cross")]),
            "rules": .object(["reserve_pct": .number(50), "stock_exposure_pct": .number(12.35)]),
            "plan": .object(["criteria": .object(["min_bullish": .number(2)])])])
        var fields: [String: JSONValue] = ["id": .text(UUID().uuidString.lowercased()), "name": .text("交叉"),
                                          "base_revision": .number(0), "spec": spec]
        let original = try await old.request(path, method: "POST", body: .object(fields), account: account)
        let retry = try await local.request(path, method: "POST", body: .object(fields), account: account)
        XCTAssertEqual(retry, original)
        fields["base_revision"] = .number(1)
        fields["name"] = .text("第二版")
        let second = try await local.request(path, method: "POST", body: .object(fields), account: account)
        let read = try await old.request(path, account: account)
        XCTAssertEqual(second["revision"], .number(2))
        XCTAssertEqual(read["versions"]?.arrayValue?.first, second)
        fields["name"] = .text("其他写入")
        do {
            _ = try await local.request(path, method: "POST", body: .object(fields), account: account)
            XCTFail("Overwrote a newer version")
        } catch APIError.http(status: 409, detail: _) {}
        XCTAssertThrowsError(try NativeStrategy.spec(.object(["rules": .object(["sell_bps": .number(9999)])])))
        XCTAssertThrowsError(try NativeStrategy.spec(.object(["rules": .object(["gross_exposure_pct": .number(10.123)])])))
        XCTAssertThrowsError(try NativeStrategy.plan(.object(["depth": .text("light"), "criteria": .object(["min_bullish": .number(1)])])))
    }

    func testSchedulesAndTaskCreation() async throws {
        XCTAssertTrue(try NativeSchedule.hasCalendar(for: Date("2026-02-01T10:00:00+08:00", strategy: .iso8601)))
        XCTAssertFalse(try NativeSchedule.hasCalendar(for: Date("2099-12-25T10:00:00+08:00", strategy: .iso8601)))
        let (local, old, home) = try await clients()
        let account = "schedules"
        let path = "/api/tracking/tasks"
        let task: JSONValue = .object(["request_id": .text(UUID().uuidString.lowercased()), "question": .text("/选股 复核"),
            "symbols": .array([.text("600519")]), "time": .text("16:20"), "frequency": .text("weekdays"),
            "trading_date": .text("2025-10-15"), "plan": .object(["depth": .text("light")]), "skill_version": .text("1.0")])
        let created = try await local.request(path, method: "POST", body: task, account: account)
        let retried = try await old.request(path, method: "POST", body: task, account: account)
        XCTAssertEqual(created, retried)
        XCTAssertEqual(created["question"], .text("复核"))
        XCTAssertEqual(created["sources"]?["intraday"], .bool(false))
        let station = "/api/station/schedule"
        let schedule: JSONValue = .object(["enabled": .bool(false), "pre": .text("08:45"), "post": .text("16:21"),
                                            "watch": .array([.text("600519"), .text("sh600519")])])
        let saved = try await local.request(station, method: "PUT", body: schedule, account: account)
        let read = try await old.request(station, account: account)
        XCTAssertEqual(read, saved)
        let change:JSONValue = .object(["watch":.array([.text("600017"),.text("sh600017")]),"daily":.bool(false)])
        _ = try await local.request(station+"/scope",method:"PUT",body:change,account:account)
        let scope = try await old.request(station,account:account)
        XCTAssertEqual(scope["scope"]?["watch"],.array([.text("sh600017")]))
        XCTAssertEqual(scope["scope"]?["daily"],.bool(false))
        XCTAssertEqual(scope["times"],saved["times"])
        XCTAssertEqual(scope["scope"]?["boards"],saved["scope"]?["boards"])
        _ = try await old.request(station+"/scope",method:"PUT",body:schedule,account:account)
        let restored = try await local.request(station,account:account)
        XCTAssertEqual(restored,saved)
        let folder = home.appendingPathComponent("isolated-tasks")
        try WorkspaceDatabase.prepare(in: folder)
        await local.useWorkspace(NativeWorkspace(database: folder.appendingPathComponent("tracking.sqlite3")))
        let isolated = try await local.request(path, method: "POST", body: task, account: account)
        let id = try XCTUnwrap(isolated["id"]?.stringValue)
        let runs = path + "/" + id + "/runs"
        let queued = try await local.request(runs, method: "POST", body: .object([:]), account: account)
        XCTAssertEqual(queued["last_run"]?["status"], .text("queued"))
        do {
            _ = try await local.request(runs, method: "POST", body: .object([:]), account: account)
            XCTFail("Repeated dispatch")
        } catch APIError.http(status: 409, detail: _) {}
    }

    func testSkillImportAndPermissions() async throws {
        let (local, old, _) = try await clients()
        let path = "/api/agent/skills"
        let original = try await old.request(path)
        let fresh = try await local.request(path)
        XCTAssertEqual(original, fresh)
        let doc = "---\nname: market-review\ndescription: >\n  每日\n  复盘\nlicense: MIT\n---\n复核昨日数据。"
        let item = try await local.request(path, method: "POST", body: .object(["text": .text(doc)]))
        XCTAssertEqual(item["enabled"], .bool(false))
        let detail = path + "/community-market-review"
        let read = try await old.request(detail)
        XCTAssertEqual(read, item)
        let enabled = try await local.request(detail, method: "PUT", body: .object(["enabled": .bool(true)]))
        let current = try await old.request(detail)
        XCTAssertEqual(enabled, current)
        let catalog = try await local.request("/api/research-catalog")
        let published = try await old.request("/api/research-catalog")
        XCTAssertEqual(catalog, published)
        _ = try await local.request(detail, method: "DELETE")
        let removed = try await old.request(path)
        XCTAssertEqual(removed, original)
        for bad in ["name: ../bad\ndescription: info", "name: okay\ndescription: &x info\ncopy: *x", "name: okay\ndescription: 123"] {
            do {
                _ = try await local.request(path, method: "POST", body: .object(["text": .text("---\n" + bad + "\n---\n正文")]))
                XCTFail("Accepted invalid YAML")
            } catch APIError.http(status: 422, detail: _) {}
        }
        let imported = try await old.request(path, method: "POST", body: .object(["text": .text(doc)]))
        XCTAssertEqual(imported, item)
        _ = try await local.request(detail, method: "DELETE")
    }
}
