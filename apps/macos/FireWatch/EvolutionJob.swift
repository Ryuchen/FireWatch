import Foundation

struct EvolutionJob: Sendable {
    static let success = ["alpha_confirmed","none"]
    static let failures = ["insufficient_trades","signal_negative","overfit_oos_decay","drawdown_excess",
                           "robustness_fragile","cost_sensitive","shadow_decay","data_or_engine_error"]
    typealias Row = NativeEvolution.Row
    typealias Receipt = NativeAgentTools.Receipt
    let workspace: NativeWorkspace
    let client: String
    let token: String?
    let account, id: String
    let feed: NativeFeed?
    let model: JSONValue
    let tools: NativeAgentTools

    struct Candidate: Sendable {
        let id, run, status: String
        let proposal, spec, critic: JSONValue
        let result: EvolutionEvaluation?
    }

    struct Batch: Sendable {
        let generation: Int
        let model: JSONValue
        let regime: JSONValue
        var traces = [(String,String,Receipt)]()
        var candidates = [Candidate]()
        var review = ""
    }

    enum Change: Sendable {
        case start, pause, input, stage(String,String), failure(String,String,JSONValue), commit(String,Batch)
        case paper(JSONValue,JSONValue,Receipt)
    }

    func change(_ update:Change) throws -> JSONValue {
        try workspace.execute(.evolution(.job(id,update)),method:"POST",body:nil,account:account,client:client,token:token)
    }

    func detail() throws -> JSONValue {
        try workspace.execute(.evolution(.detail(id)),method:"GET",body:nil,account:account,client:client,token:token)
    }

    static func paperPnL(_ snapshot: JSONValue) -> JSONValue? {
        guard let summary = snapshot["summary"], (summary["complete_days"]?.intValue ?? 0) >= 3,
              let pnl = summary["pnl"], pnl.doubleValue?.isFinite == true else { return nil }
        return pnl
    }
}

