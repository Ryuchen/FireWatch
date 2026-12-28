import Foundation

struct PortfolioSimulation {
    typealias Row = [String: JSONValue]
    typealias Match = (row: Row, enter: Bool)
    struct Day {
        let eligible: Int
        let rows: [Match]
        let gaps: [String: [String]]
        let memberships: [String: [String]]
    }
    struct Tape {
        let raw: [String: Bar]
        let adjusted: [Bar]
        let offsets: [String: Double]
        let minutes: [String: Double]
    }

    let history: JSONValue
    let sessions: [String]
    let tapes: [String: Tape]
    let groups: [JSONValue]
    let capital: Int
    let engine: Int
    let spec: JSONValue
    let template: String
    let benchmark: [String: Double]
    let signals: [String: Day]
    let rules: Row
    static let invalid = PortfolioHistory.invalid

    init(_ history: JSONValue, plan: JSONValue? = nil) throws {
        guard let records = history["instruments"]?.objectValue, (1...100).contains(records.count),
              let periods = history["sessions"]?.arrayValue, !periods.isEmpty, periods.count <= 366,
              let capital = history["capital"]?.intValue, (100...10_000_000_000).contains(capital),
              let index = history["benchmark"]?.arrayValue else { throw Self.invalid }
        self.history = history
        self.capital = capital
        let sessions = periods.compactMap(\.stringValue)
        guard sessions.count == periods.count, sessions == Set(sessions).sorted() else { throw Self.invalid }
        self.sessions = sessions
        var settings = history["definition"]?["spec"]?.objectValue ?? [:]
        if let plan { settings["plan"] = plan }
        let spec = try NativeStrategy.spec(.object(settings))
        guard let template = spec["strategy"]?["template"]?.stringValue, let rules = spec["rules"]?.objectValue else { throw Self.invalid }
        self.template = template
        self.spec = spec
        self.rules = rules
        let groups = history["groups"]?.arrayValue ?? []
        self.groups = groups
        engine = groups.isEmpty ? 1 : groups.contains { $0["catalog_board"] != nil } ? 3 : 2
        var benchmark = [String: Double]()
        for value in index {
            guard let day = value["date"]?.stringValue, let close = value["close"]?.doubleValue, close > 0,
                  benchmark.updateValue(close, forKey: day) == nil else { throw Self.invalid }
        }
        self.benchmark = benchmark
        var tapes = [String: Tape]()
        for (id, record) in records {
            func bars(_ key: String) throws -> [Bar] {
                guard let rows = record[key]?.arrayValue, rows.count <= 40000 else { throw Self.invalid }
                return try rows.map { row in
                    guard let b = Bar(value: row), b.volume >= 0, b.high >= max(b.open,b.close), b.low <= min(b.open,b.close),
                          key == "qfq" || b.low > 0 else { throw Self.invalid }
                    return b
                }
            }
            let raw = try bars("raw"), adjusted = try bars("qfq"), m15 = try bars("m15")
            guard raw.map(\.time) == adjusted.map(\.time), Set(raw.map(\.time)).count == raw.count else { throw Self.invalid }
            let offsets = zip(raw, adjusted).map { ($0.time, $0.close - $1.close) }
            tapes[id] = Tape(raw: Dictionary(uniqueKeysWithValues: raw.map { ($0.time, $0) }), adjusted: adjusted,
                             offsets: Dictionary(uniqueKeysWithValues: offsets),
                             minutes: Dictionary(m15.map { (String($0.time.prefix(16)), $0.close) }, uniquingKeysWith: { _, last in last }))
        }
        self.tapes = tapes
        var signals = [String: Day]()
        let dates = benchmark.keys.sorted()
        for day in sessions {
            try Task.checkCancellation()
            let membership = Self.memberships(groups, day: day, symbols: Array(tapes.keys))
            let calendar = dates.prefix { $0 <= day }
            var rows = [Row]()
            for symbol in membership.keys.sorted() where !benchmark.isEmpty {
                guard let tape = tapes[symbol] else { throw Self.invalid }
                let window = tape.adjusted.prefix { $0.time <= day }
                let offset = window.last.flatMap { tape.offsets[$0.time] } ?? 0
                let daily = try window.map { bar -> Bar in
                    func price(_ v: Double) -> JSONValue {
                        let n = v + offset
                        return .number((n * 10000).rounded(.toNearestOrEven) / 10000)
                    }
                    guard let adjusted = Bar(value: .object(["time": .text(bar.time), "open": price(bar.open), "close": price(bar.close),
                                                            "high": price(bar.high), "low": price(bar.low), "volume": .number(bar.volume)])),
                          adjusted.low > 0 else { throw Self.invalid }
                    return adjusted
                }
                let trend = spec["plan"]?["depth"] == .text("light") ? (0,0) : Self.trend(tape.minutes, days: Array(calendar))
                var row = Self.candidate(symbol: symbol, bars: daily, benchmark: benchmark, trend: trend)
                if template != "breakout" { row["factors"] = .object(Indicators.snapshot(bars: daily, parameters: spec["strategy"]?["parameters"])) }
                rows.append(row)
            }
            signals[day] = try Self.rank(rows, day: day, spec: spec, membership: membership,
                                         grouped: !groups.isEmpty, strict: history["ranking_policy"] != nil)
        }
        self.signals = signals
    }

