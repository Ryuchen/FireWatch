import Foundation

enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else { self = .array(try container.decode([JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { return object[key] }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    var intValue: Int? { doubleValue.flatMap { Int(exactly: $0) } }
    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        if case .number(let value) = self { return value != 0 }
        return nil
    }
    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }
    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }
}

extension JSONValue {
    static func text(_ value: String) -> JSONValue { .string(value) }
    static func boolean(_ value: Bool) -> JSONValue { .bool(value) }

    var displayText: String {
        switch self {
        case .string(let value): value
        case .number(let value): String(format: "%.4f", value).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression).replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
        case .bool(let value): value ? "是" : "否"
        case .null: "—"
        case .array(let values): values.map(\.displayText).joined(separator: "、")
        case .object(let object): object.sorted(by: { $0.key < $1.key }).map { "\($0.key)：\($0.value.displayText)" }.joined(separator: "；")
        }
    }

    var errorMessage: String? {
        if let text = stringValue { return text }
        return self["message"]?.stringValue ?? displayText
    }
}

extension Error {
    var fireWatchMessage: String { (self as? APIError)?.message ?? localizedDescription }
}

enum Quantity {
    static func format(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let abs = Swift.abs(value)
        if abs >= 1e12 { return String(format: "%.2f", value / 1e12) + "万亿" }
        if abs >= 1e8 { return String(format: "%.2f", value / 1e8) + "亿" }
        if abs >= 1e4 { return String(format: "%.2f", value / 1e4) + "万" }
        return String(format: "%.0f", value)
    }
}

enum Money {
    static func cents(from raw: String) -> Int? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^[0-9]{1,10}(?:\.[0-9]{1,2})?$"#
        guard value.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard let yuan = Int(parts[0]), yuan <= 100_000_000_000 else { return nil }
        let fraction = parts.count == 1 ? 0 : Int(parts[1].padding(toLength: 2, withPad: "0", startingAt: 0)) ?? 0
        return yuan * 100 + fraction
    }

    static func decimalString(_ cents: Int) -> String {
        let amount = cents.magnitude
        return "\(cents < 0 ? "-" : "")\(amount / 100).\(String(format: "%02d", amount % 100))"
    }

    static func fillCents(price: String, quantity: Int, maximum: Int = 10_000_000_000_000) -> Int? {
        guard (1...10_000_000).contains(quantity),
              price.range(of: #"^[0-9]{1,10}(?:\.[0-9]{1,4})?$"#, options: .regularExpression) != nil,
              let unit = Decimal(string: price, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var exact = unit * Decimal(quantity) * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &exact, 0, .plain)
        guard rounded > 0, rounded <= Decimal(maximum) else { return nil }
        return NSDecimalNumber(decimal: rounded).intValue
    }

    static func format(_ cents: Int, currency: String = "CNY") -> String {
        let sign = cents < 0 ? "-" : ""
        let symbol = switch currency {
        case "CNY": "¥"
        case "USD": "$"
        case "HKD": "HK$"
        case "SGD": "S$"
        case "KRW": "₩"
        default: currency + " "
        }
        let amount = cents.magnitude
        let whole = String(amount / 100).replacingOccurrences(of: "(?<=\\d)(?=(\\d{3})+$)", with: ",", options: .regularExpression)
        return "\(sign)\(symbol)\(whole).\(String(format: "%02d", amount % 100))"
    }

    static func percent(_ value: Double?, digits: Int = 2) -> String {
        guard let value, value.isFinite else { return "—" }
        return "\(value >= 0 ? "+" : "")\(String(format: "%.\(digits)f", value))%"
    }
}

