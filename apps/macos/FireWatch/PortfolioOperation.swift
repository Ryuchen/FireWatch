import Foundation

enum PortfolioOperation: Sendable {
    case prepare(JSONValue), definition(JSONValue), snapshot(String)
    case study(String, String), saveStudy(String, String, String, Data, JSONValue)
    case save(JSONValue, Data, Data)

    func execute(_ db: WorkspaceDatabase, scope: [String], candidateID: String? = nil) throws -> JSONValue {
        switch self {
        case .prepare(let body): return try PortfolioHistory.prepare(body, db: db, scope: scope)
        case .definition(let ref): return try PortfolioHistory.definition(ref, db: db, scope: scope)
        case .snapshot(let id):
            let blobs = try db.runBlobs(scope + [id])
            let input = try NativePerformance.unpack(blobs.0)
            let decoder = JSONDecoder()
            let result = try decoder.decode(JSONValue.self, from: NativePerformance.unpack(blobs.1))
            guard result["id"] == .text(id) else { throw APIError.invalidResponse }
            return .object(["history": try decoder.decode(JSONValue.self, from: input), "result": result,
                            "hash": PortfolioHistory.digest(input)])
        case .study(let run, let id):
            let blobs = try db.binaryPair("""
                SELECT s.created,s.result FROM portfolio_sensitivity s JOIN portfolio_runs p ON p.id=s.run
                WHERE p.client=? AND p.account=? AND p.id=? AND s.id=?
                """, scope + [run,id])
            let data = try NativePerformance.unpack(blobs.1)
            guard var report = try JSONDecoder().decode(JSONValue.self, from: data).objectValue,
                  report["run"] == .text(run), let created = String(data: blobs.0, encoding: .utf8) else {
                throw APIError.invalidResponse
            }
            report["id"] = .text(id)
            report["created"] = .text(created)
            return .object(report)
        case .saveStudy(let run, let id, let config, let archive, let result):
            try Task.checkCancellation()
            try db.rows("""
                INSERT INTO portfolio_sensitivity(run,id,created,config,result)
                SELECT id,?1,?2,?3,?7 FROM portfolio_runs WHERE client=?4 AND account=?5 AND id=?6
                ON CONFLICT(run,id) DO NOTHING
                """, [id,Date().ISO8601Format(PortfolioHistory.stampFormat),config] + scope + [run], blobs: [archive])
            let saved = try Self.study(run,id).execute(db, scope: scope)
            guard saved.objectValue?.filter({ !["id","created"].contains($0.key) }) == result.objectValue else {
                throw PortfolioSimulation.conflict
            }
            return saved
        case .save(let report, let input, let archive):
            guard let id = report["id"]?.stringValue, let created = report["created"]?.stringValue,
                  let label = report["label"]?.stringValue, let start = report["start"]?.stringValue,
                  let end = report["end"]?.stringValue else { throw APIError.invalidResponse }
            var strategy = ""
            if let definition = report["definition"] {
                guard let key = definition["id"], let revision = definition["revision"]?.intValue,
                      let name = definition["name"]?.stringValue else { throw APIError.invalidResponse }
                let reference = JSONValue.object(["id": key, "revision": .number(Double(revision))])
                if let candidateID {
                    guard key == .text(candidateID), revision == 1 else { throw PortfolioSimulation.conflict }
                } else if try PortfolioHistory.definition(reference, db: db, scope: scope) != definition {
                    throw APIError.http(status: 409, detail: "策略版本已变化，请刷新后重试")
                }
                strategy = "\(name) · V\(revision)"
            }
            if let parent = report["comparison_base"]?["run"]?.stringValue {
                guard try !db.rows("SELECT 1 FROM portfolio_runs WHERE client=? AND account=? AND id=?", scope + [parent]).isEmpty else {
                    throw APIError.http(status: 404, detail: "原回测已删除")
                }
            }
            try Task.checkCancellation()
            try db.rows("""
                INSERT INTO portfolio_runs(id,client,account,created,label,start,end,strategy_label,input,result)
                VALUES(?,?,?,?,?,?,?,NULLIF(?,''),?,?)
                """, [id] + scope + [created,label,start,end,strategy], blobs: [input,archive])
            return .null
        }
    }
}

