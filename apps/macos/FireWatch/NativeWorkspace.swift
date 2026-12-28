import CryptoKit
import Foundation

/// Only the bundled app owns these files. Remote and development clients keep the server contract.
struct NativeWorkspace: Sendable {
    let database: URL

    enum Operation {
        case session, logout, symbols(String), reference(String), portfolios, agent(NativeAgent)
        case preferences, models(String?), skills(NativeSkills)
        case strategy(PaperStrategies.Action), decisions(preview: Bool, quotes: [String:Quote], reports: [String:String] = [:]), decisionScan(DecisionScan)
        case reviewRuns(DecisionRef, UUID)
        case trial(DecisionExperiment.Action)
        case decisionVersion(DecisionRef)
        case evolution(NativeEvolution), ledger(NativeLedger.Request, [String:Quote])
        case portfolio(PortfolioOperation), history(ResearchHistory), paper(NativePaper.Action)
        case document(String), saveAccount(String?), fees(String), watch(String, String)

        init?(_ path: String, method: String) {
            if let request = NativeLedger.Request(path, method: method) {
                self = .ledger(request, [:])
                return
            }
            if let evolution = NativeEvolution(path, method: method) {
                self = .evolution(evolution)
                return
            }
            if let agent = NativeAgent(path: path, method: method) {
                self = .agent(agent)
                return
            }
            if let strategy = PaperStrategies.Action(path, method: method) {
                self = .strategy(strategy)
                return
            }
            if let paper = NativePaper.Action(path: path, method: method) {
                self = .paper(paper)
                return
            }
            if let history = ResearchHistory(path: path, method: method) {
                self = .history(history)
                return
            }
            if method == "GET" && (path == "/api/symbols/search" || path.hasPrefix("/api/symbols/search?"))
                || method == "POST" && path == "/api/symbols/resolve" { self = .symbols(path); return }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            switch (method, path) {
            case ("GET", "/api/decisions"), ("POST", "/api/decisions"): self = .decisions(preview:false,quotes:[:])
            case ("POST", "/api/decisions/preview"): self = .decisions(preview:true,quotes:[:])
            case ("GET", "/api/model-settings"), ("PUT", "/api/model-settings"): self = .models(nil)
            case ("GET", "/api/research-catalog"): self = .skills(.catalog)
            case ("GET", "/api/agent/skills"): self = .skills(.list)
            case ("GET", "/api/identity/session"): self = .session
            case ("POST", "/api/identity/logout"): self = .logout
            case ("GET", "/api/identity/portfolios"), ("PUT", "/api/identity/portfolios"): self = .portfolios
            case ("POST", "/api/identity/accounts"): self = .saveAccount(nil)
            default:
                if parts.count == 5, parts[0...3] == ["", "api", "model-settings", "active"], method == "PUT" {
                    self = .models(parts[4])
                    return
                }
                if parts.count == 5, parts[0...3] == ["", "api", "agent", "skills"] {
                    switch method {
                    case "DELETE": self = .skills(.remove(parts[4]))
                    case "GET": self = .skills(.read(parts[4]))
                    default: return nil
                    }
                    return
                }
                if parts.count == 4, parts[0...2] == ["", "api", "workspace-docs"],
                   ["GET", "PUT", "DELETE"].contains(method) {
                    self = .document(parts[3])
                    return
                }
                guard parts.count >= 5, parts[0...3] == ["", "api", "identity", "accounts"] else { return nil }
                if parts.count == 5, method == "PUT" { self = .saveAccount(parts[4]) }
                else if parts.count == 6, parts[5] == "reference", method == "GET" { self = .reference(parts[4]) }
                else if parts.count == 6, parts[5] == "fees", method == "PUT" { self = .fees(parts[4]) }
                else if parts.count == 7, parts[5] == "watch", ["PUT", "DELETE"].contains(method) {
                    self = .watch(parts[4], parts[6])
                } else { return nil }
            }
        }
    }

