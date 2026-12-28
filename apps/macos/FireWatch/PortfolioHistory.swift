import CryptoKit
import Foundation
import zlib

/// Immutable inputs are shared by replay, version comparisons and parameter studies.
enum PortfolioHistory {
    typealias Row = [String: JSONValue]
    static let invalid = APIError.http(status: 422, detail: "请核对回测日期、标的、价量和策略参数。")
    static let benchmark = "sz399107"
    static let dayFormat = Date.ISO8601FormatStyle(timeZone: NativeStrategy.zone).year().month().day()
    static let stampFormat = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: NativeStrategy.zone)
    static let fields = ["open","high","low","close","volume"]
    static let marketKeys = ["start","end","capital","source","names","sessions","groups","benchmark","instruments","coverage"]
    enum Missing: Error { case market, calendar }

    static func parseDay(_ text: String) throws -> Date {
        guard let date = try? Date(text, strategy: dayFormat), date.ISO8601Format(dayFormat) == text else { throw invalid }
        return date
    }

    static func encoded(_ value: JSONValue) throws -> Data {
        // The legacy format hashes compact, Unicode-sorted JSON with floating-point OHLCV.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var out = Data()
        var keys = [String: Data]()
        func put(_ v: JSONValue, float: Bool = false) throws {
            switch v {
            case .object(let row):
                out.append(123)
                for (i,key) in row.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }).enumerated() {
                    if i > 0 { out.append(44) }
                    if keys[key] == nil { keys[key] = try encoder.encode(key) }
                    guard let name = keys[key], let item = row[key] else { throw invalid }
                    out.append(name)
                    out.append(58)
                    try put(item, float: fields.contains(key) || ["price","return_pct","drawdown_pct"].contains(key) || (["min_rvol","min_excess_5"].contains(key) && item.doubleValue != nil))
                }
                out.append(125)
            case .array(let values):
                out.append(91)
                for (i,item) in values.enumerated() {
                    if i > 0 { out.append(44) }
                    try put(item)
                }
                out.append(93)
            case .number(let n):
                guard n.isFinite else { throw invalid }
                let text = !float && Int(exactly: n) != nil ? String(Int(n)) : String(n == 0 ? 0.0 : n)
                out.append(contentsOf: text.utf8)
            default: out.append(try encoder.encode(v))
            }
        }
        try put(value)
        return out
    }

    static func digest(_ data: Data) -> JSONValue {
        .text(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    static func pack(_ input: Data) throws -> Data {
        guard input.count < 256 * 1024 * 1024 else { throw invalid }
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw APIError.invalidResponse }
        defer { deflateEnd(&stream) }
        var result = Data(count: Int(deflateBound(&stream, uLong(input.count))))
        try input.withUnsafeBytes { source in
            try result.withUnsafeMutableBytes { destination in
                stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = UInt32(source.count)
                stream.next_out = destination.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = UInt32(destination.count)
                guard deflate(&stream, Z_FINISH) == Z_STREAM_END, stream.total_out < 128 * 1024 * 1024 else { throw invalid }
            }
        }
        result.count = Int(stream.total_out)
        return result
    }

    static func definition(_ ref: JSONValue, db: WorkspaceDatabase, scope: [String]) throws -> JSONValue {
        guard let id = ref["id"]?.stringValue, let version = ref["revision"]?.intValue, version > 0,
              ref.objectValue?.count == 2 else { throw invalid }
        let rows = try db.rows("SELECT document FROM strategy_definitions WHERE client=? AND account=? AND id=? AND revision=?",
                               scope + [id, String(version)])
        guard let row = rows.first else { throw APIError.http(status: 404, detail: "找不到该账户的策略版本") }
        return try NativeWorkspace.decode(row["document"])
    }

    static func directory(_ db: WorkspaceDatabase) throws -> [String: String] {
        var directory = [String: String]()
        for item in try NativeWorkspace.resource("AllocationCatalog")["presets"]?.arrayValue ?? [] {
            if let key = item["symbols"]?.arrayValue?.first?.stringValue { directory[key] = item["name"]?.stringValue }
        }
        for row in try db.rows("SELECT symbol,name FROM catalog_securities WHERE market='CN'") {
            if let key = row["symbol"]?.stringValue, let name = row["name"]?.stringValue, !name.isEmpty { directory[key] = name }
        }
        return directory
    }

    static func resolve(_ list: [JSONValue]?, directory: [String: String], limit: Int) throws -> [String] {
        guard let list else { throw invalid }
        var result = [String]()
        for value in list {
            guard let string = value.stringValue else { throw invalid }
            for part in string.split(whereSeparator: { $0.isWhitespace || ",，、;；".contains($0) }) {
                let token = String(part)
                let id: String
                if let alias = ["货币基金":"sh511880", "货币etf":"sh511880", "沪深300etf基金":"sh510300"][token.lowercased()] { id = alias }
                else if let code = try? MarketSymbol.normalize(token), NativeFeed.domestic(code) { id = code }
                else {
                    let matches = directory.filter { $0.value.lowercased().contains(token.lowercased()) }
                    let exact = matches.filter { $0.value.lowercased() == token.lowercased() }
                    let choices = exact.isEmpty ? matches : exact
                    guard choices.count == 1, let code = choices.keys.first else {
                        throw APIError.http(status: 422, detail: "请用明确的 A 股代码指定 \(token)")
                    }
                    id = code
                }
                guard NativeFeed.domestic(id), !MarketSymbol.isIndex(id) else { throw invalid }
                if !result.contains(id) { result.append(id) }
                guard result.count <= limit else { throw invalid }
            }
        }
        guard !result.isEmpty else { throw invalid }
        return result
    }

    static func prepare(_ body: JSONValue, db: WorkspaceDatabase, scope: [String], now: Date = Date()) throws -> JSONValue {
        guard try JSONEncoder().encode(body).count <= 8 * 1024 * 1024,
              let start = body["start"]?.stringValue, let end = body["end"]?.stringValue,
              let amount = (body["capital"] ?? .text("200000")).stringValue, let capital = Money.cents(from: amount),
              (100...10_000_000_000).contains(capital), let label = (body["label"] ?? .text("")).stringValue,
              label.unicodeScalars.count <= 80 else { throw invalid }
        let first = try parseDay(start), last = try parseDay(end)
        guard first <= last, last <= now, last.timeIntervalSince(first) <= 365 * 86400 else { throw invalid }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NativeStrategy.zone
        let holidays = try NativeWorkspace.resource("ResearchCatalog")["holidays"]
        var sessions = [String]()
        for instant in stride(from: first.timeIntervalSince1970, through: last.timeIntervalSince1970, by: 86400) {
            let date = Date(timeIntervalSince1970: instant), day = date.ISO8601Format(dayFormat)
            guard let closed = holidays?[String(day.prefix(4))]?.arrayValue else { throw Missing.calendar }
            if calendar.isDateInWeekend(date) || closed.contains(.text(day)) { continue }
            guard now.timeIntervalSince(date) >= 54000 else { throw invalid }
            sessions.append(day)
        }
        guard let opening = sessions.first else { throw invalid }
        let definition = try body["definition"].map { try Self.definition($0, db: db, scope: scope) }
        let spec = definition?["spec"]
        let strict = spec?["require_complete_ranking"] ?? body["require_complete_ranking"] ?? .bool(false)
        guard case .bool = strict, body["require_complete_ranking"] ?? strict == strict else { throw invalid }
        let dataset = body["dataset"] == .null ? nil : body["dataset"]
        if let dataset {
            guard dataset["data"]?.objectValue != nil, dataset["names"]?.objectValue != nil else { throw invalid }
        }
        let explicit = definition != nil && body["symbols"]?.arrayValue?.isEmpty == false
        let directory = try Self.directory(db)
        func symbols(_ list: [JSONValue]?) throws -> [String] {
            try resolve(list, directory: directory, limit: 100).sorted()
        }
        var groups = [JSONValue](), names = Row(), ids = Set<String>(), seen = Set<String>()
        let supplied = body["groups"] ?? (explicit ? nil : dataset?["groups"])
        if let supplied, supplied != .null {
            guard let rows = supplied.arrayValue, (1...20).contains(rows.count) else { throw invalid }
            for row in rows {
                var group = Row()
                if let board = row["catalog_board"]?.stringValue {
                    guard row.objectValue?.count == 1, board.wholeMatch(of: /pt[A-Za-z0-9]{6,16}/) != nil else { throw invalid }
                    group = try timeline(board, sessions: sessions, db: db)
                } else {
                    guard let name = row["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else { throw invalid }
                    group = ["name": .text(name), "symbols": .array(try symbols(row["symbols"]?.arrayValue).map(JSONValue.text))]
                    if let day = row["as_of"], day != .null {
                        guard let key = day.stringValue, try parseDay(key) <= now else { throw invalid }
                        group["as_of"] = day
                    }
                    if let observed = row["observed_at"], observed != .null {
                        guard let text = observed.stringValue, let date = try? Date(text, strategy: .iso8601), date <= now,
                              group["as_of"] == .text(date.ISO8601Format(dayFormat)) else { throw invalid }
                        group["observed_at"] = .text(date.ISO8601Format(stampFormat))
                    }
                }
                guard let name = group["name"]?.stringValue, (1...80).contains(name.unicodeScalars.count),
                      seen.insert(name.lowercased()).inserted, let members = group["symbols"]?.arrayValue else { throw invalid }
                ids.formUnion(try symbols(members))
                groups.append(.object(group))
            }
            groups.sort { ($0["name"]?.stringValue ?? "").lowercased().utf8.lexicographicallyPrecedes(($1["name"]?.stringValue ?? "").lowercased().utf8) }
        } else if let keys = dataset?["names"]?.objectValue?.keys, !explicit {
            ids = Set(try symbols(keys.map(JSONValue.text)))
            guard ids == Set(keys) else { throw invalid }
        } else { ids = Set(try symbols(body["symbols"]?.arrayValue)) }
        guard ids.count <= 100, !groups.isEmpty || spec?["rules"]?["group_exposure_pct"] == nil else { throw invalid }
        for key in ids {
            if let dataset {
                guard let name = dataset["names"]?[key]?.stringValue, name.unicodeScalars.count <= 100,
                      dataset["data"]?[key] != nil else { throw invalid }
            }
            names[key] = .text(directory[key] ?? key)
        }
        let source = dataset?["source"] ?? .text(dataset == nil ? "本地仓库 · 腾讯财经前复权和不复权日线" : "导入的腾讯口径行情（加法前复权）")
        guard let origin = source.stringValue, origin.unicodeScalars.count <= 350 else { throw invalid }
        var history: Row = ["start": .text(start), "end": .text(end), "capital": .number(Double(capital)),
                            "label": .text(label.trimmingCharacters(in: .whitespacesAndNewlines)), "source": source,
                            "names": .object(names), "sessions": .array(sessions.map(JSONValue.text))]
        history["definition"] = definition
        if strict == .bool(true) { history["ranking_policy"] = .text("complete-members-v1") }
        if !groups.isEmpty { history["groups"] = .array(groups) }
        if let walk = body["walk_forward"], walk != .null {
            guard let train = walk["training_sessions"]?.intValue, let test = walk["test_sessions"]?.intValue,
                  train >= 5, test >= 2, train <= sessions.count - test else { throw invalid }
            for group in groups {
                guard (group["as_of"]?.stringValue ?? "") <= opening,
                      (group["observed_at"]?.stringValue ?? "") <= opening + "T15:00:00+08:00" else { throw invalid }
            }
            history["walk_forward"] = .object(["training_sessions": .number(Double(train)), "test_sessions": .number(Double(test)), "version": .number(1)])
        }
        return .object(history)
    }
}

extension PortfolioHistory {
    static func timeline(_ board: String, sessions: [String], db: WorkspaceDatabase) throws -> Row {
        var changes = [JSONValue](), all = Set<String>()
        var previous: Row?
        for day in sessions {
            let rows = try db.rows("""
                SELECT h.name,h.observed,h.list_hash,l.symbols FROM catalog_concept_history h
                LEFT JOIN catalog_concept_lists l ON l.hash=h.list_hash WHERE h.board=? AND h.observed<=?
                ORDER BY h.observed DESC LIMIT 1
                """, [board, day + "T07:00:00.000000+00:00"])
            guard let row = rows.first, let observed = row["observed"]?.stringValue else {
                throw APIError.http(status: 409, detail: "\(day) 收盘前没有该概念的成分记录")
            }
            if row["name"] == previous?["name"], row["list_hash"] == previous?["list_hash"] { continue }
            let listed = row["list_hash"] != .null
            let values = try listed ? NativeWorkspace.decode(row["symbols"]) : JSONValue.array([])
            guard let members = values.arrayValue else { throw invalid }
            all.formUnion(members.compactMap(\.stringValue))
            guard all.count <= 100 else { throw invalid }
            let date = try Date(observed, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: observed.contains(".")))
            let fraction = observed.split(separator: ".").dropFirst().first.map { String($0.prefix(6)) }
            var stamp = date.ISO8601Format(stampFormat)
            if let fraction, fraction != "000000" { stamp = String(stamp.prefix(19)) + "." + fraction + "+08:00" }
            changes.append(.object(["date": .text(day), "name": row["name"] ?? .null, "observed_at": .text(stamp),
                                    "listed": .bool(listed), "symbols": values]))
            previous = row
        }
        guard !all.isEmpty, let first = changes.first, let name = first["name"], let stamp = first["observed_at"]?.stringValue else { throw invalid }
        return ["catalog_board": .text(board), "name": name, "as_of": .text(String(stamp.prefix(10))),
                "symbols": .array(all.sorted().map(JSONValue.text)), "membership": .array(changes)]
    }

    static func checked(_ input: JSONValue?, from start: String, to end: String, basis: String) throws -> [JSONValue] {
        guard let rows = (input ?? .array([])).arrayValue, rows.count <= 40000 else { throw invalid }
        var dates = Row()
        for item in rows {
            let minute = basis == "m15"
            guard var stamp = (minute ? item["time"] : item["date"] ?? item["time"])?.stringValue else { throw invalid }
            if minute {
                if stamp.wholeMatch(of: /\d{4}-\d\d-\d\dT\d\d:\d\d[+-]\d\d:\d\d/) != nil {
                    stamp.insert(contentsOf: ":00",at:stamp.index(stamp.startIndex,offsetBy:16))
                }
                guard let at = try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: stamp.contains("."))) else { throw invalid }
                stamp = at.ISO8601Format(stampFormat)
                if stamp.dropFirst(11).prefix(8) > "15:00:00" { continue }
            } else { _ = try parseDay(stamp) }
            let day = String(stamp.prefix(10))
            if day < start || day > end { continue }
            guard dates[stamp] == nil, let bar = Bar(value: item), bar.volume >= 0,
                  fields.allSatisfy({ abs(item[$0]?.doubleValue ?? .infinity) <= 1e14 }),
                  bar.low <= min(bar.open,bar.close), bar.high >= max(bar.open,bar.close), basis == "qfq" || bar.low > 0 else {
                throw APIError.http(status: 422, detail: "\(stamp) 价量无效或时间重复")
            }
            var value = Row()
            value[minute ? "time" : "date"] = .text(stamp)
            for key in fields { value[key] = item[key] }
            dates[stamp] = .object(value)
        }
        return dates.keys.sorted().compactMap { dates[$0] }
    }

    static func freeze(_ input: JSONValue, dataset: JSONValue?, workspace: NativeWorkspace, requireFull: Bool, partialPlan: Bool = false) throws -> JSONValue {
        guard var history = input.objectValue, let first = input["start"]?.stringValue, let last = input["end"]?.stringValue,
              let names = input["names"]?.objectValue, let sessions = input["sessions"]?.arrayValue?.compactMap(\.stringValue),
              let start = sessions.first else { throw invalid }
        let from = try parseDay(first).addingTimeInterval(-180 * 86400).ISO8601Format(dayFormat)
        if partialPlan && (dataset != nil || sessions != [first] || last != first) { throw invalid }
        let expected = Set(sessions)
        var records = dataset?["data"]?.objectValue ?? [:]
        if dataset == nil || dataset == .null {
            let market = try WorkspaceDatabase(file: workspace.marketURL, write: false)
            try market.transaction(write: false, schema: 0) {
                for id in [benchmark] + names.keys.sorted() {
                    var sets = Row()
                    for basis in (id == benchmark ? ["raw"] : ["raw","qfq"]) {
                        let rows = try market.rows("""
                            SELECT ts AS date,open,high,low,close,volume FROM bars
                            WHERE symbol=? AND basis=? AND provider='tencent' AND ts BETWEEN ? AND ? ORDER BY ts
                            """, [id, basis, from, last])
                        sets[basis] = .array(rows.map(JSONValue.object))
                    }
                    records[id] = .object(sets)
                }
            }
        }
        var instruments = Row(), coverage = [JSONValue]()
        for id in [benchmark] + names.keys.sorted() {
            try Task.checkCancellation()
            let item = records[id]
            let raw = try checked(item?["raw"], from: from, to: last, basis: "raw")
            let days = Set(raw.compactMap { $0["date"]?.stringValue })
            let absent = expected.subtracting(days)
            let warmup = days.filter { $0 < start }.count
            guard !days.contains(where: { $0 >= first && !expected.contains($0) }) else {
                throw APIError.http(status: 422, detail: "\(id) 日期与交易日历不一致")
            }
            if id == benchmark {
                guard partialPlan || (absent.isEmpty && warmup > 0) else { throw Missing.market }
                history["benchmark"] = .array(raw)
                continue
            }
            let adjusted = try checked(item?["qfq"], from: from, to: last, basis: "qfq")
            let minute = try checked(item?["m15"], from: from, to: last, basis: "m15")
            let aligned = days == Set(adjusted.compactMap({ $0["date"]?.stringValue })) && !days.isDisjoint(with:expected)
            if partialPlan && !aligned {
                instruments[id] = .object(["raw":.array([]),"qfq":.array([]),"m15":.array([])])
                continue
            }
            guard aligned,
                  partialPlan || raw.count >= 21, !requireFull || (warmup >= 20 && absent.isEmpty) else { throw Missing.market }
            coverage.append(.object(["symbol": .text(id), "missing_sessions": .array(absent.sorted().map(JSONValue.text)),
                                     "minute_bars": .number(Double(minute.count)), "warmup_bars": .number(Double(warmup))]))
            instruments[id] = .object(["raw": .array(raw), "qfq": .array(adjusted), "m15": .array(minute)])
        }
        if partialPlan {
            guard instruments.values.contains(where:{ $0["raw"]?.arrayValue?.isEmpty == false }) else { throw Missing.market }
            let index = history["benchmark"]?.arrayValue ?? []
            if index.count < 2 || index.last?["date"] != .text(first) { history["benchmark"] = .array([]) }
        }
        history["instruments"] = .object(instruments)
        history["coverage"] = .array(coverage)
        return .object(history)
    }
}
