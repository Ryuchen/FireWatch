import Foundation

/// Read the shared market warehouse without writing to the provider worker's database.
extension NativeWorkspace {
    var marketURL: URL { database.deletingLastPathComponent().appendingPathComponent("market.sqlite3") }

    func warehouse() throws -> JSONValue {
        let db = try WorkspaceDatabase(file: marketURL, write: false)
        return try db.transaction(write: false, schema: 0) {
            let coverage = try db.rows("""
                SELECT symbol,basis,first_ts AS first,last_ts AS last,rows,provider,synced_at
                FROM bar_coverage ORDER BY symbol
                """)
            let health = try db.rows("SELECT provider,ok,errors,last_ok,last_error FROM feed_health")
            let agreement = try db.rows("""
                SELECT symbol,primary_provider AS "primary",secondary_provider AS secondary,diff_pct,state,checked_at
                FROM feed_agreement ORDER BY symbol
                """)
            let symbols = Set(coverage.compactMap { $0["symbol"]?.stringValue })
            return .object(["symbols": .number(Double(symbols.count)), "coverage": .array(coverage.map(JSONValue.object)),
                            "health": .array(health.map(JSONValue.object)), "agreements": .array(agreement.map(JSONValue.object))])
        }
    }

    func cachedQuotes(_ symbols: Set<String>) throws -> [Quote] {
        let keys = symbols.filter { $0.hasPrefix("sh") || $0.hasPrefix("sz") || $0.hasPrefix("bj") }
        guard !keys.isEmpty else { return [] }
        let db = try WorkspaceDatabase(file: marketURL, write: false)
        return try db.transaction(write: false, schema: 0) {
            let slots = Array(repeating: "?", count: keys.count).joined(separator: ",")
            let rows = try db.rows("SELECT symbol,payload FROM market_snapshots WHERE kind='quote' AND symbol IN (\(slots))", Array(keys))
            return try rows.compactMap { row in
                guard var fields = try Self.decode(row["payload"]).objectValue, fields["symbol"] == row["symbol"],
                      let stamp = fields["as_of"]?.stringValue, !stamp.isEmpty else { return nil }
                fields["stale"] = .bool(true)
                return Quote(value: .object(fields))
            }
        }
    }
}

extension APIClient {
    func stockPool(market: String, query: String, concept: String, tag: String, offset: Int, limit: Int,
                   account: String) async throws -> CatalogPoolDTO {
        guard let workspace else {
            var path = URLComponents()
            path.path = "/api/catalog/securities"
            path.queryItems = [URLQueryItem(name: "market", value: market), URLQueryItem(name: "offset", value: String(offset)),
                               URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "q", value: query),
                               URLQueryItem(name: "concept", value: concept), URLQueryItem(name: "tag", value: tag)]
            guard let url = path.string else { throw APIError.invalidResponse }
            return try await requestCodable(url.replacingOccurrences(of: "+", with: "%2B"), account: account)
        }
        guard (0...30000).contains(offset), (1...60).contains(limit), query.unicodeScalars.count <= 80,
              concept.unicodeScalars.count <= 80, tag.unicodeScalars.count <= 48 else {
            throw APIError.http(status: 422, detail: "证券筛选条件或分页超出范围")
        }
        let db = try WorkspaceDatabase(file: workspace.database, write: false)
        var notice:String?
        if offset == 0, ["HK","US"].contains(market),let feed = nativeFeed {
            do { try await feed.refreshForeign(market) }
            catch {
                try Task.checkCancellation()
                guard try !db.rows("SELECT 1 FROM catalog_securities WHERE market=? LIMIT 1",[market]).isEmpty else { throw error }
                notice = "目录未完整更新，显示已保存的标的。"
            }
        }
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var exact = (try? MarketSymbol.normalize(search)) ?? ""
        if exact.hasSuffix(".HK"), let code = Int(exact.dropLast(3)) { exact = String(format: "%04d.HK", code) }
        let arguments = [market, concept.trimmingCharacters(in: .whitespacesAndNewlines), tag, search, exact]
        let predicate = """
            FROM catalog_securities s WHERE (?1='' OR s.market=?1)
            AND (?2='' OR s.symbol IN (SELECT m.symbol FROM catalog_boards b JOIN catalog_members m ON m.board=b.id
            WHERE (?1='' OR b.market=?1) AND b.kind='gn' AND b.active=1 AND instr(lower(b.name),lower(?2))>0))
            AND (?3='' OR s.currency=?3 OR s.exchange=?3 OR s.instrument=?3)
            AND (?4='' OR s.symbol=?5 OR instr(lower(s.symbol),lower(?4))>0 OR instr(lower(s.name),lower(?4))>0
            OR instr(lower(s.source_code),lower(?4))>0)
            """
        return try db.transaction(write: false) {
            let total = try db.rows("SELECT COUNT(*) AS n " + predicate, arguments)
            let rows = try db.rows("SELECT s.symbol,s.name " + predicate +
                " ORDER BY CASE WHEN s.symbol=?5 THEN 0 ELSE 1 END,s.market,s.symbol LIMIT ?6 OFFSET ?7",
                arguments + [String(limit), String(offset)])
            guard let count = total.first?["n"]?.intValue else { throw APIError.invalidResponse }
            let items = try rows.map { row in
                guard let symbol = row["symbol"]?.stringValue, let name = row["name"]?.stringValue else {
                    throw APIError.invalidResponse
                }
                return CatalogSecurityDTO(symbol: symbol, name: name)
            }
            return CatalogPoolDTO(rows: items, total: count,notice:notice)
        }
    }
}