enum WorkspaceSection: String, CaseIterable, Identifiable {
    case today, decisions, statements, reviews
    case overview, stocks, briefs, research, mind, skills, paper, portfolio, allocation, evolution, tracking, dataSources, settings
    static let groups: [[WorkspaceSection]] = [
        [.today,.briefs,.tracking], [.overview,.stocks], [.research,.mind,.skills], [.decisions],
        [.paper,.allocation,.statements], [.reviews], [.portfolio,.evolution], [.settings,.dataSources]
    ]
    var tabs: [WorkspaceSection] { Self.groups.first { $0.contains(self) } ?? [self] }
    var sidebarTitle: String {
        switch self {
        case .overview: "市场"
        case .research: "研究"
        case .paper: "组合"
        case .portfolio: "实验室"
        default: title
        }
    }
    var id: String { rawValue }
    var title: String {
        switch self {
        case .decisions: "决策"
        case .today: "今日"
        case .statements: "券商台账"
        case .reviews: "复盘"
        case .overview: "市场观测台"
        case .stocks: "股票池"
        case .briefs: "计划与复盘"
        case .research: "研究空间"
        case .mind: "选股脑图"
        case .skills: "技能库"
        case .paper: "模拟盘"
        case .portfolio: "策略回测"
        case .allocation: "组合优化"
        case .evolution: "进化实验室"
        case .tracking: "跟踪任务"
        case .dataSources: "数据源"
        case .settings: "设置"
        }
    }
    var icon: String {
        switch self {
        case .decisions: "doc.text"
        case .today: "calendar-days"
        case .statements: "banknote"
        case .reviews: "circle-check"
        case .overview: "radio-tower"
        case .stocks: "square.stack.3d.up"
        case .briefs: "calendar.badge.clock"
        case .research: "book.open"
        case .mind: "point.topleft.down.curve.to.point.bottomright.up"
        case .skills: "point.3.connected.trianglepath.dotted"
        case .paper: "wallet.pass"
        case .portfolio: "activity"
        case .allocation: "chart.pie"
        case .evolution: "git-branch"
        case .tracking: "clock.arrow.2.circlepath"
        case .dataSources: "database"
        case .settings: "gearshape.2"
        }
    }
}

enum Market: String, CaseIterable, Identifiable {
    case CN, US, HK, JP, KR, SG
    var id: String { rawValue }
    var title: String {
        switch self {
        case .CN: "A 股"
        case .US: "美股"
        case .HK: "港股"
        case .JP: "日本"
        case .KR: "韩国"
        case .SG: "新加坡"
        }
    }
    var currency: String {
        switch self {
        case .CN: "CNY"
        case .US: "USD"
        case .HK: "HKD"
        case .JP: "JPY"
        case .KR: "KRW"
        case .SG: "SGD"
        }
    }
    var indices: [String] {
        switch self {
        case .CN: ["sh000001", "sz399001", "sz399006", "sh000300", "sh000688", "sz399107"]
        case .US: ["IXIC", "INX", "DJI"]
        case .HK: ["HSI.HK", "HSCEI.HK", "HSTECH.HK"]
        case .JP: ["N225.JP", "NKVI.JP"]
        case .KR: ["KOSPI.KR", "KOSPI200.KR", "KOSDAQ.KR"]
        case .SG: ["STI.SG", "FSTM.SG", "SGDOW.SG"]
        }
    }
}

enum StrategyTemplate: String, CaseIterable, Identifiable {
    case breakout
    case maCross = "ma_cross"
    case rsiReversion = "rsi_reversion"
    case bollReversion = "boll_reversion"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .breakout: "放量突破"
        case .maCross: "EMA 趋势交叉"
        case .rsiReversion: "RSI 均值回归"
        case .bollReversion: "BOLL 均值回归"
        }
    }
}

struct WatchStock: Identifiable, Equatable, Codable {
    let symbol: String
    let name: String
    let sector: String
    var id: String { symbol }
}

struct BrokerAccount: Identifiable, Equatable {
    let id: String
    let name: String
    let broker: String
    var stocks: [WatchStock]
    var buyBps: Double? = nil
    var sellBps: Double? = nil
    var minimumCents: Int? = nil
    static let local = BrokerAccount(id: "default", name: "我的研究", broker: "本机工作区", stocks: [])