enum PortfolioRequest {
    case create, robustness(String), verify(String), compare(String)

    case study(String, String?, Int?)

    static func verifySnapshot(_ saved: JSONValue, read: (PortfolioOperation) throws -> JSONValue) throws -> Bool {
        guard let frozen = saved["history"], var previous = saved["result"]?.objectValue, let hash = saved["hash"],
              let engine = previous["engine"]?.intValue, (1...3).contains(engine),
              previous["walk_forward"]?["version"] ?? .number(1) == .number(1) else {
            throw APIError.http(status: 409, detail: "原记录的策略或滚动验证版本与当前引擎不同，可继续查看原始结果")
        }
        previous.removeValue(forKey: "id")
        previous.removeValue(forKey: "created")
        guard try PortfolioSimulation(frozen).compare(inputHash: hash) == previous else { return false }
        if let base = frozen["comparison_base"], let parent = base["run"]?.stringValue {
            let original = try PortfolioHistory.comparisonBase(read(.snapshot(parent)), variant: base["spec"]?["variant"])
            let market = try PortfolioHistory.marketHash(frozen)
            return original == base && base["market_hash"] == market
        }
        return true
    }

    init?(_ path: String) {
        let prefix = "/api/research/portfolio-backtests"
        if path == prefix { self = .create; return }
        guard path.hasPrefix(prefix + "/") else { return nil }
        let parts = path.dropFirst(prefix.count + 1).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, !parts[0].isEmpty else { return nil }
        if parts[1] == "sensitivity" {
            let run = String(parts[0])
            if parts.count == 2 { self = .study(run, nil, nil) }
            else if parts.count == 4, parts[3] == "verify" { self = .study(run, String(parts[2]), nil) }
            else if parts.count == 5, parts[3] == "trace", let index = Int(parts[4]) { self = .study(run, String(parts[2]), index) }
            else { return nil }
            return
        }
        guard parts.count == 2 else { return nil }
        switch parts[1] {
        case "robustness": self = .robustness(String(parts[0]))
        case "verify": self = .verify(String(parts[0]))
        case "compare-version": self = .compare(String(parts[0]))
        default: return nil
        }
    }

