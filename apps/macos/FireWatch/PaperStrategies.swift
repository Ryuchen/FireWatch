import Foundation

struct PaperStrategies {
    typealias Row = [String: JSONValue]
    let db: WorkspaceDatabase
    let scope: [String]
    let at: Date
    let market: URL
    let missing = APIError.http(status: 404, detail: "找不到该账户的模拟策略或计划")
    let invalid = APIError.http(status: 422, detail: "请核对模拟策略、操作标识和版本。")
    let conflict = APIError.http(status: 409, detail: "模拟策略或委托已变化，请刷新核对后再操作。")
    private let fields = "seq,action,at,reason,orders,plans"
    var stamp: String { at.ISO8601Format(PortfolioHistory.stampFormat) }
    var today: String { at.ISO8601Format(PortfolioHistory.dayFormat) }

    enum Action {
        case events(String,String,String), orders(String,URLComponents), job(String)
        case prepare(String), enqueue(String), savePlan(String,JSONValue,JSONValue)
        case quoteScope(String,String,Bool), match(String,String,Bool,[String:Quote])
        case list, deploy, performance(String), controls(String?), change, plans(String, String?), cancel(String,String,String)

        init?(_ path: String, method: String) {
            guard path.hasPrefix("/api/paper/strategies"), let url = URLComponents(string: path) else { return nil }
            let parts = url.path.split(separator: "/").map(String.init)
            guard parts.prefix(3) == ["api","paper","strategies"], ["GET","POST"].contains(method) else { return nil }
            if parts.count == 3 { self = method == "GET" ? .list : .deploy }
            else if parts.count == 4 && parts[3] == "controls" {
                self = method == "GET" ? .controls(url.queryItems?.first { $0.name == "before" }?.value) : .change
            } else if method == "GET", parts.count == 9, parts[4] == "plans", parts[6] == "orders", parts[8] == "events" {
                self = .events(parts[3],parts[5],parts[7])
            } else if method == "GET", parts.count == 5, parts[4] == "orders" {
                self = .orders(parts[3],url)
            } else if method == "GET", parts.count == 5, parts[4] == "plan-status" {
                self = .job(parts[3])
            } else if method == "GET", parts.count == 5, parts[4] == "performance" {
                self = .performance(parts[3])
            } else if method == "GET", [5,6].contains(parts.count), parts[4] == "plans" {
                self = .plans(parts[3], parts.count == 6 ? parts[5] : nil)
            } else if method == "POST", parts.count == 5, parts[4] == "plans" {
                self = .prepare(parts[3])
            } else if method == "POST", parts.count == 7, parts[4] == "plans", ["preview","execute"].contains(parts[6]) {
                self = .quoteScope(parts[3],parts[5],parts[6] == "preview")
            } else if method == "POST", parts.count == 9, parts[4] == "plans", parts[6] == "orders", parts[8] == "cancel" {
                self = .cancel(parts[3],parts[5],parts[7])
            } else { return nil }
        }
    }

    func execute(_ action: Action, input: JSONValue?) throws -> JSONValue {
        switch action {
        case .job(let strategy): return try jobStatus(strategy)
        case .events(let strategy,let id,let order): return try events(strategy,planID:id,order:order)
        case .orders(let strategy,let url): return try orderHistory(strategy,url:url)
        case .prepare(let strategy): return try preparation(strategy)
        case .enqueue(let strategy): return try enqueue(strategy)
        case .savePlan(let strategy,let expected,let payload): return try savePlan(strategy,expected:expected,payload:payload)
        case .quoteScope(let strategy,let id,let preview): return try opening(strategy,id,preview:preview,input:input,quotes:nil)
        case .match(let strategy,let id,let preview,let quotes): return try opening(strategy,id,preview:preview,input:input,quotes:quotes)
        case .list:
            let rows = try db.rows("SELECT * FROM paper_strategies WHERE client=? AND account=? ORDER BY rowid DESC", scope)
            return .array(try rows.map { try describe($0, includeNull: true) })
        case .performance(let strategy):
            try own(strategy)
            return try performance(strategy)
        case .deploy: return try deploy(input)
        case .controls(let cursor): return try controls(cursor)
        case .change: return try change(input)
        case .plans(let strategy, let id):
            try own(strategy)
            if let id { return try describePlan(plan(strategy,id)) }
            let rows = try db.rows("SELECT * FROM paper_strategy_plans WHERE strategy=? ORDER BY signal_day DESC LIMIT 20", [strategy])
            return .array(try rows.map(describePlan))
        case .cancel(let strategy, let id, let order):
            try own(strategy)
            let row = try plan(strategy,id)
            guard let latest = try db.rows("""
                SELECT state,data FROM paper_strategy_order_events WHERE plan=? AND order_id=? ORDER BY seq DESC LIMIT 1
                """, [id,order]).first else { throw missing }
            if latest["state"] == .text("cancelled") { return try describePlan(row) }
            let payload = try NativeWorkspace.decode(row["payload"])
            let current = payload["revision"] ?? .number(0)
            guard latest["state"] == .text("pending"), row["outcome"] == .null, !expired(row),
                  current == input?["revision"] || (payload["revision"] == nil && input?["revision"] == nil) else { throw conflict }
            try cancel(id, order: NativeWorkspace.decode(latest["data"]), reason: reason(input), event: nil)
            try revise(id, payload)
            return try describePlan(plan(strategy,id))
        }
    }

