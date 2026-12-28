import Foundation
import OSLog

struct NativeTracking: Sendable {
    let workspace: NativeWorkspace
    let feed: NativeFeed
    private let log = Logger(subsystem: "FireWatch", category: "tracking")

    struct Job: Sendable {
        let task: String
        let id: Int
        let lease: Int
        let config: JSONValue
        let previous: String
    }

    func claim(at date: Date) throws -> Job? {
        let db = try WorkspaceDatabase(file: workspace.database, write: true)
        let now = Int(date.timeIntervalSince1970), lease = now + 120
        return try db.transaction(write: true) {
            try db.rows("""
                UPDATE tracking_runs SET status='interrupted',finished_at=?1,error='跟踪任务曾中断，可立即重跑。'
                WHERE status='running' AND lease_until<=?1
                """, [String(now)])
            let next = try db.rows("""
                SELECT t.*,r.id AS queued FROM tracking_tasks t JOIN tracking_runs r ON t.id=r.task
                WHERE r.status='queued' ORDER BY r.id LIMIT 1
                """).first
            let task = try next ?? db.rows("""
                SELECT * FROM tracking_tasks t WHERE enabled=1 AND next_at<=? AND NOT EXISTS (
                  SELECT 1 FROM tracking_runs WHERE task=t.id AND status IN ('queued','running'))
                ORDER BY next_at,rowid LIMIT 1
                """, [String(now)]).first
            guard let task, let key = task["id"]?.stringValue, let previous = task["last_date"]?.stringValue else { return nil }
            let id: Int
            if let queued = task["queued"]?.intValue {
                try db.rows("UPDATE tracking_runs SET status='running',started_at=?,lease_until=? WHERE id=? AND status='queued'",
                            [String(now),String(lease),String(queued)])
                id = queued
            } else {
                let schedule = try NativeWorkspace.decode(task["schedule"])
                let (_, stamp) = try ResearchHistory.nextRun(schedule, after: date)
                let added = try db.rows("""
                    INSERT INTO tracking_runs(task,trigger,status,due_at,started_at,lease_until)
                    SELECT id,'scheduled','running',next_at,?,? FROM tracking_tasks WHERE id=? RETURNING id
                    """, [String(now),String(lease),key])
                guard let run = added.first?["id"]?.intValue else { throw APIError.invalidResponse }
                id = run
                try db.rows("UPDATE tracking_tasks SET next_at=? WHERE id=?", [String(stamp), key])
            }
            return Job(task: key, id: id, lease: lease, config: try NativeWorkspace.decode(task["config"]), previous: previous)
        }
    }

    @discardableResult
    func finish(_ job: Job, result: JSONValue?, failure: String? = nil, interrupted: Bool = false, at date: Date) throws -> Bool {
        let db = try WorkspaceDatabase(file: workspace.database, write: true)
        let now = Int(date.timeIntervalSince1970)
        let artifact = result?["artifact"]
        let day = artifact?["trading_date"]?.stringValue ?? ""
        let status: String, message: String
        if interrupted || now >= job.lease {
            status = "interrupted"
            message = "跟踪中断，可立即重跑。"
        } else if let failure {
            status = "failed"
            message = failure
        } else if day.isEmpty {
            status = "failed"
            message = "本次未取得日 K 线"
        } else if day <= job.previous {
            status = "stale"
            message = "最近可核验日线与已记录日线相同或更早"
        } else {
            status = artifact?["eligible"] == artifact?["total"] ? "done" : "partial"
            message = ""
        }
        let payload = try result.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) } ?? ""
        return try db.transaction(write: true) {
            let completed = try db.rows("""
                UPDATE tracking_runs SET status=?,finished_at=?,trading_date=NULLIF(?,''),error=NULLIF(?,''),payload=NULLIF(?,'')
                WHERE id=? AND task=? AND status='running' AND lease_until=? RETURNING id
                """, [status, String(now), status == "interrupted" ? "" : day, message, status == "interrupted" ? "" : payload,
                      String(job.id), job.task, String(job.lease)])
            guard !completed.isEmpty else { return false }
            if status == "done" || status == "partial" {
                try db.rows("UPDATE tracking_tasks SET last_date=MAX(last_date,?) WHERE id=?", [day, job.task])
            }
            return true
        }
    }

    func run() async {
        while !Task.isCancelled {
            do {
                if let job = try claim(at: Date()) {
                    let result: JSONValue?
                    do {
                        result = try await screen(job.config)
                    } catch {
                        let message = (error as? APIError)?.message ?? "运行未完成，可立即重跑。"
                        try finish(job, result: nil, failure: message, interrupted: Task.isCancelled, at: Date())
                        continue
                    }
                    try finish(job, result: result, interrupted: Task.isCancelled, at: Date())
                    continue
                }
            } catch {
                log.error("无法更新本地跟踪队列，稍后重试。")
            }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }
}

