import Foundation
import OSLog

/// One shared source budget for charts and quote polling.
actor NativeFeed {
    typealias Loader = @Sendable (URLRequest) async throws -> Data
    private let load: Loader
    var subscription = Set<String>()
    var warehouseRetries = [String:ContinuousClock.Instant]()
    var nextCheck = ContinuousClock.now
    var healthRounds = 0
    var recentStatus = [String:AssetRow]()
    var extras = [String:Quote]()
    var nextExtra = ContinuousClock.now
    var overviewCache: (until: ContinuousClock.Instant, value: JSONValue)?
    var overviewTask: Task<JSONValue,Error>?
    let workspace: NativeWorkspace
    private var nextSlot = [String:ContinuousClock.Instant]()
    var contractLoad: Task<[JSONValue],Error>?
    var assetTables = [String:AssetTable]()
    private var failures: [String: Int] = [:]
    private var blocked: [String: ContinuousClock.Instant] = [:]
    private var history = [String: [Quote]]()
    private var saved = [String: String]()
    private var charts: [String: (ContinuousClock.Instant, JSONValue)] = [:]
    private var requests: [String: Task<JSONValue, Error>] = [:]
    private let log = Logger(subsystem: "FireWatch", category: "market")

    init(workspace: NativeWorkspace,
         load: @escaping Loader = { try await NativeHTTP.read($0, limit: 4_194_304) }) {
        self.workspace = workspace
        self.load = load
    }

    func request<T>(_ address: String, parse: (Data) throws -> T) async throws -> T {
        guard let url = URL(string:address) else { throw APIError.invalidResponse }
        return try await send(URLRequest(url:url,timeoutInterval:["proxy.finance.qq.com","vip.stock.finance.sina.com.cn","stock.gtimg.cn"].contains(url.host ?? "") ? 10:4),parse:parse)
    }

    private func send<T>(_ input:URLRequest,parse:(Data) throws -> T) async throws -> T {
        guard let url = input.url, let host = url.host, url.scheme == "https",
              ["stock.gtimg.cn", "qt.gtimg.cn", "web.ifzq.gtimg.cn", "ifzq.gtimg.cn","www.sse.com.cn","proxy.finance.qq.com","push2.eastmoney.com",
               "31.push2.eastmoney.com","push2delay.eastmoney.com","hq.sinajs.cn","stock2.finance.sina.com.cn","vip.stock.finance.sina.com.cn",
               "datacenter.eastmoney.com","emweb.securities.eastmoney.com","push2his.eastmoney.com","futsseapi.eastmoney.com","fund.eastmoney.com",
               "reportapi.eastmoney.com","datacenter-web.eastmoney.com","search-api-web.eastmoney.com","searchapi.eastmoney.com",
               "api.binance.com","api.coingecko.com","query1.finance.yahoo.com"].contains(host),
              (blocked[host] ?? .now) <= .now else { throw APIError.offline }
        let slot = max(ContinuousClock.now, nextSlot[host] ?? .now)
        let interval: Int
        switch host {
        case "api.coingecko.com": interval = 2200
        case "query1.finance.yahoo.com": interval = 500
        case "hq.sinajs.cn","stock2.finance.sina.com.cn","vip.stock.finance.sina.com.cn","push2.eastmoney.com","31.push2.eastmoney.com","push2delay.eastmoney.com": interval = 334
        default: interval = host.hasSuffix(".eastmoney.com") ? 334:170
        }
        nextSlot[host] = slot.advanced(by:.milliseconds(interval))
        try await Task.sleep(until: slot, clock: .continuous)
        if let until = blocked[host] {
            guard until <= .now else { throw APIError.offline }
            blocked[host] = .now.advanced(by: .seconds(5))
        }
        var request = input
        if host == "proxy.finance.qq.com" || host == "stock.gtimg.cn" { request.setValue("https://stockapp.finance.qq.com/mstats/", forHTTPHeaderField:"Referer") }
        if ["hq.sinajs.cn","stock2.finance.sina.com.cn","vip.stock.finance.sina.com.cn"].contains(host) { request.setValue("https://finance.sina.com.cn/",forHTTPHeaderField:"Referer") }
        if host.hasSuffix(".eastmoney.com"), request.value(forHTTPHeaderField:"Referer") == nil { request.setValue("https://quote.eastmoney.com/", forHTTPHeaderField:"Referer") }
        request.setValue("Mozilla/5.0 FireWatch/1.0", forHTTPHeaderField: "User-Agent")
        do {
            let data = try await load(request)
            try Task.checkCancellation()
            let result = try parse(data)
            recordHost(host,success:true)
            failures[host] = 0
            blocked.removeValue(forKey: host)
            return result
        } catch {
            try Task.checkCancellation()
            recordHost(host,success:false)
            failures[host, default: 0] += 1
            if failures[host, default: 0] >= 3 { blocked[host] = .now.advanced(by: .seconds(300)) }
            log.warning("行情源未返回有效结果，使用备用数据源。")
            throw error
        }
    }

    private var nextCalendarCheck = ContinuousClock.now

    func refreshCalendar() async {
        guard ContinuousClock.now >= nextCalendarCheck else { return }
        nextCalendarCheck = .now.advanced(by: .seconds(3600))
        do {
            let (notice, data) = try await request(ExchangeCalendar.address) { (try ExchangeCalendar.parse($0), $0) }
            ExchangeCalendar.install(notice)
            let path = workspace.database.deletingLastPathComponent().appendingPathComponent("sse-\(notice.year).notice")
            do { try data.write(to:path,options:.atomic) }
            catch { log.warning("无法缓存休市表，本次仍可使用已核验的日期。") }
        } catch {
            log.warning("休市表刷新失败，只使用已验证年度。")
        }
    }

    func company(_ query: CompanyQuery) async throws -> JSONValue {
        let key = ["company",query.section,query.symbol,query.cutoff,query.reportDate ?? ""].joined(separator:"/")
        if let hit = charts[key], hit.0 > .now { return hit.1 }
        if let pending = requests[key] { return try await pending.value }
        let task = Task {
            let financials = query.cn && ["financials","fundamentals"].contains(query.section)
            let kind = query.section + (query.reportDate.map { "/" + $0 } ?? "")
            let value: JSONValue
            do { value = try await query.fetch { req in try await self.send(req) { $0 } } }
            catch {
                try Task.checkCancellation()
                if financials || query.intel {
                    let db = try WorkspaceDatabase(file: workspace.marketURL, write: false)
                    if let row = try db.rows("SELECT payload,saved_at FROM market_snapshots WHERE symbol=? AND kind=?",
                                             [query.symbol,kind]).first,
                       var fields = try NativeWorkspace.decode(row["payload"]).objectValue, fields["symbol"] == .text(query.symbol) {
                        fields["stale"] = .bool(true)
                        fields["cached_at"] = row["saved_at"]
                        return JSONValue.object(fields)
                    }
                }
                throw CompanyQuery.failure
            }
            if financials || query.intel {
                let db = try WorkspaceDatabase(file: workspace.marketURL, write: true)
                let text = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
                let stamp = Date().ISO8601Format(PortfolioHistory.stampFormat)
                _ = try db.transaction(write: true, schema: 0) {
                    try db.rows("INSERT OR REPLACE INTO market_snapshots(symbol,kind,payload,saved_at) VALUES(?,?,?,?)",
                                [query.symbol,kind,text,stamp])
                }
            }
            return value
        }
        requests[key] = task
        defer { requests.removeValue(forKey: key) }
        let value = try await task.value
        if value["stale"] != .bool(true) {
            let seconds = query.intel ? 180 : query.section == "flow" ? 60 : query.section == "news" ? 300 : 900
            charts = charts.filter { $0.value.0 > .now }
            charts[key] = (.now.advanced(by: .seconds(seconds)),value)
        }
        return value
    }

    func series(_ query: NativeSeries, now: Date = Date()) async throws -> JSONValue {
        guard let address = query.address ?? query.yahooAddress else { throw APIError.offline }
        let key = address + "|" + query.period + "|" + query.basis + (query.daily ? "|" + query.latest(now) : "")
        if let hit = charts[key], hit.0 > .now { return hit.1 }
        if let pending = requests[key] { return try await pending.value }
        let task = Task {
            if !query.usesYahoo, query.address != nil {
                do {
                    return try await request(address) { data in
                        try query.parse(data, workspace: workspace, cutoff: query.daily ? now : Date())
                    }
                } catch {
                    try Task.checkCancellation()
                    guard query.yahooAddress != nil else { throw error }
                }
            }
            let ref = try NativeAsset(query.symbol,catalog:[:])
            let chart = try await yahoo(ref,period:query.daily ? "day":query.period,
                                        adjusted:query.daily && query.basis == "qfq" && !MarketSymbol.isIndex(query.symbol))
            return try query.importChart(chart,workspace:workspace,cutoff:now)
        }
        requests[key] = task
        defer { requests.removeValue(forKey: key) }
        let value = try await task.value
        charts = charts.filter { $0.value.0 > .now }
        if charts.count >= 64, let first = charts.keys.first { charts.removeValue(forKey: first) }
        charts[key] = (.now.advanced(by: .seconds(query.daily ? 30 : 2)), value)
        return value
    }

    static func domestic(_ symbol: String) -> Bool { symbol.wholeMatch(of: /(?:sh|sz|bj)[0-9]{6}/) != nil }

    func recentQuotes(at now: Date) -> [String:Quote] {
        history.compactMapValues { records in
            guard let quote = records.last, !quote.stale, let stamp = try? Date(quote.asOf, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: quote.asOf.contains("."))),
                  (0...60).contains(now.timeIntervalSince(stamp)) else { return nil }
            return quote
        }
    }

    func reference(_ symbol: String, stamp: String) -> Quote? {
        history[symbol]?.last { $0.asOf == stamp }
    }

    func retain(_ symbols: Set<String>) {
        if subscription != symbols {
            subscription = symbols
            nextCheck = .now
            nextExtra = .now
            extras = extras.filter { symbols.contains($0.key) }
        }
        history = history.filter { symbols.contains($0.key) }
        saved = saved.filter { symbols.contains($0.key) }
    }

    func quotes(_ symbols: Set<String>) async throws -> [Quote] {
        try await quoteDocuments(symbols).compactMap(Quote.init(value:))
    }

    func quoteDocuments(_ symbols: Set<String>) async throws -> [JSONValue] {
        let codes = symbols.compactMap(MarketSymbol.tencentCode)
        guard !symbols.isEmpty, symbols.count <= 120, codes.count == symbols.count else { throw APIError.invalidResponse }
        let address = "https://qt.gtimg.cn/q=" + Set(codes).sorted().joined(separator: ",")
        let result = try await request(address) { data in
            let now = Date()
            let batch = try Self.decodeQuotes(data, wanted: symbols, at: now).filter {
                guard let stamp = $0["as_of"]?.stringValue, let date = try? Date(stamp, strategy: .iso8601) else { return false }
                return date.timeIntervalSince(now) <= 10
            }
            guard !batch.isEmpty else { throw APIError.invalidResponse }
            return batch
        }
        let quotes = result.compactMap(Quote.init(value:))
        for quote in quotes {
            var recent = history[quote.symbol] ?? []
            if let last = recent.last {
                if last.asOf > quote.asOf { continue }
                if last.asOf == quote.asOf { recent.removeLast() }
            }
            if recent.count >= 32 { recent.removeFirst() }
            recent.append(quote)
            history[quote.symbol] = recent
        }
        let fresh = result.filter { entry in
            guard let id = entry["symbol"]?.stringValue, let stamp = entry["as_of"]?.stringValue else { return false }
            return Self.domestic(id) && saved[id] != String(stamp.prefix(16))
        }
        if !fresh.isEmpty {
            do {
                let db = try WorkspaceDatabase(file: workspace.marketURL, write: true)
                try db.transaction(write: true, schema: 0) {
                    for item in fresh {
                        guard let id = item["symbol"]?.stringValue, let now = item["received_at"]?.stringValue else { continue }
                        let json = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
                        try db.rows("""
                            INSERT INTO market_snapshots(symbol,kind,payload,saved_at) VALUES(?,'quote',?,?)
                            ON CONFLICT(symbol,kind) DO UPDATE SET payload=excluded.payload,saved_at=excluded.saved_at
                            WHERE json_extract(excluded.payload,'$.as_of') >= coalesce(json_extract(market_snapshots.payload,'$.as_of'),'')
                            """, [id, json, now])
                    }
                }
                for item in fresh {
                    if let symbol = item["symbol"]?.stringValue, let time = item["as_of"]?.stringValue {
                        saved[symbol] = String(time.prefix(16))
                    }
                }
            } catch { log.error("行情快照保存失败，保留原有缓存。") }
        }
        return result
    }

    static func decodeQuotes(_ data: Data, wanted: Set<String>, at: Date) throws -> [JSONValue] {
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        guard let text = String(data: data, encoding: encoding) else { throw APIError.invalidResponse }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        let codes = Dictionary(grouping: wanted.sorted(), by: MarketSymbol.tencentCode)
        var results = [JSONValue]()
        for match in text.matches(of: /v_([A-Za-z0-9_-]+)="([^"]*)"/) {
            let code = String(match.1)
            let live = code.hasPrefix("r_")
            let base = live ? String(code.dropFirst(2)) : code
            let hk = base.hasPrefix("hk"), us = base.hasPrefix("us")
            let regional = base.hasPrefix("jp") || base.hasPrefix("kr")
            let fields = match.2.split(separator: "~", omittingEmptySubsequences: false)
            guard fields.count > 30, let candidates = codes[base],
                  let id = candidates.first(where: { !regional || fields[2].uppercased() == $0 }) else { continue }
            let cn = domestic(id)
            let currency = cn ? "CNY" : hk ? "HKD" : us ? "USD" : base.hasPrefix("jp") ? "JPY" : "KRW"
            let quoted = hk && fields.count > 75 ? String(fields[75]) : currency
            parser.timeZone = us ? TimeZone(identifier: "America/New_York") : hk ? TimeZone(identifier: "Asia/Hong_Kong") : NativeStrategy.zone
            parser.dateFormat = cn ? "yyyyMMddHHmmss" : hk ? "yyyy/MM/dd HH:mm:ss" : "yyyy-MM-dd HH:mm:ss"
            guard let date = parser.date(from: String(fields[30])), parser.string(from: date) == fields[30],
                  let price = Double(fields[3]), let close = Double(fields[4]), let lots = Double(fields[6]),
                  price.isFinite, close.isFinite, price > 0, close > 0, (price / close * 100).isFinite,
                  lots >= 0, lots < 1e25 else { continue }
            func field(_ index: Int, _ factor: Double = 1) -> JSONValue {
                guard fields.indices.contains(index), let n = Double(fields[index]), n != 0, (n * factor).isFinite else { return .null }
                return .number(n * factor)
            }
            let age = at.timeIntervalSince(date)
            let iso = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: .gmt)
            var row: [String: JSONValue] = [
                "symbol": .text(id), "name": .text(fields[1].isEmpty ? id : String(fields[1])),
                "price": .number(price), "previous_close": .number(close), "change_pct": .number((price / close - 1) * 100),
                "volume": .number(lots.rounded(.towardZero) * (cn ? 100 : 1)), "currency": .text(currency),
                "quote_currency": .text(["HKD", "USD", "CNY"].contains(quoted) ? quoted : currency),
                "source": .text("tencent"), "source_url": .text("https://qt.gtimg.cn/q=" + code), "realtime": .bool(live),
                "as_of": .text(date.ISO8601Format(iso).replacingOccurrences(of: "Z", with: "+00:00")),
                "received_at": .text(at.ISO8601Format(iso)), "stale": .bool(age > (live ? 60 : 12) || age < -10),
                "open": field(5), "high": field(33), "low": field(34)
            ]
            if regional { results.append(.object(row)); continue }
            row["amplitude_pct"] = field(43)
            row["turnover_amount"] = field(37, cn ? 10000 : 1)
            if cn, fields.count > 35 {
                let parts = fields[35].split(separator: "/", omittingEmptySubsequences: false)
                if parts.count == 3, let total = Double(parts[2]), total.isFinite, total != 0 { row["turnover_amount"] = .number(total) }
            }
            if !MarketSymbol.isIndex(id) {
                row["turnover_pct"] = field(38)
                row["pe"] = field(39)
                row["pb"] = field(cn ? 46 : 47)
                if cn {
                    row["limit_up"] = field(47)
                    row["limit_down"] = field(48)
                    row["relative_volume"] = field(49)
                }
                row["float_cap"] = field(44, 1e8)
                row["market_cap"] = field(45, 1e8)
                for (side, first) in [("bid",9),("ask",19)] {
                    row[side] = .array((0..<(cn ? 5 : 1)).map { depth -> JSONValue in
                        let index = first + depth * 2
                        let price = field(index)
                        guard (price.doubleValue ?? 0) > 0 else { return .null }
                        return .object(["price": price, "size": field(index + 1, cn ? 100 : 1)])
                    })
                }
            }
            results.append(.object(row))
        }
        guard !results.isEmpty else { throw APIError.invalidResponse }
        return results
    }
}