    func own(_ id: String) throws {
        guard try !db.rows("SELECT 1 FROM paper_strategies WHERE client=? AND account=? AND id=?", scope+[id]).isEmpty else { throw missing }
    }

    private func describe(_ row: Row, includeNull: Bool) throws -> JSONValue {
        var info = row.filter { ["id","run","variant","label","version"].contains($0.key) }
        let config = try NativeWorkspace.decode(row["config"])
        let spec = try NativeStrategy.spec(config["definition"]?["spec"] ?? .object([:]))
        let groups = config["groups"]?.arrayValue ?? []
        info["symbols"] = .number(Double(config["names"]?.objectValue?.count ?? 0))
        info["historical_groups"] = .number(Double(groups.filter { $0["catalog_board"] != nil }.count))
        info["sizing_rules"] = .object(spec["rules"]?.objectValue?.filter {
            ["position_pct","positions","reserve_pct"].contains($0.key) || $0.key.hasSuffix("_exposure_pct")
        } ?? [:])
        if let definition = config["definition"]?.objectValue {
            info["definition"] = .object(definition.filter { ["id","name","revision"].contains($0.key) })
        } else if includeNull { info["definition"] = .null }
        return .object(info)
    }

    private func deploy(_ input: JSONValue?) throws -> JSONValue {
        guard let id = input?["run"]?.stringValue, (1...64).contains(id.count),
              let variant = input?["variant"]?.stringValue, ["all","top"].contains(variant) else { throw invalid }
        let snapshot = try PortfolioOperation.snapshot(id).execute(db, scope: scope)
        guard let history = snapshot["history"], let names = history["names"], let report = snapshot["result"],
              snapshot["hash"] == report["input_hash"], history["definition"] == report["definition"] else { throw conflict }
        let spec = try NativeStrategy.spec(history["definition"]?["spec"] ?? .object([:]))
        guard history["definition"] == nil || spec["variant"] == .text(variant), let rules = spec["rules"]?.objectValue else { throw invalid }
        let groups = (history["groups"]?.arrayValue ?? []).map { value -> JSONValue in
            if let board = value["catalog_board"], let name = value["name"] { return .object(["catalog_board":board, "name":name]) }
            return value
        }
        let engine = groups.isEmpty ? 1 : groups.contains { $0["catalog_board"] != nil } ? 3 : 2
        let version = try PortfolioSimulation.version(history, engine: engine, spec: spec, top: variant == "top", walk: false, rules: rules)
        guard let key = version.stringValue, engine == report["engine"]?.intValue, report["variants"]?.arrayValue?.contains(where: {
            $0["id"] == .text(variant) && $0["strategy_version"] == version
        }) == true else { throw conflict }
        var config: Row = ["names": names, "groups": .array(groups)]
        config["definition"] = history["definition"]
        config["ranking_policy"] = history["ranking_policy"]
        let label = report["label"]?.stringValue ?? ""
        let args = [UUID().uuidString.lowercased()] + scope + [id,variant,label.isEmpty ? "A 股样本" : label,key,try json(.object(config))]
        try db.rows("""
            INSERT INTO paper_strategies(id,client,account,run,variant,label,version,config) VALUES(?,?,?,?,?,?,?,?)
            ON CONFLICT(client,account,run,variant) DO NOTHING
            """, args)
        guard let row = try db.rows("SELECT * FROM paper_strategies WHERE client=? AND account=? AND run=? AND variant=?",
                                    scope + [id,variant]).first else { throw missing }
        return try describe(row, includeNull: false)
    }