extension NativeTracking {
    typealias Row = [String: JSONValue]

    func screen(_ config: JSONValue) async throws -> JSONValue {
        guard let skill = try NativeWorkspace.resource("ResearchCatalog")["skills"]?.arrayValue?.first(where: {
            $0["accepts_dataset"] == .bool(true)
        }), skill["version"] == config["skill_version"] else {
            throw APIError.http(status: 422, detail: "原研究技能版本目前不可用")
        }
        let plan = try NativeStrategy.plan(config["plan"])
        guard let input = config["symbols"]?.arrayValue, (1...20).contains(input.count),
              let question = config["question"]?.stringValue, let sources = config["sources"],
              sources["daily"] == .bool(true), sources["provider"] == .text("tencent") else { throw APIError.invalidResponse }
        let symbols = input.compactMap(\.stringValue)
        guard Set(symbols).count == input.count, symbols.allSatisfy(NativeFeed.domestic) else { throw APIError.invalidResponse }
        let stamp = Date()
        let (rows, records) = try await collect(symbols, sources: sources, plan: plan, detailed: false)
        let artifact = Self.snapshot(rows, plan: plan, stamp: stamp)
        let title = skill.objectValue?.filter { ["id","name","version"].contains($0.key) } ?? [:]
        return .object(["artifact": artifact, "skill": .object(title), "scope": .text("跟踪原股票池"),
                        "records": .array(records), "report": .text(Self.report(artifact, question: question))])
    }

    func collect(_ symbols: [String], sources: JSONValue, plan: JSONValue, detailed: Bool) async throws -> ([Row],[JSONValue]) {
        guard !symbols.isEmpty else { return ([],[]) }
        let quoteEnabled = sources["quotes"] == .bool(true)
        let minuteEnabled = sources["intraday"] == .bool(true) && plan["depth"] != .text("light")
        var quotes = [String: Quote]()
        if quoteEnabled {
            do {
                for item in try await feed.quotes(Set(symbols)) { quotes[item.symbol] = item }
            } catch { try Task.checkCancellation() }
        }
        var records = [JSONValue](), rows = [Row]()
        func record(_ symbol: String, _ channel: String, _ address: String?, _ date: String?, stale: Bool = false) -> JSONValue {
            .object(["symbol": .text(symbol), "channel": .text(channel), "provider": .text(address?.contains("finance.yahoo.com") == true ? "yahoo":"tencent"),
                     "url": address.map(JSONValue.text) ?? .null, "date": date.map(JSONValue.text) ?? .null,
                     "status": .text(address == nil ? "unavailable" : "available"), "stale": .bool(stale)])
        }
        func load(_ id: String, _ period: String) async throws -> ([Bar], String?, JSONValue?) {
            guard let query = NativeSeries("/api/market/series?symbol=\(id)&period=\(period)") else { throw APIError.invalidResponse }
            do {
                let series = try await feed.series(query)
                guard series["stale"] == .bool(false), let values = series["rows"]?.arrayValue else { return ([], nil, nil) }
                let bars = values.compactMap(Bar.init(value:))
                return (bars, bars.isEmpty ? nil : series["source"]?.stringValue, series["adjustment"])
            } catch {
                try Task.checkCancellation()
                return ([], nil, nil)
            }
        }
        let (index, indexURL, _) = try await load(PortfolioHistory.benchmark, "day")
        var benchmark = [String: Double]()
        for bar in index { benchmark[bar.time] = bar.close }
        for symbol in symbols {
            try Task.checkCancellation()
            let quote = quotes[symbol]
            if quoteEnabled {
                records.append(record(symbol, "quotes", quote == nil ? nil : MarketSymbol.tencentCode(symbol).map { "https://qt.gtimg.cn/q=" + $0 }, quote?.asOf,
                                      stale: quote?.stale ?? false))
            }
            let (daily, address, basis) = try await load(symbol, "day")
            records.append(record(symbol, "daily", address, daily.last?.time))
            var minutes = [String: Double]()
            var intervals = [JSONValue]()
            if minuteEnabled && NativeFeed.domestic(symbol) {
                let (bars, url, _) = try await load(symbol, "m15")
                if detailed { intervals = NativeResearch.intervals(bars) }
                for bar in bars { minutes[String(bar.time.prefix(16))] = bar.close }
                records.append(record(symbol, "intraday", url, bars.last?.time))
            }
            let trend = PortfolioSimulation.trend(minutes, days: daily.map(\.time))
            var row = PortfolioSimulation.candidate(symbol: symbol, bars: daily, benchmark: benchmark, trend: trend)
            row["name"] = quote.map { .text($0.name) } ?? .null
            row["adjustment"] = basis ?? .null
            if detailed {
                row["intervals"] = .array(intervals)
                row["history"] = NativeResearch.history(daily)
                if !NativeFeed.domestic(symbol) { row["excess_5"] = .null }
                if let quote, !quote.stale {
                    row["quote"] = .object(["price": quote.price.map(JSONValue.number) ?? .null,
                                            "currency": .text(quote.currency), "as_of": .text(quote.asOf)])
                }
            }
            rows.append(row)
        }
        records.append(record(PortfolioHistory.benchmark, "benchmark", indexURL, index.last?.time))
        return (rows, records)
    }