    func execute(_ operation: Operation, method: String, body: JSONValue?, account: String?,
                 client: String, token: String?) throws -> JSONValue {
        let write = method != "GET"
        let db = try WorkspaceDatabase(file: database, write: write)
        return try db.transaction(write: write) {
            let digest = token.map { Data(SHA256.hash(data: Data($0.utf8))) }
            var user: [String: JSONValue]?
            if let digest {
                user = try db.rows("""
                    SELECT u.id,u.username FROM sessions s JOIN users u ON s.user=u.id
                    WHERE s.expires>unixepoch() AND s.token=?
                    """, blobs: [digest]).first
            }
            let id = user?["id"]?.stringValue
            if case .logout = operation {
                if let id, client != "user:" + id {
                    throw APIError.http(status: 409, detail: "登录用户已变化，请刷新工作台")
                }
                if let digest { try db.rows("DELETE FROM sessions WHERE token=?", blobs: [digest]) }
                return .object(["ok": .bool(true)])
            }
            if case .session = operation {
                guard let id, let user else { return .object(["user": .null, "accounts": .array([])]) }
                let accounts = try db.rows("SELECT id FROM brokerage_accounts WHERE user=? ORDER BY rowid", [id])
                return .object(["user": .object(user), "accounts": .array(try accounts.map {
                    guard let key = $0["id"]?.stringValue else { throw APIError.invalidResponse }
                    return try db.describe(key, user: id)
                })])
            }
            if let id {
                guard client == "user:" + id else { throw APIError.http(status: 409, detail: "登录用户已变化，请刷新工作台") }
            } else if token != nil || client.hasPrefix("user:") { throw APIError.unauthorized }

            switch operation {
            case .symbols(let path): return try PortfolioHistory.symbols(path, body: body, db: db)
            case .preferences: return id.map(JSONValue.text) ?? .null
            case .models(let activate):
                var models = try NativeModels(directory: database.deletingLastPathComponent(), owner: id)
                return try method == "GET" ? models.summary() : models.save(body, activate: activate)
            case .skills(let action): return try action.execute(db, owner: id ?? "")
            case .agent(let action): return try action.execute(db: db, owner: id, body: body)
            case .ledger(let request, let quotes):
                guard let id, account == nil || account == request.account else { throw APIError.unauthorized }
                let ledger = NativeLedger(db: db, account: request.account, user: id, quotes: quotes)
                return try ledger.execute(request.action, body: body, market: marketURL)
            case .evolution, .history, .paper, .portfolio, .strategy, .decisions, .decisionScan, .trial, .decisionVersion, .reviewRuns:
                guard let account else { throw APIError.http(status: 422, detail: "缺少证券账户") }
                let registered = try db.rows("SELECT user FROM brokerage_accounts WHERE id=?", [account]).first
                if let id {
                    guard registered?["user"] == .text(id) else { throw Self.missing }
                } else {
                    guard registered == nil else { throw APIError.unauthorized }
                    guard client.wholeMatch(of: Self.uuidV4) != nil, (1...100).contains(account.count) else {
                        throw APIError.http(status: 400, detail: "工作区空间标识无效")
                    }
                }
                if case .decisionVersion(let ref) = operation {
                    return try .encoding(NativeDecision(db: db, scope: [client, account]).document(ref))
                }
                if case .reviewRuns(let ref,let request) = operation {
                    let targets = try db.rows("""
                        SELECT target FROM decision_links WHERE client=? AND account=? AND id=? AND revision=?
                        AND kind='backtest' AND removed IS NULL AND NOT EXISTS(
                            SELECT 1 FROM decision_receipts WHERE client=?1 AND account=?2 AND request=?5)
                        """,[client,account,ref.id,String(ref.revision),request.uuidString])
                    return .array(targets.compactMap { $0["target"] })
                }
                if case .decisions(let preview,let quotes,let reports) = operation {
                    let service = NativeDecision(db:db,scope:[client,account],quotes:quotes,reports:reports)
                    if preview {
                        guard var plan = try body?.decoded(DecisionPlan.self) else { throw NativeDecision.invalid }
                        plan.symbol = try MarketSymbol.normalize(plan.symbol)
                        try plan.validate(publish:false,previous:0,now:Date())
                        return try .encoding(service.preview(plan))
                    }
                    return try service.execute(write:write,body:body)
                }
                if case .decisionScan(let action) = operation {
                    return try NativeDecision(db: db, scope: [client,account]).scan(action)
                }
                if case .trial(let action) = operation {
                    return try NativeDecision(db:db,scope:[client,account]).experiment(action)
                }
                if case .evolution(let action) = operation {
                    return try action.execute(db, workspace: self, scope: [client,account], owner: id, body: body)
                }
                if case .strategy(let action) = operation {
                    return try PaperStrategies(db: db, scope: [client,account], at: Date(), market: marketURL).execute(action, input: body)
                }
                if case .portfolio(let action) = operation {
                    return try action.execute(db, scope: [client, account])
                }
                if case .history(let history) = operation {
                    return try history.execute(db: db, owner: client, account: account, body: method == "GET" ? nil : body ?? .object([:]))
                }
                guard case .paper(let action) = operation else { throw APIError.invalidResponse }
                return try NativePaper(db: db, owner: client, account: account).execute(action, body: body)
            case .document(let key):
                let account = account ?? "default"
                let registered = try db.rows("SELECT user FROM brokerage_accounts WHERE id=?", [account]).first
                if let registered {
                    guard let id else { throw APIError.unauthorized }
                    guard registered["user"] == .text(id) else { throw Self.missing }
                }
                let owner: String
                if let id { owner = "user:" + id }
                else if client == "local-workspace" || client.lowercased().wholeMatch(of: Self.uuidV4) != nil {
                    owner = "guest:" + client.lowercased()
                } else { throw APIError.http(status: 400, detail: "工作区空间标识无效") }
                return try db.document(key, account: account, owner: owner, method: method, body: body)
            case .reference(let key):
                guard let id else { throw APIError.unauthorized }
                guard try !db.rows("SELECT 1 FROM brokerage_accounts WHERE user=? AND id=?", [id,key]).isEmpty else {
                    throw Self.missing
                }
                guard let row = try db.rows("SELECT payload FROM brokerage_reference WHERE account=?", [key]).first else {
                    throw APIError.http(status: 404, detail: "该账户暂无导入快照")
                }
                return try Self.decode(row["payload"])
            case .portfolios:
                guard let account = method == "PUT" ? body?["account"]?.stringValue : account, (1...80).contains(account.unicodeScalars.count) else {
                    throw APIError.http(status: 422, detail: "证券账户标识无效")
                }
                let scope = [id.map { "user:" + $0 } ?? "local-workspace", account]
                if method == "PUT" { try db.replacePortfolios(body, scope: scope) }
                let rows = try db.rows("""
                    SELECT id,name,stocks FROM research_portfolios WHERE owner=? AND account=? ORDER BY rowid
                    """, scope)
                return .object(["portfolios": .array(try rows.map { row in
                    var item = row
                    item["stocks"] = try Self.decode(row["stocks"])
                    return .object(item)
                })])
            case .saveAccount, .fees, .watch:
                guard let id else { throw APIError.unauthorized }
                return try db.updateAccount(operation, user: id, method: method, body: body)
            case .session, .logout: throw APIError.invalidResponse
            }
        }
    }

