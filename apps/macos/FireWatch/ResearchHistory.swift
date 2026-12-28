import Foundation

enum ResearchHistory {
    case study(String, String), backtest(String), studies(String), backtests, definitions, publish, createTask, runTask(String), station, stationScope
    case briefInput(NativeBrief,String?), saveBrief(NativeBrief,JSONValue,JSONValue)
    case briefs(String?, String?), brief(String)
    case tasks, schedule(String), runs(String, String?), result(String, String)

    init?(path: String, method: String) {
        if path == "/api/research/portfolio-backtests/definitions", method == "POST" { self = .publish; return }
        if path == "/api/station/schedule/scope", method == "PUT" { self = .stationScope; return }
        if path == "/api/station/schedule", ["GET", "PUT"].contains(method) { self = .station; return }
        if method == "GET" {
            if path == "/api/research/portfolio-backtests" { self = .backtests; return }
            if path == "/api/research/portfolio-backtests/definitions" { self = .definitions; return }
        }
        if method == "GET", path.hasPrefix("/api/research/portfolio-backtests/") {
            let parts = path.split(separator: "/")
            if parts.count == 4 { self = .backtest(String(parts[3])); return }
            if parts.count == 6, parts[4] == "sensitivity" { self = .study(String(parts[3]), String(parts[5])); return }
            if parts.count == 5, parts[4] == "sensitivity" { self = .studies(String(parts[3])); return }
        }
        guard path.hasPrefix("/api/station/briefs") || path.hasPrefix("/api/tracking/tasks"),
              let url = URLComponents(string: path) else { return nil }
        let fields = url.path.split(separator: "/").map(String.init)
        func query(_ name: String) -> String? { url.queryItems?.first { $0.name == name }?.value }
        switch (method, url.path) {
        case ("GET", "/api/station/briefs"): self = .briefs(query("market"), query("before"))
        case ("GET", "/api/tracking/tasks"): self = .tasks
        case ("POST", "/api/tracking/tasks"): self = .createTask
        default:
            guard fields.count >= 4 else { return nil }
            if fields[1...2] == ["station", "briefs"], fields.count == 4, method == "GET" {
                self = .brief(fields[3])
            } else if fields[1...2] == ["tracking", "tasks"] {
                if method == "PATCH", fields.count == 4 { self = .schedule(fields[3]) }
                else if method == "POST", fields.count == 5, fields[4] == "runs" { self = .runTask(fields[3]) }
                else if method == "GET", fields.count == 5, fields[4] == "runs" { self = .runs(fields[3], query("before")) }
                else if method == "GET", fields.count == 6, fields[4] == "runs" { self = .result(fields[3], fields[5]) }
                else { return nil }
            } else { return nil }
        }
    }

    private static let runFields = "id,trigger,status,due_at,started_at,finished_at,trading_date,error,payload IS NOT NULL AS has_result"
    private static let zone = TimeZone(identifier: "Asia/Shanghai") ?? .gmt

    private static func stamp(_ epoch: JSONValue?) -> JSONValue {
        guard let seconds = epoch?.doubleValue else { return .null }
        return .text(Date(timeIntervalSince1970: seconds).ISO8601Format(.init(timeZoneSeparator: .colon, timeZone: zone)))
    }

    private static func run(_ row: [String: JSONValue]) -> JSONValue {
        var data = row
        data.removeValue(forKey: "payload")
        for key in ["due_at", "started_at", "finished_at"] { data[key] = stamp(data[key]) }
        data["has_result"] = .bool(row["has_result"]?.boolValue == true)
        return .object(data)
    }