extension EvolutionJob.Change {
    func apply(_ id:String, db:WorkspaceDatabase, workspace:NativeWorkspace, scope:[String], owner:String?) throws -> JSONValue {
        let whereID = " WHERE client=? AND account=? AND id=?"
        let keys = scope+[id]
        guard let row = try db.rows("SELECT status,stage,updated_at,completed_generations,champion_id,config,dataset IS NOT NULL AS imported FROM evolution_campaigns"+whereID,keys).first,
              let done = row["completed_generations"]?.intValue else { throw NativeEvolution.missing }
        let config = try NativeWorkspace.decode(row["config"])
        let now = Date(), stamp = now.ISO8601Format(.iso8601.time(includingFractionalSeconds:true))
        let update = "UPDATE evolution_campaigns SET "
        let running = row["status"] == .text("running")
        func check(_ lease:String) throws {
            try Task.checkCancellation()
            guard running, row["updated_at"] == .text(lease) else { throw CancellationError() }
        }
        func json(_ value:JSONValue) throws -> String { try NativeAgentTools.text(value) }
        func uuid() -> String { UUID().uuidString.lowercased() }
        func trace(_ receipt:NativeAgentTools.Receipt, _ model:JSONValue, _ gen:Int, _ hypothesis:String, _ run:String) throws {
            let count = receipt.steps.count
            try db.rows("""
                INSERT INTO evolution_agent_traces(id,campaign,client,account,role,generation,hypothesis,run_id,status,model,steps,tool_calls,trace,final,created_at)
                VALUES(?,?,?,?,?,?,NULLIF(?,''),NULLIF(?,''),'done',?,?,?,?,?,?)
                """,[uuid(),id]+scope+[receipt.role,String(gen),hypothesis,run,json(model),String(count),String(receipt.steps.filter { $0["kind"] == .text("tool") }.count),
                                      json(.array(receipt.steps)),json(receipt.final),stamp])
        }
        func memory(_ hypothesis:String,_ tag:String,_ pattern:String,_ positive:Bool,_ evidence:JSONValue,
                    _ count:Int,_ final:JSONValue) throws {
            guard let summary = final["summary"]?.stringValue, let lesson = final["lesson"]?.stringValue,
                  let direction = final["suggested_next_direction"]?.stringValue else { throw APIError.invalidResponse }
            let note = "\(lesson.prefix(180))｜下一步：\(direction.prefix(140))"
            let expiry = now.addingTimeInterval(30*86400).ISO8601Format(PortfolioHistory.stampFormat)
            let confidence = tag == "live_paper" ? 0.7 : Double(4+min(5,count))/10
            let mode = final["failure_mode"]?.stringValue ?? (positive ? "none" : "shadow_decay")
            try db.rows("""
                INSERT INTO evolution_memories(id,campaign,hypothesis,client,account,regime_tag,pattern_key,outcome,failure_mode,summary,note,evidence,confidence,sample_count,created_at,expires_at)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """,[uuid(),id,hypothesis]+scope+[tag,pattern,positive ? "success":"failure",mode,String(summary.prefix(300)),note,
                                             json(evidence),String(confidence),String(max(1,count)),stamp,expiry])
        }
        switch self {
        case .start:
            guard !running, ["ready","failed","paused"].contains(row["status"]?.stringValue ?? ""),
                  let limit = config["max_generations"]?.intValue, (1...10).contains(limit), done >= 0, done < limit else {
                throw APIError.http(status:409,detail:"计划已在执行或已结束。中断的计划请先暂停再继续。")
            }
            guard try db.rows("SELECT 1 FROM evolution_hypotheses WHERE client=? AND account=? AND campaign=? AND generation>? LIMIT 1",
                              keys+[String(done)]).isEmpty else {
                throw APIError.http(status:409,detail:"旧版留下未完成的候选，请在原版恢复后再继续，已保留历史。")
            }
            try db.rows(update+"status='running',stage='cio',error=NULL,finished_at=NULL,updated_at=?"+whereID,[stamp]+keys)
            return .text(stamp)
        case .pause:
            if running || row["status"] == .text("pause_requested") {
                try db.rows(update+"status='paused',stage='paused',updated_at=?"+whereID,[stamp]+keys)
            }
        case .input:
            let data:JSONValue
            if row["imported"] == .number(1) {
                let blob = try db.binaryPair("SELECT dataset,dataset FROM evolution_campaigns"+whereID,keys).0
                data = try JSONDecoder().decode(JSONValue.self,from:NativePerformance.unpack(blob))
            } else { data = .null }
            let experience = try db.rows("""
                SELECT pattern_key,outcome,failure_mode,summary,note FROM evolution_memories
                WHERE client=? AND account=? AND julianday(expires_at)>julianday('now') ORDER BY created_at DESC LIMIT 8
                """,scope)
            return .object(["dataset":data,"experience":.array(experience.map(JSONValue.object))])
        case .stage(let lease,let name):
            try check(lease)
            try db.rows(update+"stage=?"+whereID,[name]+keys)
        case .failure(let lease,let message,let model):
            guard running, row["updated_at"] == .text(lease) else { return .null }
            let stage = row["stage"]?.stringValue ?? "cio"
            try db.rows("""
                INSERT INTO evolution_agent_traces(id,campaign,client,account,role,generation,status,model,steps,tool_calls,trace,error,created_at)
                VALUES(?,?,?,?,?,?,'error',?,0,0,'[]',?,?)
                """,[uuid(),id]+scope+[stage == "validation" ? "validator":stage,String(done+1),json(model),String(message.prefix(300)),stamp])
            try db.rows(update+"status='failed',stage='ai_error',error=?,updated_at=?,finished_at=?"+whereID,[String(message.prefix(300)),stamp,stamp]+keys)
        case .paper(let snapshot,let model,let receipt):
            guard let key = snapshot["paper_strategy_id"]?.stringValue, let hid = snapshot["hypothesis_id"]?.stringValue,
                  let day = snapshot["as_of"]?.stringValue, let pnl = EvolutionJob.paperPnL(snapshot)?.doubleValue else {
                throw APIError.invalidResponse
            }
            let pattern = "paper:\(key):\(day)"
            guard try db.rows("SELECT 1 FROM evolution_memories WHERE client=? AND account=? AND pattern_key=?",scope+[pattern]).isEmpty else { return .number(0) }
            let live = try NativeEvolution.detail(id).execute(db,workspace:workspace,scope:scope,owner:owner,body:nil)
            guard live["live_paper"]?[key] == snapshot else { throw PortfolioSimulation.conflict }
            guard let run = live["runs"]?.arrayValue?.first(where: { $0["paper_strategy_id"] == .text(key) }),
                  let runID = run["id"]?.stringValue else { throw PortfolioSimulation.conflict }
            var evidence = snapshot.objectValue ?? [:]
            evidence["backtest_run_id"] = run["backtest_run_id"]
            try memory(hid,"live_paper",pattern,pnl >= 0,.object(evidence),snapshot["summary"]?["closed"]?.intValue ?? 0,receipt.final)
            try trace(receipt,model,done,hid,runID)
            return .number(1)
        case .commit(let lease,let batch):
            try check(lease)
            let gen = batch.generation
            guard gen == done+1, let limit = config["max_generations"]?.intValue, gen <= limit,
                  batch.candidates.count == config["per_generation"]?.intValue else { throw PortfolioSimulation.conflict }
            let parent = row["champion_id"]?.stringValue ?? ""
            for (i,item) in batch.candidates.enumerated() {
                let template = item.spec["strategy"]?["template"]?.stringValue ?? "breakout"
                guard let thesis = item.proposal["thesis"]?.stringValue, let refute = item.proposal["falsification"]?.stringValue,
                      let fp = try PortfolioHistory.digest(PortfolioHistory.encoded(item.spec)).stringValue else { throw APIError.invalidResponse }
                var info = batch.model.objectValue ?? [:]
                let calls = batch.traces.first { $0.0 == item.id && $0.2.role == "alpha" }?.2.steps.count ?? 0
                info["react_steps"] = .number(Double(calls))
                let fields = try [String(gen),parent,String(i+1),template,json(item.spec),thesis,refute,json(.object(info)),json(batch.regime),json(item.critic),item.status,fp,stamp]
                try db.rows("""
                    INSERT INTO evolution_hypotheses(id,campaign,client,account,generation,parent_id,seq,template,spec,thesis,falsification,generator,model,regime,critic,status,fingerprint,created_at)
                    VALUES(?,?,?,?,?,NULLIF(?,''),?,?,?,?,?,'react_ai',?,?,?,?,?,?)
                    """,[item.id,id]+scope+fields)
                guard let result = item.result else { continue }
                _ = try result.archive.execute(db,scope:scope,candidateID:result.definition)
                try db.rows("""
                    INSERT INTO evolution_runs(id,campaign,hypothesis,client,account,kind,backtest_run,definition_id,definition_revision,definition_name,metrics,gate,status,created_at)
                    VALUES(?,?,?,?,?,'backtest',?,?,1,?,?,?,?,?)
                    """,[item.run,id,item.id]+scope+[result.key,result.definition,result.name,json(result.metrics),json(result.gate),item.status,stamp])
                guard let receipt = batch.traces.first(where: { $0.0 == item.id && $0.2.role == "attribution" }) else { throw APIError.invalidResponse }
                let pattern = template+":"+(item.spec["variant"]?.stringValue ?? "top")
                let evidence = JSONValue.object(["backtest_run_id":.text(result.key),"gate":result.gate,"benchmark_oos_pct":result.metrics["benchmark_oos_pct"] ?? .null])
                try memory(item.id,batch.regime["tag"]?.stringValue ?? "unknown",pattern,item.status == "gate_passed",evidence,
                           result.metrics["oos"]?["stats"]?["sells"]?.intValue ?? 0,receipt.2.final)
            }
            for (hyp,run,receipt) in batch.traces { try trace(receipt,batch.model,gen,hyp,run) }
            let winner = try db.rows("""
                SELECT r.hypothesis FROM evolution_runs r JOIN evolution_hypotheses h ON r.hypothesis=h.id AND r.campaign=h.campaign
                WHERE r.client=? AND r.account=? AND r.campaign=? AND h.status='gate_passed' AND json_extract(r.gate,'$.passed')=1
                ORDER BY json_extract(r.gate,'$.score') DESC,r.rowid LIMIT 1
                """,keys).first?["hypothesis"]?.stringValue ?? ""
            let finished = gen == limit
            try db.rows(update+"completed_generations=?,champion_id=NULLIF(?,''),stage=?,status=?,updated_at=?,finished_at=NULLIF(?,'')"+whereID,
                        [String(gen),winner,finished ? "done":"cio",finished ? "completed":"running",stamp,finished ? stamp:""]+keys)
            if !winner.isEmpty, config["auto_deploy"] == .bool(true) {
                _ = try NativeEvolution.promote(id).execute(db,workspace:workspace,scope:scope,owner:owner,body:.object(["hypothesis_id":.text(winner)]))
            }
            let summary = "已完成 \(gen) 代，" + (winner.isEmpty ? "暂无通过全部门控的候选。" : "已选出通过门控的冠军。") + batch.review
            try db.rows(update+"summary=?,updated_at=?"+whereID,[summary,stamp]+keys)
            try Task.checkCancellation()
            return .text(stamp)
        }
        return .null
    }
}