    static func snapshot(_ rows: [Row], plan: JSONValue, stamp: Date) -> JSONValue {
        let day = rows.compactMap { $0["date"]?.stringValue }.max()
        let criteria = plan["criteria"]?.objectValue ?? [:]
        var ranked = [Row](), excluded = [Row]()
        for var row in rows {
            let date = row["date"]?.stringValue
            if date == nil || date != day || row["rvol"]?.doubleValue == nil {
                let reason = row["reason"]?.stringValue ?? (date == nil ? "未取得已完成日线" : date != day ? "日线与排名日错位" : "此前交易日或量比资料不足")
                row["state"] = .text("excluded")
                row["reason"] = .text(reason)
                row.removeValue(forKey: "bullish")
                row.removeValue(forKey: "comparable")
                if !criteria.isEmpty {
                    row["match"] = .text("unknown")
                    row["match_reasons"] = .array([.text(reason)])
                }
                excluded.append(row)
            } else {
                PortfolioSimulation.assess(&row, criteria: criteria)
                ranked.append(row)
            }
        }
        ranked.sort(by: PortfolioSimulation.precedes)
        for index in ranked.indices { ranked[index]["rank"] = .number(Double(index + 1)) }
        var selection = JSONValue.null
        if !criteria.isEmpty {
            var counts = Row()
            for state in ["pass","fail","unknown"] {
                counts[state] = .number(Double((ranked + excluded).filter { $0["match"] == .text(state) }.count))
            }
            selection = .object(counts)
            ranked.sort { $0["match"] == .text("pass") && $1["match"] != .text("pass") }
        }
        let confirmed = ranked.filter { $0["state"] == .text("confirmed") }.count
        return .object(["kind": .text("screening"), "version": .number(1), "provider": .text("tencent"),
                        "scope": .text("跟踪原股票池"), "as_of": .text(stamp.ISO8601Format(PortfolioHistory.stampFormat)),
                        "trading_date": day.map(JSONValue.text) ?? .null, "plan": plan, "selection": selection,
                        "total": .number(Double(rows.count)), "eligible": .number(Double(ranked.count)),
                        "confirmed": .number(Double(confirmed)), "rows": .array((ranked + excluded).map(JSONValue.object))])
    }

    static func report(_ snapshot: JSONValue, question: String, scope: String = "跟踪原股票池") -> String {
        let day = snapshot["trading_date"]?.stringValue ?? "无已完成日线"
        var lines = ["\(scope) · \(day)", question,
                     "可排名 \(snapshot["eligible"]?.intValue ?? 0) / \(snapshot["total"]?.intValue ?? 0) 只，确认放量突破 \(snapshot["confirmed"]?.intValue ?? 0) 只。"]
        for row in snapshot["rows"]?.arrayValue ?? [] {
            let name = [row["name"]?.stringValue,row["symbol"]?.stringValue].compactMap { $0 }.joined(separator: " ")
            if let reason = row["reason"]?.stringValue {
                lines.append("排除 \(name) · \(reason)")
                continue
            }
            let label = ["confirmed":"确认放量收盘突破","breakout":"收盘突破待量能确认","watch":"观察候选"]
            let state = label[row["state"]?.stringValue ?? ""] ?? "—"
            func value(_ key: String, _ suffix: String = "") -> String {
                row[key]?.doubleValue.map { String(format: "%.2f", $0) + suffix } ?? "—"
            }
            lines.append("\(row["rank"]?.intValue ?? 0). \(name) · \(state)")
            let excess = row["excess_5"]?.doubleValue.map { String(format:"%+.2f 个百分点",$0) } ?? "—"
            lines.append("收盘 \(value("close")) · 前 20 日高点 \(value("prior_high")) · 量比 \(value("rvol"," 倍")) · 近 5 期超额 \(excess)")
            if snapshot["plan"]?["depth"] != .text("light") {
                lines.append("严格多头 \(row["bullish"]?.intValue ?? 0) / \(row["comparable"]?.intValue ?? 0) 个可判定周期")
            }
            if let match = row["match"]?.stringValue {
                let reasons = row["match_reasons"]?.arrayValue?.compactMap(\.stringValue) ?? []
                lines.append(([["pass":"条件通过","fail":"未满足条件","unknown":"资料不足"][match] ?? "—"] + reasons).joined(separator: " · "))
            }
        }
        lines.append("收盘高于此前 20 个交易日最高价且成交量达到同期均量 1.50 倍时确认突破。相对表现以深证 A 指为基准。")
        return lines.joined(separator: "\n") + "\n"
    }
}