    func execute(_ workspace: NativeWorkspace, client: String, account: String?, token: String?, body: JSONValue,
                 feed: NativeFeed?) async throws -> (Data, PortfolioOperation?) {
        func read(_ op: PortfolioOperation) throws -> JSONValue {
            try workspace.execute(.portfolio(op), method: "GET", body: nil, account: account, client: client, token: token)
        }
        let history: JSONValue
        switch self {
        case .create:
            let header = try read(.prepare(body))
            let dataset = body["dataset"] == .null ? nil : body["dataset"]
            history = try await PortfolioHistory.load(header,dataset:dataset,workspace:workspace,feed:feed)
        case .robustness(let run):
            let result = try PortfolioSimulation.robustness(read(.snapshot(run)), body: body)
            return (try JSONEncoder().encode(result), nil)
        case .study(let run, let id, let index):
            let archived = try id.map { try read(.study(run, $0)) }
            if let archived, archived["version"] != .number(1) {
                throw APIError.http(status: 409, detail: "检验版本已更新，可继续查看归档结果")
            }
            let (report, detail) = try PortfolioSimulation.study(read(.snapshot(run)), request: archived?["config"] ?? body, trace: index)
            if let archived {
                if index != nil {
                    guard let saved = archived["scenarios"]?.arrayValue, let rows = report["scenarios"]?.arrayValue,
                          rows.allSatisfy({ saved.contains($0) }) else { throw PortfolioSimulation.conflict }
                    guard let detail else { throw APIError.http(status: 422, detail: rows.last?["unavailable"]?.stringValue) }
                    return (try JSONEncoder().encode(detail), nil)
                }
                let verified = archived.objectValue?.filter { !["id","created"].contains($0.key) } == report
                let response = JSONValue.object(["verified": .bool(verified), "input_hash": report["input_hash"] ?? .null])
                return (try JSONEncoder().encode(response), nil)
            }
            let fields = report.filter { ["version","run","config","input_hash"].contains($0.key) }
            guard let key = try PortfolioHistory.digest(PortfolioHistory.encoded(.object(fields))).stringValue,
                  let config = report["config"] else { throw PortfolioHistory.invalid }
            let text = String(decoding: try PortfolioHistory.encoded(config), as: UTF8.self)
            let result = JSONValue.object(report)
            let archive = try PortfolioHistory.pack(JSONEncoder().encode(result))
            return (Data(), .saveStudy(run,key,text,archive,result))
        case .verify(let id):
            let saved = try read(.snapshot(id))
            let verified = try Self.verifySnapshot(saved, read:read)
            guard let hash = saved["hash"] else { throw APIError.invalidResponse }
            return (try JSONEncoder().encode(["verified": JSONValue.bool(verified), "input_hash": hash]), nil)
        case .compare(let id):
            let saved = try read(.snapshot(id))
            guard var row = saved["history"]?.objectValue, let ref = body["definition"] else { throw PortfolioHistory.invalid }
            let definition = try read(.definition(ref))
            guard row["groups"]?.arrayValue?.isEmpty == false || definition["spec"]?["rules"]?["group_exposure_pct"] == nil else {
                throw PortfolioHistory.invalid
            }
            row["definition"] = definition
            row["comparison_base"] = try PortfolioHistory.comparisonBase(saved, variant: body["baseline_variant"])
            row["ranking_policy"] = definition["spec"]?["require_complete_ranking"] == .bool(true) ? .text("complete-members-v1") : nil
            history = .object(row)
        }
        let input = try PortfolioHistory.encoded(history)
        var report = try PortfolioSimulation(history).compare(inputHash: PortfolioHistory.digest(input))
        report["id"] = .text(UUID().uuidString.lowercased())
        report["created"] = .text(Date().ISO8601Format(PortfolioHistory.stampFormat))
        let result = JSONValue.object(report)
        let packed = try PortfolioHistory.pack(input)
        let archive = try PortfolioHistory.pack(JSONEncoder().encode(result))
        let detail = try NativePerformance.detail(input: packed, archived: archive)
        return (try JSONEncoder().encode(detail), .save(result, packed, archive))
    }
}

extension PortfolioHistory {
    static func load(_ header:JSONValue,dataset:JSONValue?,workspace:NativeWorkspace,feed:NativeFeed?) async throws -> JSONValue {
        do {
            return try PortfolioHistory.freeze(header, dataset: dataset, workspace: workspace, requireFull: dataset == nil)
        } catch PortfolioHistory.Missing.market {
            guard dataset == nil else { throw PortfolioHistory.invalid }
            if let feed, let names = header["names"]?.objectValue {
                for symbol in [PortfolioHistory.benchmark] + names.keys.sorted() {
                    for basis in symbol == PortfolioHistory.benchmark ? ["raw"] : ["raw","qfq"] {
                        try Task.checkCancellation()
                        guard let query = NativeSeries("/api/market/series?symbol=\(symbol)&period=day&adjustment=\(basis)") else {
                            throw PortfolioHistory.Missing.market
                        }
                        do { _ = try await feed.series(query) }
                        catch {
                            try Task.checkCancellation()
                            throw error
                        }
                    }
                }
            }
            return try PortfolioHistory.freeze(header, dataset: nil, workspace: workspace, requireFull: false)
        }
    }
}
