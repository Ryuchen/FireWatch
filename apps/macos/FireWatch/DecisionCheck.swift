import Foundation

struct DecisionObservation: Sendable {
    let rule: String
    let day: String
    let status: DecisionCheck.Status
    let detail: String
}

struct DecisionDay: Sendable {
    enum Phase: String, CaseIterable {
        case pre = "盘前", trading = "盘中", post = "盘后", closed = "休市", unknown = "日历待核验"
    }
    var calendar: Calendar
    var holidays: JSONValue

    init() throws {
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NativeStrategy.zone
        guard let holidays = try NativeWorkspace.resource("ResearchCatalog")["holidays"] else { throw APIError.invalidResponse }
        self.holidays = holidays
    }

    func phase(_ date: Date) -> Phase {
        let day = date.ISO8601Format(PortfolioHistory.dayFormat)
        guard let closed = holidays[String(day.prefix(4))]?.arrayValue else { return .unknown }
        if calendar.isDateInWeekend(date) || closed.contains(.text(day)) { return .closed }
        let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        return minute < 570 ? .pre : minute < 900 ? .trading : .post
    }

    func previous20(_ day: String) -> [String] {
        guard var date = try? PortfolioHistory.parseDay(day) else { return [] }
        var dates = [String]()
        while dates.count < 20 {
            date.addTimeInterval(-86400)
            switch phase(date) {
            case .unknown: return []
            case .closed: continue
            default: dates.append(date.ISO8601Format(PortfolioHistory.dayFormat))
            }
        }
        return dates.reversed()
    }
}

struct DecisionPrices: Sendable {
    struct Point: Sendable {
        let close: Double
        let volume: Double?
        let source: String
    }
    let prices: [String:Point]

    init(_ result: JSONValue, symbol: String) {
        guard result["symbol"] == .text(symbol), result["period"] == .text("day"),
              result["currency"] == .text("CNY"), result["adjustment"] == .text("raw"),
              result["stale"] == .bool(false), let rows = result["rows"]?.arrayValue,
              let source = result["source"]?.stringValue, !source.isEmpty else { prices = [:]; return }
        var values = [String:Point]()
        var seen = Set<String>()
        for row in rows {
            guard let day = row["time"]?.stringValue else { continue }
            guard seen.insert(day).inserted else { values[day] = nil; continue }
            guard let close = row["close"]?.doubleValue, close.isFinite, close > 0 else { continue }
            let volume = row["volume"]?.doubleValue
            values[day] = Point(close: close, volume: volume.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
                                source: row["provider"]?.stringValue ?? source)
        }
        prices = values
    }

    static func load(symbol: String, feed: NativeFeed?, workspace: NativeWorkspace, now: Date,
                     days: Set<String>) async throws -> Self {
        guard let query = NativeSeries("/api/market/series?symbol=\(symbol)&period=day&adjustment=raw"), query.mainland else {
            throw NativeDecision.invalid
        }
        let db = try WorkspaceDatabase(file: workspace.marketURL, write: false)
        func warehouse(_ cutoff: Date) throws -> DecisionPrices {
            let bars = try db.transaction(write: false, schema: 0) {
                try db.rows("""
                    SELECT b.ts AS time,b.close,b.volume,b.provider FROM bars b JOIN bar_coverage c
                    ON b.symbol=c.symbol AND b.basis=c.basis
                    WHERE b.symbol=? AND b.basis='raw' AND b.ts<=? AND b.ts>=?
                      AND b.ts BETWEEN c.first_ts AND c.last_ts AND c.rows>0 AND b.provider<>''
                      AND b.low>0 AND b.low<=min(b.open,b.close) AND b.high>=max(b.open,b.close)
                      AND julianday(c.synced_at)>=julianday(b.ts||'T15:00:00+08:00') AND julianday(c.synced_at)<=julianday(?)
                    """,[symbol,query.latest(now),days.min() ?? "",cutoff.ISO8601Format(.init(includingFractionalSeconds: true))])
            }
            return Self(.object(["symbol":.text(symbol),"period":.text("day"),"adjustment":.text("raw"),
                "currency":.text("CNY"),"stale":.bool(false),"source":.text("本机日线仓库"),"rows":.array(bars.map(JSONValue.object))]),symbol:symbol)
        }
        let cached = try warehouse(now)
        guard let feed, !days.isSubset(of: cached.prices.keys) else { return cached }
        do {
            let value = try await feed.series(query)
            guard value["stale"] == .bool(false), value["adjustment"] == .text("raw"), value["symbol"] == .text(symbol),
                  value["currency"] == nil || value["currency"] == .text("CNY") else { return cached }
        } catch {
            try Task.checkCancellation()
            return cached
        }
        return try warehouse(max(now,Date()))
    }
}