extension NativeWorkspace {
    func tradingCalendar(_ path: String) throws -> JSONValue {
        let invalid = APIError.http(status: 422, detail: "请检查行情市场与交易日范围。")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NativeStrategy.zone
        let format = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
        guard let url = URLComponents(string: path), let market = url.path.split(separator: "/").last.map(String.init),
              let index = ["CN": "sh000001", "HK": "HSI.HK", "US": "IXIC"][market] else { throw invalid }
        func date(_ key: String) throws -> Date {
            guard let text = url.queryItems?.first(where: { $0.name == key })?.value,
                  let date = try? Date(text, strategy: format), date.ISO8601Format(format) == text else { throw invalid }
            return date
        }
        let start = try date("start"), end = try date("end")
        guard start <= end else { throw invalid }
        let dates = [start.ISO8601Format(format), end.ISO8601Format(format)]
        let db = try WorkspaceDatabase(file: marketURL, write: false)
        let rows = try db.transaction(write: false, schema: 0) {
            try db.rows("SELECT ts FROM bars WHERE symbol=? AND basis='raw' AND ts BETWEEN ? AND ? ORDER BY ts", [index] + dates)
        }
        let sessions = Set(rows.compactMap { $0["ts"]?.stringValue })
        let gaps = try sessionGaps(start: start, end: end, sessions: sessions, mainland: market == "CN")
        return .object(["market": .text(market), "reference": .text(index), "start": .text(dates[0]), "end": .text(dates[1]),
                        "open_days": .array(sessions.sorted().map(JSONValue.text)), "holes": .array(gaps)])
    }

    func sessionGaps(start: Date, end: Date, sessions: Set<String>, mainland: Bool) throws -> [JSONValue] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NativeStrategy.zone
        let format = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
        let invalid = APIError.http(status: 422, detail: "日期范围无效。")
        let closures = try NativeWorkspace.resource("ResearchCatalog")["holidays"]?.objectValue ?? [:]
        let closed = mainland ? Set(closures.values.flatMap { $0.arrayValue?.compactMap(\.stringValue) ?? [] }) : []
        var current = start, gaps = [JSONValue](), missing = [String]()
        func flush() {
            if missing.count >= 5, let a = missing.first, let b = missing.last { gaps.append(.array([.text(a), .text(b)])) }
            missing.removeAll(keepingCapacity: true)
        }
        while current <= end {
            try Task.checkCancellation()
            let stamp = current.ISO8601Format(format)
            if !calendar.isDateInWeekend(current) && !closed.contains(stamp) {
                if sessions.contains(stamp) { flush() } else { missing.append(stamp) }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { throw invalid }
            current = next
        }
        flush()
        return gaps
    }