    func json(_ value: JSONValue) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }

    func plan(_ strategy: String, _ id: String) throws -> Row {
        guard let row = try db.rows("SELECT * FROM paper_strategy_plans WHERE strategy=? AND id=?", [strategy,id]).first else { throw missing }
        return row
    }

    private func expired(_ row: Row) -> Bool {
        guard let day = row["execution_day"]?.stringValue else { return true }
        return stamp >= day + "T09:45:00+08:00"
    }

    func orders(_ id: String, _ payload: JSONValue) throws -> ([JSONValue],[JSONValue]) {
        let cancelled = try db.rows("SELECT data FROM paper_strategy_order_events WHERE plan=? AND state='cancelled' ORDER BY seq",
                                    [id]).map { try NativeWorkspace.decode($0["data"]) }
        let keys = Set(cancelled.compactMap { $0["id"]?.stringValue })
        guard let orders = payload["orders"]?.arrayValue else { throw APIError.invalidResponse }
        return (orders.filter { !keys.contains($0["id"]?.stringValue ?? "") },cancelled)
    }

    func describePlan(_ row: Row) throws -> JSONValue {
        let payload = try NativeWorkspace.decode(row["payload"])
        guard var data = payload.objectValue, let id = row["id"]?.stringValue else { throw APIError.invalidResponse }
        let (active,cancelled) = try orders(id,payload)
        let open = row["outcome"] == .null
        let allCancelled = !cancelled.isEmpty && active.isEmpty
        for key in ["id","signal_day","execution_day","executed_at"] { data[key] = row[key] }
        data["orders"] = .array(active + cancelled)
        data["outcome"] = open ? .null : try NativeWorkspace.decode(row["outcome"])
        data["all_cancelled"] = .bool(allCancelled)
        data["can_cancel"] = .bool(open && !expired(row) && !active.isEmpty)
        data["can_execute"] = .bool(open && !allCancelled && row["execution_day"] == .text(today) && !expired(row) && stamp >= today+"T09:30:00+08:00")
        data["expired"] = .bool(open && !allCancelled && expired(row))
        return .object(data)
    }

    private struct Pending {
        let id: String
        let payload: JSONValue
        let active: [JSONValue]
        var buys: Int { active.filter { $0["side"] == .text("buy") }.count }
    }

    private func pending() throws -> [Pending] {
        let rows = try db.rows("""
            SELECT p.id,p.execution_day,p.payload FROM paper_strategy_plans p JOIN paper_strategies s ON s.id=p.strategy
            WHERE s.client=? AND s.account=? AND p.outcome IS NULL AND p.execution_day>=? ORDER BY p.id
            """, scope + [today])
        return try rows.compactMap { row in
            guard !expired(row), let id = row["id"]?.stringValue else { return nil }
            let payload = try NativeWorkspace.decode(row["payload"])
            let (active,_) = try orders(id,payload)
            return active.isEmpty ? nil : Pending(id: id, payload: payload, active: active)
        }
    }

    private func pendingKey(_ plans: [Pending]) throws -> JSONValue {
        let entries = try plans.map { plan -> JSONValue in
            let ids = try plan.active.map { order -> JSONValue in
                guard let id = order["id"]?.stringValue else { throw APIError.invalidResponse }
                return .text(id)
            }
            return .array([.text(plan.id), plan.payload["revision"] ?? .number(0), .array(ids)])
        }
        return try PortfolioHistory.digest(PortfolioHistory.encoded(.array(entries)))
    }

    func revisions() throws -> (JSONValue,JSONValue) {
        let revision = try db.rows("""
            SELECT COALESCE(MAX(seq),0) AS revision FROM paper_strategy_control_events WHERE client=? AND account=?
            """, scope).first?["revision"] ?? .number(0)
        let last = try db.rows("""
            SELECT seq,action FROM paper_strategy_control_events WHERE client=? AND account=?
            AND action IN ('pause','resume') ORDER BY seq DESC LIMIT 1
            """, scope).first
        return (revision, last?["action"] == .text("pause") ? last?["seq"] ?? .null : .null)
    }

    private func controls(_ cursor: String?) throws -> JSONValue {
        if let cursor, (Int(cursor) ?? 0) <= 0 { throw invalid }
        let plans = try pending(), (revision,paused) = try revisions()
        let rows = try db.rows("""
            SELECT \(fields) FROM paper_strategy_control_events WHERE client=? AND account=?
            AND (?3='' OR seq<?3) ORDER BY seq DESC LIMIT 21
            """, scope + [cursor ?? ""])
        let before = rows.count > 20 ? rows[19]["seq"] ?? .null : .null
        return .object(["paused_by": paused, "revision": revision, "pending_key": try pendingKey(plans),
                        "plans": .number(Double(plans.count)), "orders": .number(Double(plans.reduce(0) { $0+$1.active.count })),
                        "events": .array(rows.prefix(20).map(JSONValue.object)), "next_before": before])
    }

    private func reason(_ input: JSONValue?) throws -> String {
        guard let reason = (input?["reason"] ?? .text("")).stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              reason.unicodeScalars.count <= 160 else { throw invalid }
        return reason
    }

    private func change(_ input: JSONValue?) throws -> JSONValue {
        guard let key = input?["request_id"]?.stringValue, key.wholeMatch(of: NativeWorkspace.uuidV4) != nil,
              let action = input?["action"]?.stringValue, ["pause","resume","cancel_pending"].contains(action),
              input?["revision"]?.intValue != nil else { throw invalid }
        let note = try reason(input)
        if let prior = try db.rows("SELECT \(fields) FROM paper_strategy_control_events WHERE client=? AND account=? AND request=?",
                                   scope + [key]).first {
            guard prior["action"] == .text(action), prior["reason"] == .text(note) else { throw conflict }
            return .object(prior)
        }
        let (revision,paused) = try revisions()
        guard revision == input?["revision"] else { throw conflict }
        var plans = try pending()
        let cancelAll = action == "cancel_pending"
        if cancelAll {
            guard !plans.isEmpty, try pendingKey(plans) == input?["pending_key"] else { throw conflict }
        } else {
            guard (paused == .null) == (action == "pause") else { throw conflict }
            plans = plans.filter { $0.buys > 0 }
        }
        let count = plans.reduce(0) { $0 + (cancelAll ? $1.active.count : $1.buys) }
        let event = try db.rows("""
            INSERT INTO paper_strategy_control_events(client,account,request,action,at,reason,orders,plans)
            VALUES(?,?,?,?,?,?,?,?) RETURNING \(fields)
            """, scope + [key,action,stamp,note,String(count),String(plans.count)]).first
        guard let event, let seq = event["seq"] else { throw APIError.invalidResponse }
        for plan in plans {
            if cancelAll {
                for order in plan.active { try cancel(plan.id, order: order, reason: note.isEmpty ? "账户批量撤单" : note, event: seq) }
            }
            try revise(plan.id, plan.payload)
        }
        return .object(event)
    }

    private func revise(_ id: String, _ payload: JSONValue) throws {
        guard var row = payload.objectValue, let revision = (row["revision"] ?? .number(0)).intValue,
              (0..<Int.max).contains(revision) else { throw APIError.invalidResponse }
        row["revision"] = .number(Double(revision+1))
        try db.rows("UPDATE paper_strategy_plans SET payload=? WHERE id=?", [try json(.object(row)),id])
    }

    private func cancel(_ id: String, order: JSONValue, reason: String, event: JSONValue?) throws {
        guard var data = order.objectValue, let key = order["id"]?.stringValue, let symbol = order["symbol"]?.stringValue,
              let side = order["side"]?.stringValue else { throw APIError.invalidResponse }
        data["state"] = .text("cancelled")
        data["cancelled_at"] = .text(stamp)
        data["cancel_reason"] = .text(reason)
        data["control_id"] = event
        try db.rows("""
            INSERT INTO paper_strategy_order_events(plan,order_id,symbol,side,state,at,data)
            VALUES(?,?,?,?,'cancelled',?,?)
            """, [id,key,symbol,side,stamp,try json(.object(data))])
    }
}