extension EvolutionJob {
    private func effort(_ role:String,_ detail:JSONValue) -> String? {
        detail["roles"]?.arrayValue?.first { $0["id"] == .text(role) }?["reasoning_effort"]?.stringValue
    }

    func run(lease:String) async throws -> JSONValue {
        var active = lease
        do {
            var data = try detail()
            guard let camp = data["campaign"], let config = camp["config"], let amount = camp["capital"]?.intValue,
                  let maximum = config["max_generations"]?.intValue, (1...10).contains(maximum),
                  let done = camp["completed_generations"]?.intValue, done >= 0, done < maximum,
                  let size = config["per_generation"]?.intValue, (1...4).contains(size) else { throw APIError.invalidResponse }
            let input = try change(.input)
            let dataset = input["dataset"] == .null ? nil : input["dataset"]
            var body:Row = ["capital":.text(String(amount))]
            for key in ["start","end","symbols"] { body[key] = camp[key] }
            body["dataset"] = dataset
            let header = try workspace.execute(.portfolio(.prepare(.object(body))),method:"GET",body:nil,account:account,client:client,token:token)
            let market = try await PortfolioHistory.load(header,dataset:dataset,workspace:workspace,feed:feed)
            let regime = EvolutionEvaluation.regime(market)
            let catalog = try NativeWorkspace.resource("StrategyCatalog")
            for generation in (done+1)...maximum {
                var batch = Batch(generation:generation,model:model,regime:regime)
                let hypotheses = data["hypotheses"]?.arrayValue ?? []
                var known = hypotheses.compactMap { $0["spec"] }
                let memories = generation == done+1 ? input["experience"] : data["memories"]
                let progress = JSONValue.object(["generation":.number(Double(generation)),"goal":camp["goal"] ?? .null,
                                                 "champion":data["campaign"]?["champion_id"] ?? .null])
                let prior = JSONValue.array(hypotheses.suffix(8).map {
                    .object(["spec":$0["spec"] ?? .null,"status":$0["status"] ?? .null,"gate":$0["run"]?["gate"] ?? .null])
                })
                func ask(_ role:String,_ task:JSONValue,_ values:Row,_ required:[String],_ fields:[String],
                         _ instruction:String,_ hypothesis:String = "",_ run:String = "") async throws -> JSONValue {
                    _ = try change(.stage(active,role == "validator" ? "validation":role))
                    let receipt = try await tools.invoke(role,task:task,tools:values,required:required,fields:fields,
                                                         effort:effort(role,data),instruction:instruction)
                    batch.traces.append((hypothesis,run,receipt))
                    return receipt.final
                }
                let plan = try await ask("cio",progress,["get_market_regime":regime,"get_campaign_progress":prior,
                    "get_failure_distribution":memories ?? .array([]),"get_template_catalog":catalog["templates"] ?? .null],
                    ["get_market_regime","get_campaign_progress"],["focus_brief"],"根据历史得失制定本代研究重点和风险约束。")
                for index in 1...size {
                    let hid = UUID().uuidString.lowercased(), rid = UUID().uuidString.lowercased()
                    let task = JSONValue.object(["brief":plan,"defaults":catalog["defaults"] ?? .null,
                                                "sequence":.number(Double(index)),"tested":.array(Array(known.suffix(8)))])
                    let proposal = try await ask("alpha",task,["get_market_regime":regime,"get_experience_memories":memories ?? .array([]),
                        "get_prior_hypotheses":prior,"get_template_parameters":catalog["templates"] ?? .null],
                        ["get_template_parameters","validate_candidate_spec"],["thesis","falsification"],
                        "提出可证伪的新假设。提交时引用本轮 validate_candidate_spec 通过的 candidate_id。",hid)
                    let spec = try NativeStrategy.spec(proposal["spec"])
                    let duplicate = known.contains(spec)
                    known.append(spec)
                    let review = try await ask("critic",proposal,["inspect_candidate_rules":spec,
                        "check_duplicate_in_campaign":.bool(duplicate),"get_similar_experience":memories ?? .array([])],
                        ["inspect_candidate_rules","check_duplicate_in_campaign"],["verdict"],
                        "独立审查过拟合和成本。verdict 仅 pass 或 reject，reasons 为非空字符串数组，risks 为风险数组。",hid)
                    guard let verdict = review["verdict"]?.stringValue, ["pass","reject"].contains(verdict),
                          let reasons = review["reasons"]?.arrayValue, !reasons.isEmpty,
                          reasons.allSatisfy({ $0.stringValue?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty == false }) else {
                        throw APIError.invalidResponse
                    }
                    var vetoes = verdict == "reject" ? reasons : []
                    if duplicate { vetoes.append(.text("与本计划已测参数重复")) }
                    let critic = JSONValue.object(["verdict":.text(vetoes.isEmpty ? "pass":"reject"),"ai_verdict":.text(verdict),
                        "mode":.text("react_ai"),"reasons":.array(reasons),"risks":review["risks"] ?? .array([]),"veto_reasons":.array(vetoes)])
                    if !vetoes.isEmpty {
                        batch.candidates.append(Candidate(id:hid,run:"",status:"critic_rejected",proposal:proposal,spec:spec,critic:critic,result:nil))
                        continue
                    }
                    _ = try change(.stage(active,"validation"))
                    let result = try EvolutionEvaluation(market,spec:spec,config:config,label:"进化 \(id.prefix(8)) · G\(generation)-\(index)")
                    let facts = result.metrics, gate = result.gate, passed = gate["passed"] == .bool(true)
                    let validation:Row = ["run_portfolio_backtest":facts["oos"] ?? .null,"run_robustness_and_cost":facts["robust"] ?? .null,
                        "get_stress_and_shadow":.object(["stress":facts["stress"] ?? .null,"shadow":facts["shadow"] ?? .null]),"evaluate_hard_gate":gate]
                    _ = try await ask("validator",proposal,validation,validation.keys.sorted(),["summary"],"逐项核验测试结果，不得覆盖硬门控。",hid,rid)
                    let modes = passed ? Self.success : Self.failures
                    let breakdown = JSONValue.object(["metrics":facts,"gate":gate])
                    let attribution = try await ask("attribution",proposal,["get_validation_breakdown":breakdown,
                        "get_similar_experience":memories ?? .array([])],["get_validation_breakdown"],
                        ["failure_mode","summary","lesson","suggested_next_direction"],"区分事实和推断。failure_mode 只允许 \(modes)。",hid,rid)
                    guard modes.contains(attribution["failure_mode"]?.stringValue ?? "") else { throw APIError.invalidResponse }
                    batch.candidates.append(Candidate(id:hid,run:rid,status:passed ? "gate_passed":"gate_failed",
                                                      proposal:proposal,spec:spec,critic:critic,result:result))
                }
                if generation == maximum {
                    let outcomes = batch.candidates.map { JSONValue.object(["status":.text($0.status),"gate":$0.result?.gate ?? .null]) }
                    let review = try await ask("cio",progress,["get_generation_outcomes":.object(["prior":prior,"current":.array(outcomes)])],
                                               ["get_generation_outcomes"],["summary"],"总结各代验证结果与后续建议。")
                    batch.review = review["summary"]?.stringValue ?? ""
                }
                guard let next = try change(.commit(active,batch)).stringValue else { throw APIError.invalidResponse }
                active = next
                data = try detail()
            }
            return data
        } catch {
            _ = try change(.failure(active,error.fireWatchMessage,model))
            throw error
        }
    }