    static var uuidV4: Regex<Substring> { /[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}/ }
    static let missing = APIError.http(status: 404, detail: "找不到该证券账户")

    static var resources: Bundle {
        #if SWIFT_PACKAGE
        return Bundle.module
        #else
        return Bundle.main
        #endif
    }

    static func resource(_ name: String) throws -> [String: JSONValue] {
        guard let url = resources.url(forResource: name, withExtension: "json") else { throw APIError.invalidResponse }
        var catalog = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: url))
        if name == "ResearchCatalog", let years = catalog["holidays"]?.objectValue {
            catalog["holidays"] = ExchangeCalendar.merged(years)
        }
        return catalog
    }

    static func decode(_ value: JSONValue?) throws -> JSONValue {
        guard let text = value?.stringValue, let result = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else {
            throw APIError.invalidResponse
        }
        return result
    }
}

private extension WorkspaceDatabase {
    func replacePortfolios(_ input: JSONValue?, scope: [String]) throws {
        let invalid = APIError.http(status: 422, detail: "请核对组合名称、唯一标识和股票列表。最多 40 个组合，每组最多 50 只股票。")
        guard let input, try JSONEncoder().encode(input).count <= 200000,
              let groups = input["portfolios"]?.arrayValue, groups.count <= 40 else { throw invalid }
        var ids = Set<String>()
        var rows = [[String]]()
        for group in groups {
            guard let id = group["id"]?.stringValue, id.wholeMatch(of: /[A-Za-z0-9_-]{1,80}/) != nil, ids.insert(id).inserted,
                  let name = group["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  (1...80).contains(name.unicodeScalars.count),
                  let items = (group["stocks"] ?? .array([])).arrayValue, items.count <= 50 else { throw invalid }
            var symbols = Set<String>()
            var stocks = [JSONValue]()
            for item in items {
                guard let raw = item["symbol"]?.stringValue, let symbol = try? MarketSymbol.normalize(raw) else { throw invalid }
                guard symbols.insert(symbol).inserted else { continue }
                let title = item["name"]?.stringValue ?? ""
                let sector = item["sector"]?.stringValue ?? ""
                stocks.append(.object(["symbol": .text(symbol),
                                       "name": .text(title.isEmpty ? symbol : String(title.unicodeScalars.prefix(120))),
                                       "sector": .text(String(sector.unicodeScalars.prefix(64)))]))
            }
            rows.append(scope + [id, name, String(decoding: try JSONEncoder().encode(stocks), as: UTF8.self)])
        }
        try self.rows("DELETE FROM research_portfolios WHERE owner=? AND account=?", scope)
        for row in rows {
            try self.rows("INSERT INTO research_portfolios(owner,account,id,name,stocks) VALUES(?,?,?,?,?)", row)
        }
    }

}

extension WorkspaceDatabase {
    func document(_ key: String, account: String, owner: String, method: String, body: JSONValue?) throws -> JSONValue {
        guard key.wholeMatch(of: /[A-Za-z0-9_.:-]{1,160}/) != nil else {
            throw APIError.http(status: 422, detail: "文档标识无效")
        }
        let args = [owner, account, key]
        if method == "DELETE" {
            try rows("DELETE FROM workspace_documents WHERE owner=? AND account=? AND doc_key=?", args)
            return .object(["ok": .bool(true)])
        }
        if method == "PUT" {
            guard let value = body?["value"] else { throw APIError.http(status: 422, detail: "缺少 value 字段") }
            let encoded = try JSONEncoder().encode(value)
            guard encoded.count <= 1_500_000 else { throw APIError.http(status: 413, detail: "工作区数据过大") }
            let timestamp = Date().ISO8601Format(.init(includingFractionalSeconds: true))
            try rows("""
                INSERT INTO workspace_documents(owner,account,doc_key,value,revision,updated_at) VALUES(?,?,?,?,1,?)
                ON CONFLICT(owner,account,doc_key) DO UPDATE SET value=excluded.value,
                revision=revision+1, updated_at=excluded.updated_at
                """, args + [String(decoding: encoded, as: UTF8.self), timestamp])
        }
        var result: [String: JSONValue] = ["key": .text(key), "revision": .number(0), "value": .null, "updated_at": .null]
        if let row = try rows("""
            SELECT value,revision,updated_at FROM workspace_documents WHERE owner=? AND account=? AND doc_key=?
            """, args).first {
            result["value"] = try NativeWorkspace.decode(row["value"])
            result["revision"] = row["revision"]
            result["updated_at"] = row["updated_at"]
        }
        return .object(result)
    }