    static func memberships(_ groups: [JSONValue], day: String, symbols: [String]) -> [String: [String]] {
        if groups.isEmpty { return Dictionary(uniqueKeysWithValues: symbols.map { ($0, ["所选样本"]) }) }
        var result = [String: [String]]()
        for group in groups {
            guard let name = group["name"]?.stringValue else { continue }
            let changes = group["membership"]?.arrayValue
            let point = changes?.last { ($0["date"]?.stringValue ?? "") <= day }
            let members = changes == nil ? group["symbols"] : point?["symbols"]
            for id in members?.arrayValue?.compactMap(\.stringValue) ?? [] { result[id, default: []].append(name) }
        }
        return result
    }

    // Missing intervals must never be skipped when testing the last 30 complete candles.
    static func trend(_ minutes: [String: Double], days: [String]) -> (Int,Int) {
        guard !minutes.isEmpty else { return (0,0) }
        var bullish = 0, comparable = 0
        for count in [1,2,4] {
            var closes = [Double]()
            loop: for day in days.reversed() {
                for start in [780,570] {
                    for end in stride(from: 8, through: count, by: -count) {
                        var close = 0.0
                        for i in (end-count+1)...end {
                            let time = start + i * 15
                            let key = day + String(format: "T%02d:%02d", time / 60, time % 60)
                            guard let value = minutes[key] else { break loop }
                            close = value
                        }
                        closes.append(close)
                        if closes.count == 30 { break loop }
                    }
                }
            }
            guard closes.count == 30 else { continue }
            comparable += 1
            let averages = [1,5,10,20,30].map { closes.prefix($0).reduce(0,+) / Double($0) }
            if zip(averages,averages.dropFirst()).allSatisfy({ $0 > $1 }) { bullish += 1 }
        }
        return (bullish,comparable)
    }

    static func candidate(symbol: String, bars: [Bar], benchmark: [String: Double], trend: (Int,Int)) -> Row {
        var row: Row = ["symbol": .text(symbol), "name": .null, "date": .null, "close": .null, "prior_high": .null,
                        "rvol": .null, "excess_5": .null, "adjustment": .text("qfq"),
                        "bullish": .number(Double(trend.0)), "comparable": .number(Double(trend.1))]
        guard let last = bars.last else { return row }
        row["date"] = .text(last.time)
        row["close"] = .number(last.close)
        let common = bars.filter { benchmark[$0.time] != nil }
        if common.count > 5, let old = common.dropLast(5).last, let price = benchmark[last.time],
           let reference = benchmark[old.time], old.close > 0, reference > 0 {
            row["excess_5"] = .number((last.close / old.close - price / reference) * 100)
        }
        let prior = bars.dropLast().suffix(20)
        if prior.count == 20, let high = prior.map(\.high).max() {
            let average = prior.reduce(0.0) { $0 + $1.volume } / 20
            row["prior_high"] = .number(high)
            if average > 0 {
                let ratio = last.volume / average
                row["rvol"] = .number(ratio)
                row["state"] = .text(last.close > high ? (ratio >= 1.5 ? "confirmed" : "breakout") : "watch")
            }
        }
        return row
    }