    func execute(db: WorkspaceDatabase, owner: String, account: String, body: JSONValue?) throws -> JSONValue {
        let scope = [owner, account]
        func task(_ row: [String: JSONValue]) throws -> JSONValue {
            guard let key = row["id"]?.stringValue,
                  var data = try NativeWorkspace.decode(row["config"]).objectValue else { throw APIError.invalidResponse }
            let last = try db.rows("SELECT \(Self.runFields) FROM tracking_runs WHERE task=? ORDER BY id DESC LIMIT 1", [key])
            data["id"] = row["id"]
            data["title"] = row["title"]
            data["schedule"] = try NativeWorkspace.decode(row["schedule"])
            let enabled = row["enabled"]?.boolValue == true
            data["enabled"] = .bool(enabled)
            data["next_at"] = enabled ? Self.stamp(row["next_at"]) : .null
            data["last_run"] = last.first.map(Self.run) ?? .null
            return .object(data)
        }
        func owned(_ id: String) throws -> [String: JSONValue] {
            guard let row = try db.rows("SELECT * FROM tracking_tasks WHERE client=? AND account=? AND id=?", scope + [id]).first else {
                throw APIError.http(status: 404, detail: "未找到该账户下的跟踪任务")
            }
            return row
        }
        func page(_ sql: String, _ args: [String], cursor: String?, limit: Int, key: String,
                  transform: ([String: JSONValue]) -> JSONValue) throws -> JSONValue {
            var query = sql, params = args
            if let cursor {
                guard let id = Int64(cursor), id > 0 else { throw APIError.http(status: 422, detail: "无效的分页游标") }
                query += " AND id < ?"
                params.append(String(id))
            }
            let rows = try db.rows(query + " ORDER BY id DESC LIMIT \(limit + 1)", params)
            let next = rows.count > limit ? rows[limit - 1]["id"] : nil
            return .object([key: .array(rows.prefix(limit).map(transform)), "before": next ?? .null])
        }

        switch self {
        case .publish: return try NativeStrategy.publish(body, db: db, scope: scope)
        case .stationScope:
            let (daily,stocks) = try NativeSchedule.watchlist(body)
            if let row = try db.rows("SELECT scope FROM station_schedules WHERE client=? AND account=?",scope).first {
                guard var values = try NativeWorkspace.decode(row["scope"]).objectValue else { throw APIError.invalidResponse }
                values["daily"] = .bool(daily)
                values["watch"] = .array(stocks)
                let text = String(decoding:try JSONEncoder().encode(values),as:UTF8.self)
                try db.rows("UPDATE station_schedules SET scope=? WHERE client=? AND account=?",[text]+scope)
            }
            return .object(["ok":.bool(true)])
        case .station: return try NativeSchedule.station(body, db: db, scope: scope)
        case .createTask:
            let id = try NativeSchedule.create(body, db: db, scope: scope)
            return try task(owned(id))
        case .runTask(let id):
            let row = try owned(id)
            guard try db.rows("SELECT 1 FROM tracking_runs WHERE task=? AND status IN ('queued','running')", [id]).isEmpty else {
                throw APIError.http(status: 409, detail: "该任务已有一次运行正在排队或取数")
            }
            try db.rows("INSERT INTO tracking_runs(task,trigger,status,due_at) VALUES(?,'manual','queued',unixepoch())", [id])
            return try task(row)
        case .study(let run, let id): return try PortfolioOperation.study(run, id).execute(db, scope: scope)
        case .backtest(let id): return try db.archivedRun(scope + [id])
        case .studies(let id):
            guard try !db.rows("SELECT 1 FROM portfolio_runs WHERE client=? AND account=? AND id=?", scope + [id]).isEmpty else {
                throw APIError.http(status: 404, detail: "找不到回测记录")
            }
            let rows = try db.rows("SELECT id,created,config FROM portfolio_sensitivity WHERE run=? ORDER BY created DESC", [id])
            return .array(try rows.map { row in
                var item = row
                item["config"] = try NativeWorkspace.decode(row["config"])
                return .object(item)
            })
        case .backtests:
            let rows = try db.rows("""
                SELECT id,created,label,start,end,strategy_label FROM portfolio_runs
                WHERE client=? AND account=? ORDER BY created DESC LIMIT 50
                """, scope)
            return .array(rows.map(JSONValue.object))
        case .definitions:
            var catalog = try NativeWorkspace.resource("StrategyCatalog")
            let rows = try db.rows("SELECT document FROM strategy_definitions WHERE client=? AND account=? ORDER BY rowid DESC", scope)
            catalog["versions"] = .array(try rows.map { try NativeWorkspace.decode($0["document"]) })
            return .object(catalog)
        case .briefInput(let brief,let day): return try brief.snapshot(db,scope:scope,day:day)
        case .saveBrief(let brief,let snapshot,let report): return try brief.save(report,against:snapshot,db:db,scope:scope)
        case .briefs(let market, let cursor):
            var sql = "SELECT id,kind,session_day,origin,created_at FROM station_reports WHERE client=? AND account=?"
            if market != nil { sql += " AND coalesce(json_extract(report,'$.market'),'CN')=?" }
            return try page(sql, scope + [market].compactMap { $0 }, cursor: cursor, limit: 20, key: "reports", transform: JSONValue.object)
        case .brief(let id):
            guard let number = Int64(id), number > 0,
                  let row = try db.rows("SELECT id,report FROM station_reports WHERE client=? AND account=? AND id=?", scope + [id]).first else {
                throw APIError.http(status: 404, detail: "当前账户找不到该报告")
            }
            guard var report = try NativeWorkspace.decode(row["report"]).objectValue else { throw APIError.invalidResponse }
            report["id"] = row["id"]
            return .object(report)
        case .tasks:
            let rows = try db.rows("SELECT * FROM tracking_tasks WHERE client=? AND account=? ORDER BY created_at DESC,rowid DESC", scope)
            return .array(try rows.map(task))
        case .runs(let id, let cursor):
            _ = try owned(id)
            return try page("SELECT \(Self.runFields) FROM tracking_runs WHERE task=?", [id], cursor: cursor,
                            limit: 15, key: "runs", transform: Self.run)
        case .result(let id, let runID):
            let entry = try owned(id)
            guard let row = try db.rows("SELECT \(Self.runFields),payload FROM tracking_runs WHERE task=? AND id=?", [id, runID]).first else {
                throw APIError.http(status: 404, detail: "未找到该次跟踪运行")
            }
            let payload = row["payload"] == .null ? JSONValue.null : try NativeWorkspace.decode(row["payload"])
            return .object(["task": try task(entry), "run": Self.run(row), "result": payload])
        case .schedule(let id):
            let row = try owned(id)
            let enabled: Bool
            if let raw = body?["enabled"] {
                guard case .bool(let value) = raw else { throw APIError.http(status: 422, detail: "任务状态必须为开启或暂停") }
                enabled = value
            } else { enabled = row["enabled"]?.boolValue == true }
            let input = try body?["frequency"] == nil ? NativeWorkspace.decode(row["schedule"]) : body
            let (schedule, next) = try Self.nextRun(input, after: Date())
            let text = String(decoding: try JSONEncoder().encode(schedule), as: UTF8.self)
            try db.rows("UPDATE tracking_tasks SET enabled=?,schedule=?,next_at=? WHERE client=? AND account=? AND id=?",
                        [enabled ? "1" : "0", text, String(next)] + scope + [id])
            return try task(owned(id))
        }
    }