    func describe(_ key: String, user: String) throws -> JSONValue {
        guard var item = try rows("""
            SELECT id,name,broker,buy_bps,sell_bps,minimum FROM brokerage_accounts WHERE user=? AND id=?
            """, [user, key]).first else { throw NativeWorkspace.missing }
        item["stocks"] = .array(try rows("SELECT symbol,name,sector FROM brokerage_watch WHERE account=? ORDER BY rowid",
                                         [key]).map(JSONValue.object))
        item["has_reference"] = .bool(try !rows("SELECT 1 FROM brokerage_reference WHERE account=?", [key]).isEmpty)
        return .object(item)
    }

}

private extension WorkspaceDatabase {
    func updateAccount(_ action: NativeWorkspace.Operation, user: String, method: String, body: JSONValue?) throws -> JSONValue {
        func label(_ raw: JSONValue?, _ limit: Int, _ name: String) throws -> String {
            let text = raw?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard (1...limit).contains(text.unicodeScalars.count) else {
                throw APIError.http(status: 422, detail: "请填写\(name)，最多 \(limit) 个字符")
            }
            return text
        }
        func check(_ key: String) throws {
            guard try !rows("SELECT 1 FROM brokerage_accounts WHERE id=? AND user=?", [key, user]).isEmpty else {
                throw NativeWorkspace.missing
            }
        }
        let key: String
        switch action {
        case .saveAccount(let original):
            let name = try label(body?["name"], 32, "账户名称")
            let broker = try label(body?["broker"], 64, "证券公司名称")
            key = original ?? UUID().uuidString.lowercased()
            let duplicates = try rows("SELECT 1 FROM brokerage_accounts WHERE user=? AND name=? AND id<>?", [user, name, key])
            guard duplicates.isEmpty else { throw APIError.http(status: 409, detail: "此账户名称已存在") }
            if original != nil {
                try check(key)
                try rows("UPDATE brokerage_accounts SET name=?,broker=? WHERE user=? AND id=?", [name, broker, user, key])
            } else {
                try rows("INSERT INTO brokerage_accounts(id,user,name,broker) VALUES(?,?,?,?)", [key, user, name, broker])
            }
            if body?["minimum"] != nil { try saveFees(body, key: key, user: user) }
        case .fees(let account):
            key = account
            try check(key)
            try saveFees(body, key: key, user: user)
        case .watch(let account, let ticker):
            key = account
            try check(key)
            let symbol = try MarketSymbol.normalize(ticker)
            if method == "DELETE" {
                try rows("DELETE FROM brokerage_watch WHERE account=? AND symbol=?", [key, symbol])
            } else {
                let name = try label(body?["name"] == nil || body?["name"] == .text("") ? .text(symbol) : body?["name"], 120, "股票名称")
                guard let sector = (body?["sector"] ?? .text("")).stringValue, sector.unicodeScalars.count <= 64 else {
                    throw APIError.http(status: 422, detail: "板块名称过长")
                }
                let count = try rows("SELECT count(*) AS n FROM brokerage_watch WHERE account=? AND symbol<>?", [key, symbol])
                guard let n = count.first?["n"]?.doubleValue, n < 80 else {
                    throw APIError.http(status: 409, detail: "每个账户最多保存 80 只自选股")
                }
                try rows("""
                    INSERT INTO brokerage_watch(account,symbol,name,sector) VALUES(?,?,?,?)
                    ON CONFLICT(account,symbol) DO UPDATE SET name=excluded.name,sector=excluded.sector
                    """, [key, symbol, name, sector])
            }
        default: throw APIError.invalidResponse
        }
        return try describe(key, user: user)
    }

    func saveFees(_ body: JSONValue?, key: String, user: String) throws {
        let invalid = APIError.http(status: 422, detail: "手续费率或最低费用超出范围")
        func rate(_ name: String) throws -> String {
            guard let value = body?[name]?.doubleValue, (0...10000).contains(value),
                  let decimal = Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")),
                  decimal.exponent >= -2 else { throw invalid }
            return String(value)
        }
        guard let minimum = body?["minimum"]?.doubleValue, (0...100_000_000).contains(minimum),
              minimum.rounded() == minimum else { throw invalid }
        try rows("UPDATE brokerage_accounts SET buy_bps=?,sell_bps=?,minimum=? WHERE id=? AND user=?",
                 [try rate("buy_bps"), try rate("sell_bps"), String(Int(minimum)), key, user])
    }
}
