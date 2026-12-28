import Foundation

enum NativeSchedule {
    private static let invalid = APIError.http(status: 422, detail: "请核对跟踪股票池、研究选项和计划时间。")
    private static let zone = NativeStrategy.zone
    private static func day(_ date: Date) -> String {
        date.ISO8601Format(.init(timeZone: zone).year().month().day())
    }
    private static func json(_ value: JSONValue) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    static func create(_ body: JSONValue?, db: WorkspaceDatabase, scope: [String]) throws -> String {
        let catalog = try NativeWorkspace.resource("ResearchCatalog")
        guard let skills = catalog["skills"]?.arrayValue, let skill = skills.first(where: { $0["accepts_dataset"] == .bool(true) }),
              body?["skill_version"] == skill["version"], var question = body?["question"]?.stringValue,
              (1...4000).contains(question.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count),
              let pool = body?["symbols"]?.arrayValue, (1...20).contains(pool.count),
              let last = body?["trading_date"]?.stringValue, last <= day(Date()),
              let stamp = try? Date(last, strategy: Date.ISO8601FormatStyle(timeZone: zone).year().month().day()),
              day(stamp) == last else { throw invalid }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first, first == "/" || first == "$" {
            let parts = trimmed.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
            let name = JSONValue.text(parts.first?.lowercased() ?? "")
            if let selected = skills.first(where: { $0["id"] == name || $0["aliases"]?.arrayValue?.contains(name) == true }) {
                guard selected["id"] == skill["id"], let prompt = skill["prompt"]?.stringValue else { throw invalid }
                question = parts.count == 1 ? prompt : parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let symbols = try pool.map { try MarketSymbol.normalize($0.stringValue ?? "") }
        guard Set(symbols).count == symbols.count, symbols.allSatisfy({ $0.wholeMatch(of: /(?:sh|sz|bj)[0-9]{6}/) != nil }),
              var sources = catalog["research"]?["sources"]?.objectValue else { throw invalid }
        if let raw = body?["sources"], raw != .null {
            guard let options = raw.objectValue, Set(options.keys).isSubset(of: sources.keys) else { throw invalid }
            sources.merge(options) { _, new in new }
        }
        guard sources["provider"] == .text("tencent"), case .bool = sources["quotes"], case .bool = sources["intraday"],
              sources["daily"] == .bool(true), let interval = sources["interval"]?.intValue, [1,3,5,10].contains(interval) else { throw invalid }
        let plan = try NativeStrategy.plan(body?["plan"])
        if plan["depth"] == .text("light") { sources["intraday"] = .bool(false) }
        let config = JSONValue.object(["question": .text(question), "symbols": .array(symbols.map(JSONValue.text)),
                                        "skill_version": skill["version"] ?? .null, "plan": plan, "sources": .object(sources)])
        let title = String(question.split(whereSeparator: \.isWhitespace).joined(separator: " ").unicodeScalars.prefix(64))
        let (schedule, next) = try ResearchHistory.nextRun(body, after: Date())
        guard let id = (body?["request_id"] ?? .text(UUID().uuidString.lowercased())).stringValue,
              id.wholeMatch(of: NativeWorkspace.uuidV4) != nil else { throw invalid }
        if let row = try db.rows("SELECT config,schedule FROM tracking_tasks WHERE id=? AND client=? AND account=?", [id] + scope).first {
            guard try NativeWorkspace.decode(row["config"]) == config, try NativeWorkspace.decode(row["schedule"]) == schedule else {
                throw APIError.http(status: 409, detail: "该请求编号已用于其他跟踪设置。")
            }
            return id
        }
        let args = [id] + scope + [title, try json(config), try json(schedule), String(next), last]
        try db.rows("""
            INSERT INTO tracking_tasks(id,client,account,title,config,schedule,next_at,last_date,created_at)
            VALUES(?,?,?,?,?,?,?,?,unixepoch())
            """, args)
        return id
    }

    static func hasCalendar(for now: Date) throws -> Bool {
        guard let years = try NativeWorkspace.resource("ResearchCatalog")["holidays"]?.objectValue else {
            throw APIError.invalidResponse
        }
        // Match the worker's 15-day lookahead. Only it refreshes the current exchange notice.
        return [now, now.addingTimeInterval(14 * 86400)].allSatisfy {
            years[String(day($0).prefix(4))] != nil
        }
    }

    static func watchlist(_ body:JSONValue?) throws -> (Bool,[JSONValue]) {
        guard let body, body.objectValue != nil, case .bool(let daily) = body["daily"] ?? .bool(true),
              let watch = (body["watch"] ?? .array([])).arrayValue, watch.count <= 20 else { throw invalid }
        var stocks = [JSONValue]()
        for ticker in watch {
            guard let raw = ticker.stringValue, raw.unicodeScalars.count <= 14 else { throw invalid }
            let symbol = JSONValue.text(try MarketSymbol.normalize(raw))
            if !stocks.contains(symbol) { stocks.append(symbol) }
        }
        return (daily,stocks)
    }

    static func station(_ body: JSONValue?, db: WorkspaceDatabase, scope: [String], now: Date = Date()) throws -> JSONValue {
        let catalog = try NativeWorkspace.resource("ResearchCatalog")
        guard let holidays = catalog["holidays"]?.objectValue, let boardNames = catalog["research"]?["sectors"]?.objectValue else {
            throw APIError.invalidResponse
        }
        func validClock(_ key: String) throws -> String {
            guard let value = body?[key]?.stringValue, value.wholeMatch(of: /(?:[01][0-9]|2[0-3]):[0-5][0-9]/) != nil else { throw invalid }
            return value
        }
        if let body {
            let pre = try validClock("pre"), post = try validClock("post")
            let (daily,stocks) = try watchlist(body)
            guard pre < "09:15", post > "15:00", case .bool(let enabled) = body["enabled"], !enabled || daily,
                  let boards = (body["boards"] ?? .array([])).arrayValue, boards.count <= boardNames.count else { throw invalid }
            var selected = [JSONValue]()
            for board in boards {
                guard let id = board.stringValue, boardNames[id] != nil else { throw invalid }
                if !selected.contains(board) { selected.append(board) }
            }
            guard try db.rows("SELECT 1 FROM station_deleted WHERE client=? AND account=?", scope).isEmpty else {
                throw APIError.http(status: 404, detail: "此账户已删除")
            }
            let input = try json(.object(["boards": .array(selected), "watch": .array(stocks), "daily": .bool(daily)]))
            let times = try json(.object(["pre": .text(pre), "post": .text(post)]))
            try db.rows("""
                INSERT INTO station_schedules(client,account,enabled,scope,times) VALUES(?,?,?,?,?)
                ON CONFLICT(client,account) DO UPDATE SET enabled=excluded.enabled,scope=excluded.scope,times=excluded.times
                """, scope + [enabled ? "1" : "0", input, times])
        }
        let row = try db.rows("SELECT enabled,scope,times FROM station_schedules WHERE client=? AND account=?", scope).first
        let enabled = row?["enabled"]?.boolValue == true
        let times = try row.map { try NativeWorkspace.decode($0["times"]) } ?? .object(["pre": .text("08:45"), "post": .text("16:30")])
        let saved = try row.map { try NativeWorkspace.decode($0["scope"]) } ?? .null
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var next: [String: JSONValue] = ["pre": .null, "post": .null], today = [String: JSONValue]()
        for attempt in try db.rows("SELECT kind,status FROM station_runs WHERE client=? AND account=? AND session_day=?", scope + [day(now)]) {
            if let kind = attempt["kind"]?.stringValue { today[kind] = attempt["status"] }
        }
        if enabled {
            for offset in 0..<15 {
                guard let date = calendar.date(byAdding: .day, value: offset, to: now),
                      let closed = holidays[String(day(date).prefix(4))]?.arrayValue else { break }
                if calendar.isDateInWeekend(date) || closed.contains(.text(day(date))) { continue }
                let hm = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
                if offset == 0, hm >= 555, today["pre"] != .text("done") { today["pre"] = .text("missed") }
                for kind in ["pre","post"] where next[kind] == .null {
                    guard let clock = times[kind]?.stringValue, let h = Int(clock.prefix(2)), let m = Int(clock.suffix(2)) else {
                        throw APIError.invalidResponse
                    }
                    if offset > 0 || h * 60 + m > hm { next[kind] = .text(day(date) + "T" + clock + "+08:00") }
                }
            }
        }
        return .object(["enabled": .bool(enabled), "times": times, "scope": saved, "next_at": .object(next), "today": .object(today),
                        "calendar_years": .array(holidays.keys.sorted().compactMap { Double($0).map(JSONValue.number) }),
                        "calendar_url": catalog["calendar_url"] ?? .null])
    }
}