    func syncPaper() async throws -> JSONValue {
        let data = try detail()
        var added = 0
        let snapshots = data["live_paper"]?.objectValue ?? [:]
        let modes = Self.success + Self.failures
        for (key,snapshot) in snapshots {
            guard let pnl = Self.paperPnL(snapshot), let date = snapshot["as_of"]?.stringValue,
                  !(data["memories"]?.arrayValue ?? []).contains(where: { $0["pattern_key"] == .text("paper:\(key):\(date)") }) else { continue }
            let run = data["runs"]?.arrayValue?.first { $0["paper_strategy_id"] == .text(key) }
            let task = JSONValue.object(["paper_strategy_id":.text(key),"as_of":.text(date),"pnl_fen":pnl])
            let toolsByName = ["get_live_paper_summary":snapshot["summary"] ?? .null,
                               "get_backtest_reference":run?["metrics"]?["oos"]?["stats"] ?? .null]
            let receipt = try await tools.invoke("attribution",task:task,tools:toolsByName,required:toolsByName.keys.sorted(),
                fields:["failure_mode","summary","lesson","suggested_next_direction"],effort:effort("attribution",data),
                instruction:"对比模拟绩效和样本外表现，记录干预和风险。failure_mode 只允许 \(modes)。")
            guard modes.contains(receipt.final["failure_mode"]?.stringValue ?? "") else { throw APIError.invalidResponse }
            try Task.checkCancellation()
            added += try change(.paper(snapshot,model,receipt)).intValue ?? 0
        }
        return .object(["detail":try detail(),"memories_added":.number(Double(added)),
                        "strategies":.number(Double(snapshots.count)),"snapshots":.object(snapshots)])
    }
}