struct DecisionBalance: Codable, Sendable {
    let cash: Int
    let positions: [String:Int]
}

struct DecisionClaim: Codable, Sendable {
    let ref: DecisionRef
    let lease: String
    let plan: DecisionPlan
    let start: String
    let cursor: String?
    let days: [String]
    let gaps: [String]
    let balances: [String:DecisionBalance]
    let due: Bool
    let expired: Bool
    let disclosures: Bool

    func evaluate(_ series: [String:DecisionPrices], calendar: DecisionDay, filings: JSONValue? = nil) -> [DecisionObservation] {
        var results = [DecisionObservation]()
        func add(_ rule: String, _ day: String, _ hit: Bool?, _ text: String) {
            results.append(.init(rule: rule, day: day, status: hit.map { $0 ? .hit : .clear } ?? .unknown, detail: text))
        }
        if due { add("due", plan.due, true, "已到复核日 · \(plan.criterion.isEmpty ? plan.thesis : plan.criterion)") }
        if expired { add("expiry", plan.expires, true, "有效期已结束，请核对计划执行情况") }
        for day in gaps {
            let missing = (try? PortfolioHistory.parseDay(day)).map { calendar.phase($0) == .unknown } ?? true
            add("calendar",day, missing ? nil : false, missing ? "交易日历缺失，从该日暂停行情核验" : "已补齐交易日历")
        }
        for day in days {
            let point = series[plan.symbol]?.prices[day]
            let source = point.map { "\(plan.symbol) · CNY 不复权 · \($0.source) · 上海收盘" } ?? ""
            if !plan.closeAbove.isEmpty {
                if let point, let threshold = Double(plan.closeAbove) {
                    add("price",day,point.close > threshold,"收盘 \(point.close) 元 · 严格高于 \(plan.closeAbove) 元 · \(source)")
                } else { add("price",day,nil,"缺少当日可核验的不复权收盘价（CNY）") }
            }
            if plan.volumeBreakout {
                let prior = calendar.previous20(day)
                let history = prior.compactMap { series[plan.symbol]?.prices[$0]?.volume }
                let mean = history.reduce(0,+) / 20
                if let volume = point?.volume, history.count == 20, mean.isFinite, mean > 0 {
                    let basis = "\(prior.first ?? "") 至 \(prior.last ?? "")"
                    add("volume",day,volume >= mean * 1.5,"突破量比 \(String(format: "%.2f",volume / mean)) 倍 · 当日量 \(volume) / 前 20 日均量 \(mean) · 阈值 1.5 倍 · \(basis) · \(source)")
                } else { add("volume",day,nil,"突破量比缺少可核验的成交量，前 20 日已覆盖 \(history.count) 日") }
            }
            if let limit = plan.weightLimit {
                guard let balance = balances[day] else { add("weight",day,nil,"收盘时模拟账户余额不可还原"); continue }
                var holdings = [String:Int]()
                for (symbol,count) in balance.positions {
                    holdings[symbol] = series[symbol]?.prices[day].flatMap { Money.fillCents(price:String($0.close),quantity:count) }
                }
                let total = holdings.values.reduce(Decimal(balance.cash)) { $0 + Decimal($1) }
                guard holdings.count == balance.positions.count, total > 0 else {
                    add("weight",day,nil,"同币种收盘估值不完整或总资产为零 · 覆盖 \(holdings.count)/\(balance.positions.count) 只")
                    continue
                }
                let weight = Decimal(holdings[plan.symbol] ?? 0) * 100 / total
                add("weight",day,weight > Decimal(limit),"模拟仓位 \(String(format:"%.2f",NSDecimalNumber(decimal:weight).doubleValue))% · 上限 \(limit)% · 含现金 · CNY 不复权 · \(source)")
            }
        }
        if disclosures {
            let reports = filings?["financials"]?.arrayValue
            let items = filings?["items"]?.arrayValue
            let valid = filings?["symbol"] == .text(plan.symbol) && filings?["stale"] != .bool(true)
            let available = valid && items != nil && reports != nil && !(items ?? []).isEmpty
            add("disclosure",start,available ? false : nil, available ? "巨潮资讯 · 仅覆盖最近公告及定期报告" : "公告或财报资料不完整，请手动复核")
            if valid {
                var seen = Set<String>()
                for item in (items ?? []) + (reports ?? []) {
                    guard let date = item["date"]?.stringValue, date >= start, date <= (plan.expires.isEmpty ? plan.due : plan.expires),
                          let title = item["title"]?.stringValue, let url = item["url"]?.stringValue,
                          url.hasPrefix("https://static.cninfo.com.cn/"), seen.insert(url).inserted else { continue }
                    add("filing-" + url,date,true,"新披露材料 · \(title.prefix(200)) · \(url)")
                }
            }
        }
        return results
    }
}