    var shortLabel: String {
        if broker.isEmpty || broker == name { return name }
        return "\(broker) · \(name)"
    }

    var feeSummaryText: String {
        guard let buy = buyBps, let sell = sellBps, let minimumCents else { return "费率未设置" }
        func clean(_ value: Double) -> String {
            value.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", value) : String(format: "%g", value)
        }
        let minYuan = String(format: "%.2f", Double(minimumCents) / 100)
        return "买 \(clean(buy)) bp · 卖 \(clean(sell)) bp · 最低 \(minYuan) 元"
    }
}

struct OrderBookLevel: Identifiable, Equatable {
    let price: Double
    let size: Double
    var id: String { "\(price)-\(size)" }

    init?(value: JSONValue) {
        guard let price = value["price"]?.doubleValue, let size = value["size"]?.doubleValue else { return nil }
        self.price = price
        self.size = size
    }
}

struct Quote: Identifiable, Equatable {
    let symbol: String
    let name: String
    let price: Double?
    let changePct: Double?
    let currency: String
    let asOf: String
    let source: String
    var stale: Bool
    let previousClose: Double?
    let open: Double?
    let high: Double?
    let low: Double?
    let volume: Double?
    let turnoverAmount: Double?
    let marketCap: Double?
    let floatCap: Double?
    let turnoverPct: Double?
    let amplitudePct: Double?
    let relativeVolume: Double?
    let pe: Double?
    let pb: Double?
    let limitUp: Double?
    let limitDown: Double?
    private(set) var bestBid: OrderBookLevel?
    private(set) var bestAsk: OrderBookLevel?
    let bid: [OrderBookLevel]
    let ask: [OrderBookLevel]
    var id: String { symbol }

    init?(value: JSONValue) {
        guard let symbol = value["symbol"]?.stringValue else { return nil }
        self.symbol = symbol
        name = value["name"]?.stringValue ?? symbol
        price = value["price"]?.doubleValue
        changePct = value["change_pct"]?.doubleValue
        currency = value["quote_currency"]?.stringValue ?? value["currency"]?.stringValue ?? "CNY"
        asOf = value["as_of"]?.stringValue ?? ""
        source = value["source"]?.stringValue ?? ""
        stale = value["stale"]?.boolValue ?? false
        previousClose = value["previous_close"]?.doubleValue
        open = value["open"]?.doubleValue
        high = value["high"]?.doubleValue
        low = value["low"]?.doubleValue
        volume = value["volume"]?.doubleValue
        turnoverAmount = value["turnover_amount"]?.doubleValue
        marketCap = value["market_cap"]?.doubleValue
        floatCap = value["float_cap"]?.doubleValue
        turnoverPct = value["turnover_pct"]?.doubleValue
        amplitudePct = value["amplitude_pct"]?.doubleValue
        relativeVolume = value["relative_volume"]?.doubleValue
        pe = value["pe"]?.doubleValue
        pb = value["pb"]?.doubleValue
        limitUp = value["limit_up"]?.doubleValue
        limitDown = value["limit_down"]?.doubleValue
        bestBid = value["bid"]?.arrayValue?.first.flatMap(OrderBookLevel.init(value:))
        bestAsk = value["ask"]?.arrayValue?.first.flatMap(OrderBookLevel.init(value:))
        bid = value["bid"]?.arrayValue?.compactMap(OrderBookLevel.init(value:)) ?? []
        ask = value["ask"]?.arrayValue?.compactMap(OrderBookLevel.init(value:)) ?? []
    }
}

struct Bar: Identifiable, Equatable {
    let time: String
    let open: Double
    let high: Double
    let low: Double
    let close: Double
    let volume: Double
    var id: String { time }

