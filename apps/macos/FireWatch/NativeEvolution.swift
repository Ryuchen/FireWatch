import Foundation

enum NativeEvolution {
    typealias Row = [String:JSONValue]
    case job(String,EvolutionJob.Change)
    case create, overview, roles, role(String), detail(String), trace(String,String), delete(String), promote(String)

    init?(_ path: String, method: String) {
        guard path.hasPrefix("/api/evolution/") else { return nil }
        let p = path.split(separator:"/").map(String.init)
        switch (method,p.count) {
        case ("POST",3) where p[2] == "campaigns": self = .create
        case ("GET",3) where p[2] == "overview": self = .overview
        case ("GET",3) where p[2] == "roles": self = .roles
        case ("PUT",4) where p[2] == "roles": self = .role(p[3])
        case ("GET",4) where p[2] == "campaigns": self = .detail(p[3])
        case ("POST",5) where p[2] == "campaigns" && p[4] == "promote": self = .promote(p[3])
        case ("DELETE",4) where p[2] == "campaigns": self = .delete(p[3])
        case ("GET",6) where p[2] == "campaigns" && p[4] == "traces": self = .trace(p[3],p[5])
        default: return nil
        }
    }

    static let missing = APIError.http(status:404,detail:"当前账户找不到该进化记录。")
    private static let fields = """
        id,client,account,goal,symbols,names,start,end,capital,config,status,stage,completed_generations,
        champion_id,summary,error,created_at,updated_at,finished_at,dataset IS NOT NULL AS has_dataset
        """

    private func unpack(_ input:Row, _ fields:[String]) throws -> Row {
        var row = input
        if let flag = row["has_dataset"] { row["has_dataset"] = .bool(flag.intValue == 1) }
        for field in fields where row[field] != nil && row[field] != .null {
            row[field] = try NativeWorkspace.decode(row[field])
        }
        return row
    }

