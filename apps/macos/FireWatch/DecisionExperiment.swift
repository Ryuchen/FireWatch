import Foundation

struct DecisionTrial: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let run, variant, start, end, question: String
}

struct DecisionExperiment: Codable, Sendable, Identifiable {
    struct Lock: Codable, Equatable, Sendable {
        let trial: DecisionTrial
        let created, trainingStart, trainingEnd, trainingHash: String
        let symbols: [String]
        let candidates: [String:String]
        let capital: Int
        let parameters: JSONValue
        let prospective: Bool
    }

    struct Result: Codable, Equatable, Sendable {
        let inputHash: String
        let sessions, fills, fees: Int
        let benchmarkPct, returnPct, drawdownPct: Double
        var independent = false
        var classification: String { independent ? "独立前向检验" : "探索性复验" }
    }

    enum Action: Sendable {
        case prepare(UUID)
        case finish(UUID, Result, Data)
        case failed(UUID, String)
    }

    let revision: Int
    let lock: Lock
    var result: Result?
    var failures: [String]
    var id: UUID { lock.trial.id }

    static func evaluate(_ history: JSONValue, lock: Lock) throws -> Result {
        let simulation = try PortfolioSimulation(history)
        let arm = try simulation.replay(simulation.sessions,top:lock.trial.variant == "top")
        guard simulation.capital == lock.capital, simulation.spec == lock.parameters,
              history["start"] == .text(lock.trial.start), history["end"] == .text(lock.trial.end),
              simulation.tapes.keys.sorted() == lock.symbols,
              let key = lock.candidates[lock.trial.variant], arm["strategy_version"] == .text(key),
              let stats = arm["stats"], let returns = stats["return_pct"]?.doubleValue,
              let drawdown = stats["drawdown_pct"]?.doubleValue, let fees = stats["fees"]?.intValue,
              let fills = arm["fills"]?.arrayValue?.count,
              let benchmark = try simulation.benchmarkReturn(simulation.sessions).doubleValue,
              let hash = try PortfolioHistory.digest(PortfolioHistory.encoded(history)).stringValue else {
            throw APIError.http(status:409,detail:"实验输入、执行规则或候选版本与登记时不同。")
        }
        return Result(inputHash:hash,sessions:simulation.sessions.count,fills:fills,fees:fees,
                      benchmarkPct:benchmark,returnPct:returns,drawdownPct:drawdown)
    }
}

extension NativeDecision {
    func experiments() throws -> [String:[DecisionExperiment]] {
        let rows = try db.rows("""
            SELECT id,revision,document,result,failures FROM decision_experiments
            WHERE client=? AND account=? ORDER BY created DESC
            """,scope)
        var result = [String:[DecisionExperiment]]()
        for row in rows {
            guard let id = row["id"]?.stringValue,let revision = row["revision"]?.intValue else { throw Self.invalid }
            let lock = try NativeWorkspace.decode(row["document"]).decoded(DecisionExperiment.Lock.self)
            let outcome = row["result"] == .null ? nil : try NativeWorkspace.decode(row["result"]).decoded(DecisionExperiment.Result.self)
            let failures = try NativeWorkspace.decode(row["failures"]).decoded([String].self)
            result[id,default:[]].append(.init(revision:revision,lock:lock,result:outcome,failures:failures))
        }
        return result
    }

    func lock(_ ref: DecisionRef, trial: DecisionTrial) throws {
        let start = try PortfolioHistory.parseDay(trial.start), end = try PortfolioHistory.parseDay(trial.end)
        guard start <= end, end.timeIntervalSince(start) <= 365*86400, ["top","all"].contains(trial.variant),
              (1...1000).contains(trial.question.trimmingCharacters(in:.whitespacesAndNewlines).count),
              try !db.rows("""
                SELECT 1 FROM decision_links WHERE client=? AND account=? AND id=? AND revision=? AND kind='backtest'
                  AND target=? AND removed IS NULL
                """,scope + [ref.id,String(ref.revision),trial.run]).isEmpty else { throw Self.invalid }
        let saved = try PortfolioOperation.snapshot(trial.run).execute(db,scope:scope)
        guard let history = saved["history"], let from = history["start"]?.stringValue, let to = history["end"]?.stringValue,
              let result = saved["result"], let hash = saved["hash"]?.stringValue, result["input_hash"] == .text(hash),
              let arms = result["variants"]?.arrayValue else { throw Self.invalid }
        guard trial.start > to else {
            throw APIError.http(status:422,detail:"复验必须从原回测结束后的新日期开始。")
        }
        var versions = [String:String]()
        for arm in arms {
            guard let id = arm["id"]?.stringValue, let version = arm["strategy_version"]?.stringValue else { throw Self.invalid }
            versions[id] = version
        }
        let simulation = try PortfolioSimulation(history)
        guard versions[trial.variant] != nil else { throw Self.invalid }
        let lock = DecisionExperiment.Lock(trial:trial,created:stamp,trainingStart:from,trainingEnd:to,trainingHash:hash,
            symbols:simulation.tapes.keys.sorted(),candidates:versions,capital:simulation.capital,parameters:simulation.spec,
            prospective:trial.start > now.ISO8601Format(PortfolioHistory.dayFormat))
        try db.rows("""
            INSERT INTO decision_experiments(client,account,id,revision,experiment,created,start,end,document)
            VALUES(?,?,?,?,?,?,?,?,?)
            """,scope + [ref.id,String(ref.revision),trial.id.uuidString,stamp,trial.start,trial.end,try Self.json(lock)])
    }