    init?(value: JSONValue) {
        guard let time = value["time"]?.stringValue ?? value["date"]?.stringValue,
              let open = value["open"]?.doubleValue, let high = value["high"]?.doubleValue,
              let low = value["low"]?.doubleValue, let close = value["close"]?.doubleValue else { return nil }
        self.time = time
        self.open = open
        self.high = high
        self.low = low
        self.close = close
        self.volume = value["volume"]?.doubleValue ?? 0
    }
}

struct StrategyDefinition: Identifiable, Equatable {
    let id: String
    let revision: Int
    let name: String
    let spec: JSONValue
    let template: StrategyTemplate
    let parameters: [String: Double]
    let variant: String
    let entryDay: String
    let requireCompleteRanking: Bool
    let plan: JSONValue
    let rules: JSONValue

    init?(value: JSONValue) {
        guard let id = value["id"]?.stringValue, let revision = value["revision"]?.intValue,
              let name = value["name"]?.stringValue,
              let template = StrategyTemplate(rawValue: value["spec"]?["strategy"]?["template"]?.stringValue ?? "breakout") else { return nil }
        self.id = id
        self.revision = revision
        self.name = name
        self.spec = value["spec"] ?? .object([:])
        self.template = template
        parameters = value["spec"]?["strategy"]?["parameters"]?.objectValue?.compactMapValues(\.doubleValue) ?? [:]
        variant = value["spec"]?["variant"]?.stringValue ?? "top"
        entryDay = value["spec"]?["entry_day"]?.stringValue ?? "daily"
        requireCompleteRanking = value["spec"]?["require_complete_ranking"]?.boolValue ?? false
        plan = value["spec"]?["plan"] ?? .object([:])
        rules = value["spec"]?["rules"] ?? .object([:])
    }

    var selectionID: String { "\(id)-\(revision)" }
    var reference: JSONValue { .object(["id": .text(id), "revision": .number(Double(revision))]) }
}

struct BacktestRunSummary: Identifiable, Equatable {
    let id: String
    let created: String
    let label: String
    let start: String
    let end: String
    let strategyLabel: String?
}

struct Skill: Identifiable, Equatable {
    let id: String
    let title: String
    let instructions: String
    let enabled: Bool

    init?(value: JSONValue) {
        guard let id = value["id"]?.stringValue else { return nil }
        self.id = id
        title = value["title"]?.stringValue ?? value["name"]?.stringValue ?? id
        instructions = value["instructions"]?.stringValue ?? ""
        enabled = value["enabled"]?.boolValue ?? false
    }
}

struct ResearchReport: Identifiable, Equatable {
    let id: String
    let title: String
    let institution: String
    let published: String
    let url: String

    init?(value: JSONValue) {
        guard let id = value["id"]?.stringValue, let title = value["title"]?.stringValue else { return nil }
        self.id = id
        self.title = title
        institution = value["institution"]?.stringValue ?? ""
        published = value["published"]?.stringValue ?? value["first_seen"]?.stringValue ?? ""
        url = value["url"]?.stringValue ?? ""
    }
}

struct ProviderCapability: Identifiable, Equatable {
    let name: String
    let markets: [String]
    let history: String
    let realtime: String
    let delaySeconds: Int
    var id: String { name }

    init?(value: JSONValue) {
        guard let name = value["name"]?.stringValue else { return nil }
        self.name = name
        markets = value["markets"]?.arrayValue?.compactMap { $0.stringValue } ?? []
        history = value["history"]?.stringValue ?? ""
        realtime = value["realtime"]?.stringValue ?? ""
        delaySeconds = value["delay_seconds"]?.intValue ?? 0
    }
}

struct Provider: Identifiable, Equatable {
    let id: String
    let name: String
    let license: String
    let official: Bool
    let requiresKey: Bool
    let rateLimit: Double
    let burst: Int
    let capabilities: [ProviderCapability]