    func execute(_ db: WorkspaceDatabase, workspace:NativeWorkspace, scope:[String], owner:String?, body:JSONValue?) throws -> JSONValue {
        let query = "SELECT \(Self.fields) FROM evolution_campaigns WHERE client=? AND account=?"
        switch self {
        case .job(let id,let change):
            return try change.apply(id,db:db,workspace:workspace,scope:scope,owner:owner)
        case .promote(let id):
            let paper = PaperStrategies(db:db,scope:scope,at:Date(),market:workspace.marketURL)
            var result = try promote(id, hypothesis:body?["hypothesis_id"]?.stringValue, paper:paper)
            result["detail"] = try Self.detail(id).execute(db,workspace:workspace,scope:scope,owner:owner,body:nil)
            return .object(result)
        case .create:
            let id = try Self.create(body,db:db,scope:scope)
            return try Self.detail(id).execute(db, workspace:workspace, scope:scope, owner:owner, body:nil)
        case .overview,.roles,.role:
            var output = try NativeWorkspace.resource("EvolutionCatalog")
            guard let roles = output["roles"]?.arrayValue else { throw APIError.invalidResponse }
            let profile = try NativeModels(directory:workspace.database.deletingLastPathComponent(),owner:owner).current
            var model: Row = ["configured":.bool(false),"provider":.null,"model":.null]
            var active: JSONValue = .null
            if let profile, !profile.model.isEmpty {
                model = ["provider":.text(profile.provider),"model":.text(profile.model)]
                active = .object(model)
                model["configured"] = .bool(true)
            }
            if case .role(let id) = self {
                guard let role = roles.first(where: { $0["id"] == .text(id) }) else { throw Self.missing }
                guard let effort = (body?["reasoning_effort"] ?? role["default_effort"])?.stringValue,
                      ["","low","medium","high"].contains(effort), body?["use_model"] ?? .bool(true) == .bool(true) else {
                    throw APIError.http(status:422,detail:"请启用模型，并选择有效的推理强度。")
                }
                try db.rows("""
                    INSERT INTO evolution_role_settings VALUES(?,?,?,?,1)
                    ON CONFLICT(client,account,role) DO UPDATE SET reasoning_effort=excluded.reasoning_effort,use_model=1
                    """,scope+[id,effort])
            }
            let settings = try db.rows("SELECT role,reasoning_effort FROM evolution_role_settings WHERE client=? AND account=?",scope)
            output["roles"] = .array(try roles.map { value in
                guard var role = value.objectValue else { throw APIError.invalidResponse }
                role["reasoning_effort"] = settings.first { $0["role"] == role["id"] }?["reasoning_effort"] ?? role["default_effort"]
                role["use_model"] = .bool(true)
                role["effective_mode"] = .text(active == .null ? "model_required" : "react_ai")
                role["model"] = active
                return .object(role)
            })
            output["model"] = .object(model)
            if case .overview = self {
                output["templates"] = try NativeWorkspace.resource("StrategyCatalog")["templates"]
                output["campaigns"] = .array(try db.rows(query+" ORDER BY created_at DESC LIMIT 30",scope).map {
                    .object(try unpack($0,["symbols","names","config"]))
                })
            } else {
                output.removeValue(forKey:"gate_fields")
                output.removeValue(forKey:"defaults")
            }
            return .object(output)
        case .trace(let id,let trace):
            guard let row = try db.rows("""
                SELECT t.id,t.campaign AS campaign_id,t.role,t.generation,t.hypothesis AS hypothesis_id,t.run_id,
                       t.status,t.model,t.steps,t.tool_calls,t.trace,t.final,t.error,t.created_at
                FROM evolution_agent_traces t JOIN evolution_campaigns c
                ON c.id=t.campaign AND c.client=t.client AND c.account=t.account
                WHERE t.client=? AND t.account=? AND t.campaign=? AND t.id=?
                """,scope+[id,trace]).first else { throw Self.missing }
            return .object(try unpack(row,["model","trace","final"]))
        case .detail(let id),.delete(let id):
            let args = scope+[id]
            guard let row = try db.rows(query+" AND id=?",args).first else { throw Self.missing }
            if case .delete = self {
                guard ![.text("running"),JSONValue.text("pause_requested")].contains(row["status"] ?? .null) else {
                    throw APIError.http(status:409,detail:"进化计划仍在运行，请先暂停。")
                }
                try db.rows("DELETE FROM evolution_campaigns WHERE client=? AND account=? AND id=?",args)
                return .object(["deleted":.bool(true),"id":.text(id)])
            }
            let campaign = try unpack(row,["symbols","names","config"])
            let filter = " WHERE client=? AND account=? AND campaign=?"
            let runs = try db.rows("""
                SELECT id,campaign AS campaign_id,hypothesis AS hypothesis_id,kind,backtest_run AS backtest_run_id,
                       definition_id,definition_revision,definition_name,paper_strategy AS paper_strategy_id,
                       metrics,gate,status,created_at FROM evolution_runs
                """ + filter+" ORDER BY created_at,rowid",args).map { try unpack($0,["metrics","gate"]) }
            var latest = [String:Row]()
            for run in runs {
                if let key = run["hypothesis_id"]?.stringValue { latest[key] = run }
            }
            var counts = ["total":0,"deployed":0,"gate_passed":0,"critic_rejected":0,"failed":0]
            var edges = [JSONValue]()
            let hypotheses = try db.rows("""
                SELECT id,campaign AS campaign_id,generation,parent_id,seq,template,spec,thesis,falsification,
                       generator,model,regime,critic,status,fingerprint,created_at FROM evolution_hypotheses
                """+filter+" ORDER BY generation,seq,created_at",args).map { record -> JSONValue in
                var h = try unpack(record,["spec","regime","model","critic"])
                guard let key = h["id"]?.stringValue else { throw APIError.invalidResponse }
                let run = latest[key]
                h["run"] = run.map(JSONValue.object) ?? .null
                h["is_champion"] = .bool(h["id"] == campaign["champion_id"])
                h["backtest_run_id"] = run?["backtest_run_id"] ?? .null
                h["paper_strategy_id"] = run?["paper_strategy_id"] ?? .null
                if let ref = run?["definition_id"], ref != .null {
                    h["definition_ref"] = .object(["id":ref,"name":run?["definition_name"] ?? .null,"revision":run?["definition_revision"] ?? .null])
                }
                if let parent = h["parent_id"], parent != .null {
                    edges.append(.object(["from":parent,"to":.text(key)]))
                }
                counts["total",default:0] += 1
                if h["paper_strategy_id"] != .null { counts["deployed",default:0] += 1 }
                switch h["status"]?.stringValue {
                case "gate_passed": counts["gate_passed",default:0] += 1
                case "critic_rejected": counts["critic_rejected",default:0] += 1
                case "gate_failed","error": counts["failed",default:0] += 1
                default: break
                }
                return .object(h)
            }
            let memories = try db.rows("""
                SELECT id,campaign AS campaign_id,hypothesis AS hypothesis_id,regime_tag,pattern_key,outcome,failure_mode,
                       summary,note,evidence,confidence,sample_count,created_at,expires_at FROM evolution_memories
                """+filter+" AND julianday(expires_at)>julianday('now') ORDER BY created_at DESC LIMIT 20",args)
            let traces = try db.rows("""
                SELECT id,campaign AS campaign_id,role,generation,hypothesis AS hypothesis_id,run_id,status,model,
                       steps,tool_calls,final,error,created_at FROM evolution_agent_traces
                """+filter+" ORDER BY created_at,rowid",args)
            let paper = PaperStrategies(db:db,scope:scope,at:Date(),market:workspace.marketURL)
            var snapshots = Row()
            let fields = ["pnl","realized","unrealized","drawdown","open","marked","complete_days","closed","intervened"]
            for run in runs {
                guard let key = run["paper_strategy_id"]?.stringValue, snapshots[key] == nil else { continue }
                let report = try paper.execute(.performance(key),input:nil)
                let summary = Dictionary(uniqueKeysWithValues:fields.map { ($0,report["summary"]?[$0] ?? .null) })
                snapshots[key] = .object(["paper_strategy_id":.text(key),"hypothesis_id":run["hypothesis_id"] ?? .null,
                    "as_of":report["as_of"] ?? .null,"summary":.object(summary),"counts":report["counts"] ?? .null,
                    "days":.number(Double(report["daily"]?.arrayValue?.count ?? 0))])
            }
            let roles = try Self.roles.execute(db,workspace:workspace,scope:scope,owner:owner,body:nil)
            return .object(["live_paper":.object(snapshots),"roles":roles["roles"] ?? .array([]),"campaign":.object(campaign),"runs":.array(runs.map(JSONValue.object)),"edges":.array(edges),
                            "hypotheses":.array(hypotheses),"summary_counts":.object(counts.mapValues { .number(Double($0)) }),
                            "memories":.array(try memories.map { .object(try unpack($0,["evidence"])) }),
                            "traces":.array(try traces.map { .object(try unpack($0,["model","final"])) })])
        }
    }
}