    func breakout(_ path: String) throws -> JSONValue {
        let invalid = APIError.http(status: 422, detail: "请检查回测标的、条件、回看窗口、放量倍数和日期范围。")
        guard let query = URLComponents(string: path)?.queryItems else { throw invalid }
        func value(_ key: String) -> String? { query.last { $0.name == key }?.value }
        let symbol = try MarketSymbol.normalize(value("symbol") ?? "")
        let condition = value("condition") ?? "volume_breakout"
        guard let code = MarketSymbol.tencentCode(symbol), !code.hasPrefix("jp"), !code.hasPrefix("kr"),
              !MarketSymbol.isIndex(symbol), ["volume_breakout", "volume_fall"].contains(condition),
              let window = Int(value("lookback") ?? "20"), (20...250).contains(window),
              let threshold = Double(value("volume_ratio") ?? "2"), (1...10).contains(threshold) else { throw invalid }
        let db = try WorkspaceDatabase(file: marketURL, write: false)
        return try db.transaction(write: false, schema: 0) {
            guard let stored = try db.rows("""
                SELECT first_ts AS first,last_ts AS last,rows AS stored_rows,provider FROM bar_coverage WHERE symbol=? AND basis='qfq'
                """, [symbol]).first, let first = stored["first"]?.stringValue, let last = stored["last"]?.stringValue else {
                throw APIError.http(status: 404, detail: "该标的的复权日线尚未回填")
            }
            let start = value("start") ?? first, end = value("end") ?? last
            let format = Date.ISO8601FormatStyle(timeZone: NativeStrategy.zone).year().month().day()
            guard let begin = try? Date(start, strategy: format), let finish = try? Date(end, strategy: format),
                  begin.ISO8601Format(format) == start, finish.ISO8601Format(format) == end, begin <= finish else { throw invalid }
            let bars = try db.rows("""
                SELECT ts,close,volume FROM bars WHERE symbol=? AND basis='qfq' AND ts BETWEEN ? AND ? ORDER BY ts
                """, [symbol, start, end])
            let days = Set(bars.compactMap { $0["ts"]?.stringValue })
            let gaps = try sessionGaps(start: begin, end: finish, sessions: days, mainland: NativeFeed.domestic(symbol))
            let holes = try gaps.map { gap -> JSONValue in
                guard let pair = gap.arrayValue, pair.count == 2 else { throw APIError.invalidResponse }
                return .object(["from": pair[0], "to": pair[1]])
            }
            let usable = bars.compactMap { row -> (day: String, close: Double, volume: Double)? in
                guard let day = row["ts"]?.stringValue, let price = row["close"]?.doubleValue, price.isFinite, price > 0,
                      let volume = row["volume"]?.doubleValue, volume.isFinite, volume >= 0 else { return nil }
                return (day, price, volume)
            }
            func two(_ x: Double) throws -> Double {
                guard x.isFinite, let rounded = Double(String(format: "%.2f", x)) else { throw APIError.invalidResponse }
                return rounded
            }
            let up = condition == "volume_breakout"
            var hits = [JSONValue](), dates = [JSONValue](), total = 0.0
            for i in usable.indices.dropFirst(window) {
                let previous = usable[i-window..<i]
                let reference = previous.reduce(up ? 0 : Double.infinity) { up ? max($0, $1.close) : min($0, $1.close) }
                let bar = usable[i]
                guard up ? bar.close > reference : bar.close < reference else { continue }
                let average = previous.reduce(0.0) { $0 + $1.volume } / Double(window)
                guard average > 0, bar.volume / average >= threshold else { continue }
                let ratio = try two(bar.volume / average)
                total += ratio
                dates.append(.text(bar.day))
                hits.append(.object(["date": .text(bar.day), "close": .number(bar.close), "volume": .number(bar.volume),
                                     "volume_ratio": .number(ratio), "move_pct": .number(try two((bar.close / reference - 1) * 100))]))
            }
            var coverage = stored
            coverage["bars"] = .number(Double(usable.count))
            let summary: JSONValue = .object(["count": .number(Double(hits.count)), "hit_days": .array(dates),
                "avg_volume_ratio": hits.isEmpty ? .null : .number(try two(total / Double(hits.count))),
                "tested_bars": .number(Double(max(0, usable.count - window)))])
            return .object(["symbol": .text(symbol), "condition": .text(condition), "basis": .text("qfq"),
                            "parameters": .object(["lookback": .number(Double(window)), "volume_ratio": .number(threshold)]),
                            "window": .object(["start": .text(start), "end": .text(end)]), "coverage": .object(coverage),
                            "holes": .array(holes), "events": .array(hits), "summary": summary,
                            "note": .text("只作观察：本结果基于本机仓库已存储的日线，不构成交易指令。")])
        }
    }
}