    init?(value: JSONValue) {
        guard let id = value["id"]?.stringValue, let name = value["name"]?.stringValue else { return nil }
        self.id = id
        self.name = name
        license = value["license"]?.stringValue ?? ""
        official = value["official"]?.boolValue ?? false
        requiresKey = value["requires_key"]?.boolValue ?? false
        rateLimit = value["rate_limit"]?.doubleValue ?? 0
        burst = value["burst"]?.intValue ?? 1
        capabilities = value["capabilities"]?.arrayValue?.compactMap(ProviderCapability.init(value:)) ?? []
    }
}

struct TrackingSchedule: Equatable {
    let frequency: String
    let time: String
    let weekday: Int?

    init?(value: JSONValue) {
        guard let frequency = value["frequency"]?.stringValue, let time = value["time"]?.stringValue else { return nil }
        self.frequency = frequency
        self.time = time
        self.weekday = value["weekday"]?.intValue
    }
}

struct TrackingRun: Identifiable, Equatable {
    let id: Int
    let trigger: String
    let status: String
    let dueAt: String?
    let startedAt: String?
    let finishedAt: String?
    let tradingDate: String?
    let error: String?
    let hasResult: Bool

    init?(value: JSONValue) {
        guard let id = value["id"]?.intValue else { return nil }
        self.id = id
        self.trigger = value["trigger"]?.stringValue ?? ""
        self.status = value["status"]?.stringValue ?? ""
        self.dueAt = value["due_at"]?.stringValue
        self.startedAt = value["started_at"]?.stringValue
        self.finishedAt = value["finished_at"]?.stringValue
        self.tradingDate = value["trading_date"]?.stringValue
        self.error = value["error"]?.stringValue
        self.hasResult = value["has_result"]?.boolValue ?? false
    }

    var triggerLabel: String { trigger == "scheduled" ? "定时" : "手动" }
}

struct TrackingTask: Identifiable, Equatable {
    let id: String
    let title: String
    let question: String
    let symbols: [String]
    let schedule: TrackingSchedule
    let enabled: Bool
    let nextAt: String?
    let lastDate: String
    let lastRun: TrackingRun?

    init?(value: JSONValue) {
        guard let id = value["id"]?.stringValue, let title = value["title"]?.stringValue,
              let schedule = TrackingSchedule(value: value["schedule"] ?? .null) else { return nil }
        self.id = id
        self.title = title
        self.question = value["question"]?.stringValue ?? ""
        self.symbols = value["symbols"]?.arrayValue?.compactMap(\.stringValue) ?? []
        self.schedule = schedule
        self.enabled = value["enabled"]?.boolValue ?? false
        self.nextAt = value["next_at"]?.stringValue
        self.lastDate = value["last_date"]?.stringValue ?? ""
        self.lastRun = value["last_run"].map(TrackingRun.init(value:)) ?? nil
    }

    var frequencyLabel: String {
        if schedule.frequency == "weekdays" { return "工作日" }
        let week = ["周一", "周二", "周三", "周四", "周五"]
        if let weekday = schedule.weekday, (0..<week.count).contains(weekday) {
            return "每\(week[weekday])"
        }
        return "每周"
    }

    var status: String { lastRun?.status ?? (enabled ? "等待运行" : "已暂停") }
}

extension OrderBookLevel: Codable {}

extension Quote: Codable {
    enum CodingKeys: String, CodingKey {
        case symbol, name, price, source, stale, open, high, low, volume, pe, pb, bid, ask
        case changePct = "change_pct"
        case currency = "quote_currency"
        case asOf = "as_of"
        case previousClose = "previous_close"
        case turnoverAmount = "turnover_amount"
        case marketCap = "market_cap"
        case floatCap = "float_cap"
        case turnoverPct = "turnover_pct"
        case amplitudePct = "amplitude_pct"
        case relativeVolume = "relative_volume"
        case limitUp = "limit_up"
        case limitDown = "limit_down"
    }
}