    static func assess(_ row: inout Row, criteria: Row) {
        guard !criteria.isEmpty else { return }
        var failed = [String](), unknown = [String]()
        if criteria["breakout"] == .text("confirmed"), row["state"] != .text("confirmed") { failed.append("未达放量收盘突破") }
        if criteria["breakout"] == .text("close"), row["state"] == .text("watch") { failed.append("尚未收盘突破") }
        for (key,field,name) in [("min_rvol","rvol","量比"),("min_excess_5","excess_5","近 5 期超额")] {
            guard let threshold = criteria[key]?.doubleValue else { continue }
            guard let value = row[field]?.doubleValue else { unknown.append(name + "资料不足"); continue }
            if value < threshold { failed.append(name + "低于 " + String(format: "%g", threshold)) }
        }
        if let n = criteria["min_bullish"]?.intValue, let actual = row["bullish"]?.intValue, actual < n {
            if actual + 3 - (row["comparable"]?.intValue ?? 0) < n { failed.append("严格多头少于 \(n) 个周期") }
            else { unknown.append("缺少足够分钟周期证据") }
        }
        row["match"] = .text(!failed.isEmpty ? "fail" : unknown.isEmpty ? "pass" : "unknown")
        row["match_reasons"] = .array((failed + unknown).map(JSONValue.text))
    }

    static func precedes(_ a: Row, _ b: Row) -> Bool {
        let states = ["confirmed":2, "breakout":1, "watch":0]
        let x = states[a["state"]?.stringValue ?? ""] ?? -1, y = states[b["state"]?.stringValue ?? ""] ?? -1
        if x != y { return x > y }
        for key in ["bullish","excess_5","rvol"] {
            let m = a[key]?.doubleValue ?? -.infinity, n = b[key]?.doubleValue ?? -.infinity
            if m != n { return m > n }
        }
        return (a["symbol"]?.stringValue ?? "") < (b["symbol"]?.stringValue ?? "")
    }