    private func overlapping(_ lock: DecisionExperiment.Lock) throws -> Bool {
        let ids = Set(lock.symbols), trial = lock.trial
        let args = scope + [trial.end,trial.start]
        let range = " WHERE client=? AND account=? AND start<=? AND end>=?"
        for row in try db.rows("SELECT document FROM decision_experiments" + range + " AND experiment!=?",args + [trial.id.uuidString]) {
            let previous = try NativeWorkspace.decode(row["document"]).decoded(DecisionExperiment.Lock.self)
            if !ids.isDisjoint(with:previous.symbols) { return true }
        }
        for row in try db.rows("SELECT symbols FROM evolution_campaigns" + range,args) {
            guard let names = try NativeWorkspace.decode(row["symbols"]).arrayValue?.compactMap(\.stringValue) else { return true }
            if !ids.isDisjoint(with:names) { return true }
        }
        for row in try db.rows("SELECT id FROM portfolio_runs" + range,args) {
            guard let id = row["id"]?.stringValue,
                  let names = try PortfolioOperation.snapshot(id).execute(db,scope:scope)["history"]?["names"]?.objectValue else { return true }
            if !ids.isDisjoint(with:names.keys) { return true }
        }
        return false
    }

    func experiment(_ action: DecisionExperiment.Action) throws -> JSONValue {
        let id: UUID
        switch action {
        case .prepare(let key),.failed(let key,_),.finish(let key,_,_): id = key
        }
        let args = scope + [id.uuidString]
        guard let row = try db.rows("SELECT document,result FROM decision_experiments WHERE client=? AND account=? AND experiment=?",args).first else {
            throw Self.missing
        }
        let lock = try NativeWorkspace.decode(row["document"]).decoded(DecisionExperiment.Lock.self)
        let trial = lock.trial
        switch action {
        case .prepare:
            if row["result"] != .null {
                let packed = try db.binaryPair("SELECT archive,archive FROM decision_experiments WHERE client=? AND account=? AND experiment=?",args).0
                let history = try JSONDecoder().decode(JSONValue.self,from:NativePerformance.unpack(packed))
                return .object(["lock":try .encoding(lock),"history":history,"result":try NativeWorkspace.decode(row["result"])])
            }
            guard now >= (try PortfolioHistory.parseDay(trial.end)).addingTimeInterval(54000) else {
                throw APIError.http(status:422,detail:"尚未到检验结束日收盘，请等待新增样本。")
            }
            let saved = try PortfolioOperation.snapshot(trial.run).execute(db,scope:scope)
            guard saved["hash"] == .text(lock.trainingHash), let history = saved["history"] else { throw Self.conflict }
            var config: Row = ["start":.text(trial.start),"end":.text(trial.end),"capital":.text(Money.decimalString(lock.capital)),
                               "symbols":.array(lock.symbols.map(JSONValue.text)), "label":.text("决策复验")]
            if let groups = history["groups"]?.arrayValue, !groups.isEmpty {
                config["groups"] = .array(groups.map { group in
                    if let board = group["catalog_board"] { return .object(["catalog_board":board]) }
                    return group
                })
            }
            guard var header = try PortfolioHistory.prepare(.object(config),db:db,scope:scope,now:now).objectValue else { throw Self.invalid }
            header["definition"] = history["definition"]
            header["ranking_policy"] = history["ranking_policy"]
            return .object(["lock":try .encoding(lock),"header":.object(header)])
        case .finish(_,var outcome,let archive):
            guard row["result"] == .null else { return try NativeWorkspace.decode(row["result"]) }
            guard now >= (try PortfolioHistory.parseDay(trial.end)).addingTimeInterval(54_000),
                  try PortfolioHistory.digest(NativePerformance.unpack(archive)) == .text(outcome.inputHash) else {
                throw Self.conflict
            }
            outcome.independent = try lock.prospective && !overlapping(lock)
            try db.rows("""
                UPDATE decision_experiments SET result=?1,archive=?5
                WHERE client=?2 AND account=?3 AND experiment=?4 AND result IS NULL
                """,[try Self.json(outcome)] + args,blobs:[archive])
            guard db.changes == 1 else { throw Self.conflict }
            return try .encoding(outcome)
        case .failed(_,let message):
            try db.rows("""
                UPDATE decision_experiments SET failures=json_insert(failures,'$[#]',?)
                WHERE client=? AND account=? AND experiment=? AND result IS NULL
                """,[stamp + " · " + String(message.prefix(300))] + args)
            return .null
        }
    }
}