extension NativeEvolution {
    private static let invalid = APIError.http(status:422,detail:"请核对进化预算、股票池、交易日和门控参数。")

    static func create(_ body: JSONValue?, db:WorkspaceDatabase, scope:[String], now:Date = Date()) throws -> String {
        guard let body, try JSONEncoder().encode(body).count <= 8*1024*1024,
              body["auto_start"] ?? .bool(false) == .bool(false),
              let options = (body["config"] ?? .object([:])).objectValue else { throw invalid }
        let catalog = try NativeWorkspace.resource("EvolutionCatalog")
        guard let defaults = catalog["defaults"]?.objectValue, Set(options.keys).isSubset(of:defaults.keys),
              let fields = catalog["gate_fields"]?.objectValue else { throw invalid }
        var config = defaults.merging(options) { _,new in new }
        func integer(_ key:String, _ bounds:ClosedRange<Int>) throws -> Int {
            guard case .number(let n) = config[key], let i = Int(exactly:n), bounds.contains(i) else { throw invalid }
            return i
        }
        _ = try integer("max_generations",1...10)
        _ = try integer("per_generation",1...4)
        let train = try integer("training_sessions",20...200), shadow = try integer("shadow_sessions",5...60)
        guard case .bool = config["auto_deploy"], case .number(let amount) = config.removeValue(forKey:"capital"),
              (100...10_000_000).contains(amount) else { throw invalid }
        var gate = defaults["gate"]?.objectValue ?? [:]
        for raw in [config["gate"],body["gate"]] {
            guard let raw, raw != .null else { continue }
            guard let values = raw.objectValue else { throw invalid }
            for (key,value) in values {
                guard let field = fields[key], case .number(let n) = value, let low = field["min"]?.doubleValue,
                      let high = field["max"]?.doubleValue, n >= low, n <= high,
                      field["kind"] != .text("int") || Int(exactly:n) != nil else { throw invalid }
                gate[key] = value
            }
        }
        config["gate"] = .object(gate)
        config["seed"] = .text(String(UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased().prefix(12)))
        var start = body["start"], end = body["end"]
        if start == nil || end == nil {
            var calendar = Calendar(identifier:.gregorian)
            calendar.timeZone = NativeStrategy.zone
            let holidays = try NativeWorkspace.resource("ResearchCatalog")["holidays"]
            var days = [String]()
            for offset in 0...600 {
                let day = calendar.startOfDay(for:now).addingTimeInterval(-86400*Double(offset))
                let key = day.ISO8601Format(PortfolioHistory.dayFormat)
                guard let closed = holidays?[String(key.prefix(4))]?.arrayValue else { throw PortfolioHistory.Missing.calendar }
                if calendar.isDateInWeekend(day) || closed.contains(.text(key)) || now.timeIntervalSince(day) < 54000 { continue }
                days.append(key)
                if days.count == 180 { break }
            }
            guard days.count == 180 else { throw invalid }
            start = start ?? .text(days[179])
            end = end ?? .text(days[0])
        }
        guard let first = start?.stringValue, let last = end?.stringValue,
              try PortfolioHistory.parseDay(last).timeIntervalSince(PortfolioHistory.parseDay(first)) >= 30*86400 else { throw invalid }
        let directory = try PortfolioHistory.directory(db)
        let symbols = try PortfolioHistory.resolve(body["symbols"]?.arrayValue,directory:directory,limit:100).sorted()
        let list = JSONValue.array(symbols.map(JSONValue.text))
        var input: Row = ["start":.text(first),"end":.text(last),"capital":.text(String(Int(amount))),"symbols":list]
        var blobs = [Data]()
        if let dataset = body["dataset"], dataset != .null {
            guard let names = dataset["names"]?.objectValue, Set(names.keys) == Set(symbols) else { throw invalid }
            input["dataset"] = dataset
            blobs = [try PortfolioHistory.pack(PortfolioHistory.encoded(dataset))]
        }
        let history = try PortfolioHistory.prepare(.object(input),db:db,scope:scope,now:now)
        guard let length = history["sessions"]?.arrayValue?.count, length >= train+10+shadow,
              let names = history["names"] else { throw invalid }
        let goal = body["goal"]?.stringValue?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        let text = goal.isEmpty ? "在样本外、稳健性与成本压力约束下改进模拟策略表现" : String(goal.prefix(200))
        let id = UUID().uuidString.lowercased(), stamp = now.ISO8601Format(PortfolioHistory.stampFormat)
        func json(_ value:JSONValue) throws -> String { String(decoding:try JSONEncoder().encode(value),as:UTF8.self) }
        let args = try scope+[id,text,json(list),first,last,String(Int(amount)),json(.object(config)),json(names),stamp,stamp]
        try db.rows("""
            INSERT INTO evolution_campaigns(client,account,id,goal,symbols,start,end,capital,config,names,status,stage,created_at,updated_at,dataset)
            VALUES(?,?,?,?,?,?,?,?,?,?,'ready','idle',?,?,\(blobs.isEmpty ? "NULL" : "?"))
            """,args,blobs:blobs)
        return id
    }
}