    static func rank(_ all: [Row], day: String, spec: JSONValue, membership: [String: [String]], grouped: Bool, strict: Bool) throws -> Day {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NativeStrategy.zone
        let weekday = calendar.component(.weekday, from: try PortfolioHistory.parseDay(day))
        let check = spec["entry_day"]?.stringValue ?? "daily"
        let due = check == "daily" || ["sun","mon","tue","wed","thu","fri","sat"][weekday-1] == check
        let criteria = spec["plan"]?["criteria"]?.objectValue ?? [:]
        let strategy = spec["strategy"]
        let template = strategy?["template"]?.stringValue ?? "breakout"
        var gaps = [String: [String]](), ranks = [String: Int]()
        let latest = all.compactMap { $0["date"]?.stringValue }.max()
        var rows = latest == day ? all.filter { $0["date"] == .text(day) && $0["rvol"]?.doubleValue != nil }.sorted(by: precedes) : []
        func base(_ row: Row) -> Bool {
            row["state"] == .text("confirmed") || (criteria["breakout"] == .text("close") && row["state"] == .text("breakout"))
        }
        for i in rows.indices {
            rows[i]["rank"] = .number(Double(i + 1))
            assess(&rows[i], criteria: criteria)
        }
        if due && strict {
            let covered = Set(rows.filter { !base($0) || $0["match"] != .text("unknown") }.compactMap { $0["symbol"]?.stringValue })
            for id in membership.keys.sorted() where !covered.contains(id) {
                for group in membership[id] ?? [] { gaps[group, default: []].append(id) }
            }
        }
        if !criteria.isEmpty { rows.sort { $0["match"] == .text("pass") && $1["match"] != .text("pass") } }
        var result = [Match]()
        for var row in rows {
            guard let id = row["symbol"]?.stringValue else { throw invalid }
            let matches = row["match"] == nil || row["match"] == .text("pass")
            var enter = due && matches && base(row)
            if template != "breakout" {
                let (approved,reason) = try entry(row["factors"], strategy: strategy)
                enter = due && matches && approved
                row["entry_signal"] = .bool(enter)
                row["signal_reason"] = .text(reason)
                if !enter { row["entry_reason"] = .text(due ? reason : "非约定入场检查日") }
            } else if !criteria.isEmpty || check != "daily" {
                row["entry_signal"] = .bool(enter)
                if base(row) && !enter {
                    let why = row["match_reasons"]?.arrayValue?.compactMap(\.stringValue).joined(separator: "、") ?? ""
                    row["entry_reason"] = .text(due ? why : "非约定入场检查日")
                }
            }
            if enter {
                var pending = [JSONValue](), groupRanks = Row()
                for group in membership[id] ?? [] {
                    if gaps[group] != nil { pending.append(.text(group)) }
                    else {
                        ranks[group, default: 0] += 1
                        groupRanks[group] = .number(Double(ranks[group] ?? 0))
                    }
                }
                if grouped { row["group_ranks"] = .object(groupRanks) }
                if !pending.isEmpty { row["pending_groups"] = .array(pending) }
            }
            result.append((row,enter))
        }
        if template != "breakout" {
            func metric(_ row: Row) -> Double {
                let f = row["factors"]
                if template == "rsi_reversion" { return f?["strategy_rsi"]?.doubleValue ?? .infinity }
                if template == "boll_reversion" {
                    guard let lower = f?["strategy_boll_lower"]?.doubleValue, lower != 0,
                          let close = f?["close"]?.doubleValue else { return .infinity }
                    return (close - lower) / lower
                }
                return -(f?["strategy_macd_dif"]?.doubleValue ?? -.infinity)
            }
            result.sort { a,b in
                if a.enter != b.enter { return a.enter }
                let x = metric(a.row), y = metric(b.row)
                if x != y { return x < y }
                return (a.row["symbol"]?.stringValue ?? "") < (b.row["symbol"]?.stringValue ?? "")
            }
            for i in result.indices { result[i].row["rank"] = .number(Double(i + 1)) }
        }
        return Day(eligible: rows.count, rows: result, gaps: gaps, memberships: membership)
    }

    static func entry(_ factors: JSONValue?, strategy: JSONValue?) throws -> (Bool,String) {
        let p = strategy?["parameters"]
        switch strategy?["template"]?.stringValue {
        case "ma_cross":
            guard let dif = factors?["strategy_macd_dif"]?.doubleValue, let prior = factors?["previous_strategy_macd_dif"]?.doubleValue else {
                return (false,"MACD 资料不足")
            }
            guard let fast = p?["fast"]?.intValue, let slow = p?["slow"]?.intValue else { throw invalid }
            return dif > 0 && prior <= 0 ? (true,"DIF 上穿零轴 · EMA\(fast)/EMA\(slow)") : (false,"未发生新的 DIF 上穿")
        case "rsi_reversion":
            guard let period = p?["period"]?.intValue, let floor = p?["oversold"]?.doubleValue else { throw invalid }
            guard let value = factors?["strategy_rsi"]?.doubleValue else { return (false,"RSI\(period) 资料不足") }
            return value <= floor ? (true,"RSI\(period) ≤ \(String(format: "%g", floor)) · 超卖观察") : (false,"RSI\(period) 未进入超卖区")
        case "boll_reversion":
            guard let close = factors?["close"]?.doubleValue, let lower = factors?["strategy_boll_lower"]?.doubleValue else { return (false,"BOLL 资料不足") }
            return close < lower ? (true,"收盘跌破 BOLL 下轨 · 均值回归观察") : (false,"收盘未跌破 BOLL 下轨")
        default: throw invalid
        }
    }
}