    static func nextRun(_ input: JSONValue?, after now: Date) throws -> (JSONValue, Int64) {
        guard let time = input?["time"]?.stringValue,
              time.wholeMatch(of: /(?:[01][0-9]|2[0-3]):[0-5][0-9]/) != nil,
              let hour = Int(time.prefix(2)), let minute = Int(time.suffix(2)),
              let frequency = input?["frequency"]?.stringValue, ["weekly", "weekdays"].contains(frequency) else {
            throw APIError.http(status: 422, detail: "请选择有效的运行频率和时间")
        }
        let weekday = frequency == "weekly" ? input?["weekday"]?.doubleValue : nil
        if frequency == "weekly", weekday.map({ $0.rounded() == $0 && (0...4).contains($0) }) != true {
            throw APIError.http(status: 422, detail: "请选择每周运行的星期")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        for i in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: i, to: now),
                  let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), date > now else { continue }
            let index = calendar.component(.weekday, from: day) - 2
            guard (0...4).contains(index), weekday == nil || Double(index) == weekday else { continue }
            let schedule = JSONValue.object(["frequency": .text(frequency), "time": .text(time),
                                             "weekday": weekday.map(JSONValue.number) ?? .null])
            return (schedule, Int64(date.timeIntervalSince1970))
        }
        throw APIError.http(status: 422, detail: "无法计算下一次运行时间")
    }
}