extension NativeEvolution {
    private func promote(_ id:String, hypothesis:String?, paper:PaperStrategies) throws -> Row {
        guard let hypothesis, UUID(uuidString:hypothesis) != nil else { throw Self.invalid }
        let db = paper.db, scope = paper.scope
        let args = scope + [id,hypothesis]
        guard let record = try db.rows("""
            SELECT r.*, h.status AS decision,h.critic,h.spec,c.completed_generations,c.champion_id
              FROM evolution_runs r JOIN evolution_hypotheses h
                ON h.id=r.hypothesis AND h.client=r.client AND h.account=r.account AND h.campaign=r.campaign
              JOIN evolution_campaigns c ON c.id=r.campaign AND c.client=r.client AND c.account=r.account
             WHERE r.client=? AND r.account=? AND r.campaign=? AND r.hypothesis=? AND r.backtest_run IS NOT NULL
             ORDER BY r.created_at DESC,r.rowid DESC LIMIT 1
            """,args).first else { throw Self.missing }
        let run = try unpack(record,["gate","spec","critic"])
        guard let backtest = run["backtest_run"]?.stringValue, let spec = run["spec"], let variant = spec["variant"],
              let ref = run["definition_id"]?.stringValue, let name = run["definition_name"] else { throw Self.invalid }
        if let deployed = run["paper_strategy"]?.stringValue {
            guard let existing = try paper.execute(.list,input:nil).arrayValue?.first(where: { $0["id"] == .text(deployed) }),
                  existing["run"] == .text(backtest), existing["variant"] == variant else { throw paper.conflict }
            return ["paper_strategy":existing,"campaign_id":.text(id),
                    "definition":.object(["id":.text(ref),"name":name,"revision":run["definition_revision"] ?? .null])]
        }
        let fields = try NativeWorkspace.resource("EvolutionCatalog")["gate_fields"]?.objectValue ?? [:]
        let checks = run["gate"]?["checks"]?.arrayValue ?? []
        guard run["decision"] == .text("gate_passed"), run["critic"]?["verdict"] == .text("pass"),
              run["gate"]?["passed"] == .bool(true), !fields.isEmpty, checks.count == fields.count,
              Set(checks.compactMap { $0["key"]?.stringValue }) == Set(fields.keys),
              checks.allSatisfy({ $0["passed"] == .bool(true) }) else {
            throw APIError.http(status:422,detail:"仅通过全部硬门控且未经红队否决的候选策略可以晋级模拟盘。")
        }
        let snapshot = try PortfolioOperation.snapshot(backtest).execute(db,scope:scope)
        guard let frozen = snapshot["history"]?["definition"], frozen["id"] == .text(ref),
              frozen["name"] == name, frozen["revision"] == .number(1), frozen["spec"] == spec else { throw paper.conflict }
        let draft = JSONValue.object(["id":.text(ref),"base_revision":.number(0),"name":name,"spec":spec])
        let definition = try NativeStrategy.publish(draft,db:db,scope:scope)
        let strategy = try paper.execute(.deploy,input:.object(["run":.text(backtest),"variant":variant]))
        guard let key = strategy["id"]?.stringValue, let runID = run["id"]?.stringValue else { throw paper.conflict }
        try db.rows("UPDATE evolution_runs SET definition_revision=1,paper_strategy=? WHERE id=? AND paper_strategy IS NULL",[key,runID])
        let count = try db.rows("""
            SELECT count(*) AS total,sum(status='gate_passed') AS passed,
               (SELECT count(*) FROM evolution_runs WHERE campaign=? AND paper_strategy IS NOT NULL) AS deployed
            FROM evolution_hypotheses WHERE campaign=?
            """,[id,id]).first
        let champion = run["champion_id"] == .null ? "本轮未产生通过全部门控的冠军" : "当前存在冠军候选"
        let summary = "完成 \(run["completed_generations"]?.intValue ?? 0) 代进化，累计 \(count?["total"]?.intValue ?? 0) 个假设："
            + "\(count?["passed"]?.intValue ?? 0) 个通过全部硬门控、\(count?["deployed"]?.intValue ?? 0) 个已部署模拟策略；\(champion)。"
        try db.rows("UPDATE evolution_campaigns SET summary=?,updated_at=? WHERE id=?",[summary,paper.stamp,id])
        return ["paper_strategy":strategy,"definition":definition,"campaign_id":.text(id)]
    }
}
