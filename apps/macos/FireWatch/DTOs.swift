import Foundation

// MARK: - Flexible numeric decoding

extension FlexibleInt {
    var int: Int? { value }
}

extension FlexibleDouble {
    var double: Double? { value }
}

/// Decodes an Int that may be stored as a JSON number, a numeric string, or null.
struct FlexibleInt: Codable {
    let value: Int?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { value = nil; return }
        if let int = try? container.decode(Int.self) { value = int; return }
        if let double = try? container.decode(Double.self) { value = Int(double); return }
        if let text = try? container.decode(String.self), let parsed = Int(text.trimmingCharacters(in: .whitespaces)) {
            value = parsed
            return
        }
        value = nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// Decodes a Double that may be stored as a JSON number, a numeric string, or null.
struct FlexibleDouble: Codable {
    let value: Double?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { value = nil; return }
        if let double = try? container.decode(Double.self) { value = double; return }
        if let int = try? container.decode(Int.self) { value = Double(int); return }
        if let text = try? container.decode(String.self), let parsed = Double(text.trimmingCharacters(in: .whitespaces)) {
            value = parsed
            return
        }
        value = nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

// MARK: - Market overview & catalog

struct WalletDTO: Codable, Identifiable {
    let currency: String
    let cash: FlexibleInt
    let contributed: FlexibleInt?
    var id: String { currency }
}

struct PaperOverviewDTO: Codable {
    let wallets: [WalletDTO]
    let unrealized: FlexibleInt?
    let realized: FlexibleInt?
}

struct BriefListResponseDTO: Codable {
    let reports: [BriefListItemDTO]
    let before: Int?
}

struct BriefListItemDTO: Codable, Identifiable {
    let id: Int
    let kind: String
    let sessionDay: String?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, kind
        case sessionDay = "session_day"
        case createdAt = "created_at"
    }

    var kindLabel: String {
        switch kind {
        case "pre": return "盘前计划"
        case "post": return "盘后复盘"
        default: return "观测报告"
        }
    }
}

struct SkillCatalogEntryDTO: Codable, Identifiable {
    let id: String
}

struct SourceProfileDTO: Codable, Identifiable {
    let id: String
    let name: String?
    let mode: String?
    let coverage: String?
}

struct CatalogDTO: Codable {
    let sectors: [String: JSONValue]?
    let skills: [SkillCatalogEntryDTO]
    let sourceProfiles: [SourceProfileDTO]?

    enum CodingKeys: String, CodingKey {
        case sectors, skills
        case sourceProfiles = "source_profiles"
    }

    var sectorNames: [String] { (sectors ?? [:]).keys.sorted() }
}

struct CatalogSecurityDTO: Codable, Identifiable {
    init(symbol: String, name: String) {
        self.symbol = symbol
        self.name = name
        sector = ""
        quote = nil
    }

    let symbol: String
    let name: String
    let sector: String
    let quote: Quote?

    var id: String { symbol }

    enum CodingKeys: String, CodingKey {
        case symbol, name, sector, quote
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        symbol = try container.decode(String.self, forKey: .symbol)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? symbol
        sector = try container.decodeIfPresent(String.self, forKey: .sector) ?? ""
        if let raw = try? container.decode(JSONValue.self, forKey: .quote) {
            quote = Quote(value: raw)
        } else {
            quote = nil
        }
    }
}

// MARK: - Stock detail panels

struct FundamentalRowDTO: Codable, Identifiable {
    let period: String
    let revenue: FlexibleDouble?
    let netProfit: FlexibleDouble?
    let roe: FlexibleDouble?
    let eps: FlexibleDouble?
    let grossMargin: FlexibleDouble?

    var id: String { period }

    enum CodingKeys: String, CodingKey {
        case period, revenue, roe, eps
        case netProfit = "net_profit"
        case grossMargin = "gross_margin"
    }
}

struct CompanyProfileDTO: Codable {
    let name: String?
    let englishName: String?
    let exchange: String?
    let industry: String?
    let founded: String?
    let listed: String?
    let chair: String?
    let employees: FlexibleInt?
    let site: String?
    let address: String?
    let description: String?
    let business: String?

    enum CodingKeys: String, CodingKey {
        case name, exchange, industry, founded, listed, chair, employees, site, address, description, business
        case englishName = "english_name"
    }

    private enum EnvelopeKeys: String, CodingKey { case profile }

    init(from decoder: Decoder) throws {
        if let envelope = try? decoder.container(keyedBy: EnvelopeKeys.self),
           let nested = try? envelope.decode(CompanyProfileDTO.self, forKey: .profile) {
            self = nested
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try? c.decode(String.self, forKey: .name)
        englishName = try? c.decode(String.self, forKey: .englishName)
        exchange = try? c.decode(String.self, forKey: .exchange)
        industry = try? c.decode(String.self, forKey: .industry)
        founded = try? c.decode(String.self, forKey: .founded)
        listed = try? c.decode(String.self, forKey: .listed)
        chair = try? c.decode(String.self, forKey: .chair)
        employees = try? c.decode(FlexibleInt.self, forKey: .employees)
        site = try? c.decode(String.self, forKey: .site)
        address = try? c.decode(String.self, forKey: .address)
        description = try? c.decode(String.self, forKey: .description)
        business = try? c.decode(String.self, forKey: .business)
    }
}

struct FinancialItemDTO: Codable, Identifiable {
    let date: String
    let kind: String?
    let published: String?
    let revenue: FlexibleDouble?
    let revenueYoy: FlexibleDouble?
    let profit: FlexibleDouble?
    let profitYoy: FlexibleDouble?
    let adjustedProfit: FlexibleDouble?
    let eps: FlexibleDouble?
    let roe: FlexibleDouble?
    let grossMargin: FlexibleDouble?
    let debtRatio: FlexibleDouble?
    let cashPerShare: FlexibleDouble?

    var id: String { date }

    enum CodingKeys: String, CodingKey {
        case date, kind, published, revenue, profit, eps, roe
        case revenueYoy = "revenue_yoy"
        case profitYoy = "profit_yoy"
        case adjustedProfit = "adjusted_profit"
        case grossMargin = "gross_margin"
        case debtRatio = "debt_ratio"
        case cashPerShare = "cash_per_share"
    }
}

struct FlowRatiosDTO: Codable {
    let main: FlexibleDouble?
}

struct FlowItemDTO: Codable, Identifiable {
    let date: String
    let main: FlexibleDouble?
    let extraLarge: FlexibleDouble?
    let large: FlexibleDouble?
    let medium: FlexibleDouble?
    let small: FlexibleDouble?
    let ratios: FlowRatiosDTO?

    var id: String { date }

    enum CodingKeys: String, CodingKey {
        case date, main, large, medium, small, ratios
        case extraLarge = "extra_large"
    }
}

struct HolderCountDTO: Codable, Identifiable {
    let date: String
    let count: FlexibleInt?
    let changePct: FlexibleDouble?
    let averageShares: FlexibleDouble?

    var id: String { date }

    enum CodingKeys: String, CodingKey {
        case date, count
        case changePct = "change_pct"
        case averageShares = "average_shares"
    }
}

struct InstitutionalHistoryDTO: Codable, Identifiable {
    let date: String
    let count: FlexibleInt?
    let shares: FlexibleDouble?
    let ratio: FlexibleDouble?
    let added: FlexibleInt?
    let reduced: FlexibleInt?
    var id: String { date }
}

struct HolderPositionDTO: Codable, Identifiable {
    let name: String
    let shares: FlexibleDouble?
    let ratio: FlexibleDouble?
    let change: FlexibleDouble?
    let date: String
    var id: String { "\(name)-\(date)" }
}

struct FloatHolderDTO: Codable, Identifiable {
    let name: String
    let shares: FlexibleDouble?
    let ratio: FlexibleDouble?
    let change: FlexibleDouble?
    let date: String
    var id: String { "\(name)-\(date)" }
}

struct HolderEventDTO: Codable, Identifiable {
    let date: String
    let name: String?
    let change: FlexibleDouble?
    let shares: FlexibleDouble?
    let ratio: FlexibleDouble?
    let note: String?
    var id: String { "\(date)-\(name ?? "")" }
}

struct NewsItemDTO: Codable, Identifiable {
    let title: String
    let url: String
    let date: String
    let media: String?
    var id: String { "\(date)-\(title)" }
}

struct DisclosureItemDTO: Codable, Identifiable {
    let title: String
    let url: String
    let date: String
    var id: String { "\(date)-\(title)" }
}

struct StockDetailDTO: Codable {
    var fundamentals: [FundamentalRowDTO]
    var profile: CompanyProfileDTO?
    var financials: [FinancialItemDTO]
    var flow: [FlowItemDTO]
    var holders: HolderCountsDTO
    var news: [NewsItemDTO]
    var disclosures: [DisclosureItemDTO]
}

struct HolderCountsDTO: Codable {
    let counts: [HolderCountDTO]
    let institutionalHistory: [InstitutionalHistoryDTO]
    let positions: [HolderPositionDTO]
    let floatPositions: [FloatHolderDTO]
    let events: [HolderEventDTO]

    enum CodingKeys: String, CodingKey {
        case counts
        case institutionalHistory = "institutional_history"
        case positions
        case floatPositions = "float_positions"
        case events
    }
}

extension HolderCountsDTO {
    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        counts = try data.decodeIfPresent([HolderCountDTO].self, forKey: .counts) ?? []
        institutionalHistory = try data.decodeIfPresent([InstitutionalHistoryDTO].self, forKey: .institutionalHistory) ?? []
        positions = try data.decodeIfPresent([HolderPositionDTO].self, forKey: .positions) ?? []
        floatPositions = try data.decodeIfPresent([FloatHolderDTO].self, forKey: .floatPositions) ?? []
        events = try data.decodeIfPresent([HolderEventDTO].self, forKey: .events) ?? []
    }
}

// MARK: - Paper trading chain

struct BrokerInfoDTO: Codable {
    let id: String
    let name: String
    let broker: String
    let buyBps: FlexibleDouble?
    let sellBps: FlexibleDouble?
    let minimum: FlexibleInt?

    enum CodingKeys: String, CodingKey {
        case id, name, broker
        case buyBps = "buy_bps"
        case sellBps = "sell_bps"
        case minimum
    }
}

struct PaperWalletDTO: Codable, Identifiable {
    let currency: String
    let initial: FlexibleInt?
    let cash: FlexibleInt?
    let netContributions: FlexibleInt?
    let realized: FlexibleInt?

    var id: String { currency }

    enum CodingKeys: String, CodingKey {
        case currency, cash, initial, realized
        case netContributions = "net_contributions"
    }
}

struct PaperPositionDTO: Codable, Identifiable {
    let symbol: String
    let currency: String
    let quantity: FlexibleInt?
    let basis: FlexibleInt?
    var id: String { symbol }
}

struct PaperFillDTO: Codable, Identifiable {
    let fillID: FlexibleInt?
    let filledAt: String
    let symbol: String
    let side: String
    let quantity: FlexibleInt?
    let currency: String?
    let price: JSONValue?
    let amount: FlexibleInt?
    let realized: FlexibleInt?

    var id: String { fillID?.int.map(String.init) ?? "\(filledAt)-\(symbol)-\(side)" }

    enum CodingKeys: String, CodingKey {
        case symbol, side, quantity, currency, price, amount, realized
        case fillID = "id"
        case filledAt = "filled_at"
    }
}

struct PaperAccountDTO: Codable {
    let wallets: [PaperWalletDTO]
    let positions: [PaperPositionDTO]
    let fills: [PaperFillDTO]
}

struct PaperWalletGroupDTO: Codable {
    let wallets: [CashWalletDTO]
    let items: [WalletTransferDTO]
}

struct CashWalletDTO: Codable, Identifiable {
    let currency: String
    let balance: FlexibleInt?
    let contributed: FlexibleInt?
    var id: String { currency }
}

struct WalletTransferDTO: Codable, Identifiable {
    let id: Int
    let currency: String
    let route: String
    let delta: FlexibleInt?
    let balance: FlexibleInt?
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, currency, route, delta, balance
        case createdAt = "created_at"
    }
}

struct PaperChainDTO: Codable {
    let bound: Bool
    let broker: BrokerInfoDTO?
    let wallet: PaperWalletGroupDTO?
    let account: PaperAccountDTO?
}

struct TransferItemDTO: Codable, Identifiable {
    let id: Int
    let kind: String?
    let broker: String?
    let createdAt: String
    let delta: FlexibleInt?
    let balance: FlexibleInt?

    enum CodingKeys: String, CodingKey {
        case id, kind, broker, delta, balance
        case createdAt = "created_at"
    }
}

struct TransfersDTO: Codable {
    let items: [TransferItemDTO]
}

struct SimpleAckDTO: Codable {
    let ok: Bool?
}

struct PaperStrategyDTO: Codable, Identifiable {
    let id: String
    let definition: StrategyNameDTO?
    let label: String?
    let variant: String?

    enum CodingKeys: String, CodingKey {
        case id, definition, label, variant
    }
}

struct StrategyNameDTO: Codable {
    let name: String
}

struct ControlEventDTO: Codable, Identifiable {
    let action: String
    let at: String
    let seq: FlexibleInt?
    let orders: FlexibleInt?
    let reason: String?
    var id: String { "\(at)-\(seq?.value ?? 0)" }
}

struct PaperControlsDTO: Codable {
    let pausedBy: FlexibleInt?
    let revision: FlexibleInt?
    let pendingKey: String?
    let plans: FlexibleInt?
    let orders: FlexibleInt?
    let events: [ControlEventDTO]

    enum CodingKeys: String, CodingKey {
        case events
        case pausedBy = "paused_by"
        case revision
        case pendingKey = "pending_key"
        case plans, orders
    }
}

struct PlanOutcomeDTO: Codable, Identifiable {
    let orderID: String?
    let symbol: String
    let side: String
    let rank: FlexibleInt?
    let reference: FlexibleDouble?
    let reason: String?
    let state: String?
    var id: String { orderID ?? "\(symbol)-\(side)" }
    enum CodingKeys: String, CodingKey {
        case symbol, side, rank, reference, reason, state
        case orderID = "id"
    }
}

struct PlanSkippedDTO: Codable, Identifiable {
    let symbol: String
    let reason: String?
    var id: String { symbol }
}

struct PaperPlanDTO: Codable, Identifiable {
    let id: String
    let signalDay: String
    let executionDay: String
    let canExecute: Bool
    let capital: FlexibleInt?
    let outcome: [PlanOutcomeDTO]?
    let orders: [PlanOutcomeDTO]
    let skipped: [PlanSkippedDTO]
    let revision: FlexibleInt?

    enum CodingKeys: String, CodingKey {
        case id, outcome, orders, skipped, revision
        case signalDay = "signal_day"
        case executionDay = "execution_day"
        case canExecute = "can_execute"
        case capital
    }
}

struct OrderRiskDTO: Codable {
    let cashBefore: FlexibleInt?
    let budget: FlexibleInt?
    let requestedQuantity: FlexibleInt?
    let approvedQuantity: FlexibleInt?
    let navBefore: FlexibleInt?
    let navAfter: FlexibleInt?
    let marketBefore: FlexibleInt?
    let matchedQuantity: FlexibleInt?
    let matchedAmount: FlexibleInt?
    let matchedFee: FlexibleInt?
    let matchedOpenValue: FlexibleInt?
    let limits: [RiskLimitDTO]
    let holdings: [RiskHoldingDTO]
    let missingMarks: [RiskMissingMarkDTO]?

    enum CodingKeys: String, CodingKey {
        case budget, limits, holdings
        case cashBefore = "cash_before"
        case requestedQuantity = "requested_quantity"
        case approvedQuantity = "approved_quantity"
        case navBefore = "nav_before"
        case navAfter = "nav_after"
        case marketBefore = "market_before"
        case matchedQuantity = "matched_quantity"
        case matchedAmount = "matched_amount"
        case matchedFee = "matched_fee"
        case matchedOpenValue = "matched_open_value"
        case missingMarks = "missing_marks"
    }
}

struct RiskLimitDTO: Codable {
    let key: String?
    let name: String?
    let pct: FlexibleDouble?
    let before: FlexibleInt?
    let after: FlexibleInt?
    let ceiling: FlexibleInt?
    let binding: Bool?
}

struct RiskHoldingDTO: Codable {
    let symbol: String
    let quantity: FlexibleInt?
    let value: FlexibleInt?
    let groups: [String]?
}

struct RiskMissingMarkDTO: Codable {
    let symbol: String
    let reason: String?
}

struct OrderBookDTO: Codable {
    let side: String
    let price: FlexibleDouble?
    let shares: FlexibleInt?
}

struct PreviewOrderDTO: Codable, Identifiable {
    let symbol: String
    let state: String?
    let quantity: FlexibleInt?
    let price: FlexibleDouble?
    let amount: FlexibleInt?
    let fee: FlexibleInt?
    let risk: OrderRiskDTO?
    let book: OrderBookDTO?
    let blockedReason: String?
    let remainderReason: String?
    let requestedQuantity: FlexibleInt?
    let remainingQuantity: FlexibleInt?

    var id: String { symbol }

    enum CodingKeys: String, CodingKey {
        case symbol, state, quantity, price, amount, fee, risk, book
        case blockedReason = "blocked_reason"
        case remainderReason = "remainder_reason"
        case requestedQuantity = "requested_quantity"
        case remainingQuantity = "remaining_quantity"
    }
}

struct PlanPreviewDTO: Codable {
    let matching: String?
    let asOf: String?
    let cashBefore: FlexibleInt?
    let cashAfter: FlexibleInt?
    let orders: [PreviewOrderDTO]

    enum CodingKeys: String, CodingKey {
        case orders, matching
        case asOf = "as_of"
        case cashBefore = "cash_before"
        case cashAfter = "cash_after"
    }
}

struct ExecuteAckDTO: Codable {
    let id: String?
}

struct BacktestOptionDTO: Codable, Identifiable {
    let id: String
    let label: String?
    let start: String?
    let end: String?
}

// MARK: - Strategy performance

struct StrategyPerformanceDTO: Codable {
    let asOf: String?
    let counts: PerformanceCountsDTO
    let summary: PerformanceSummaryDTO
    let rounds: [PerformanceRoundDTO]
    let daily: [PerformanceDailyDTO]
    let issues: [PerformanceIssueDTO]
    let missingCalendarYears: [Int]

    enum CodingKeys: String, CodingKey {
        case counts, summary, rounds, daily, issues
        case asOf = "as_of"
        case missingCalendarYears = "missing_calendar_years"
    }
}

struct PerformanceCountsDTO: Codable {
    let filled: Int
    let blocked: Int
    let cancelled: Int
    let unconfirmed: Int
    let awaitingClose: Int
    let fees: FlexibleInt?
    let partial: Int?
    let unfilled: Int?

    enum CodingKeys: String, CodingKey {
        case filled, blocked, cancelled, unconfirmed, fees, partial, unfilled
        case awaitingClose = "awaiting_close"
    }
}

struct PerformanceSummaryDTO: Codable {
    let realized: FlexibleInt?
    let unrealized: FlexibleInt?
    let pnl: FlexibleInt?
    let open: Int?
    let marked: Int?
    let closed: Int?
    let intervened: Int?
    let completeDays: Int?
    let drawdown: FlexibleInt?
    let peakDay: String?
    let troughDay: String?

    enum CodingKeys: String, CodingKey {
        case realized, unrealized, pnl, open, marked, closed, intervened, drawdown
        case completeDays = "complete_days"
        case peakDay = "peak_day"
        case troughDay = "trough_day"
    }
}

struct PerformanceRoundDTO: Codable, Identifiable {
    let symbol: String
    let state: String?
    let opened: String?
    let quantity: FlexibleInt?
    let cost: FlexibleInt?
    let marketValue: FlexibleInt?
    let profit: FlexibleInt?

    var id: String { "\(symbol)-\(opened ?? "")" }

    enum CodingKeys: String, CodingKey {
        case symbol, state, opened, quantity, cost, profit
        case marketValue = "market_value"
    }
}

struct PerformanceDailyDTO: Codable, Identifiable {
    let date: String
    let realized: FlexibleInt?
    let unrealized: FlexibleInt?
    let pnl: FlexibleInt?

    var id: String { date }
}

struct PerformanceIssueDTO: Codable, Identifiable {
    let day: String
    let plan: String?
    let symbol: String
    let reason: String?

    var id: String { "\(day)-\(symbol)" }
}

// MARK: - Tracking tasks

struct TrackingTaskDTO: Codable, Identifiable {
    let id: String
    let title: String
    let question: String?
    let symbols: [String]
    let schedule: TrackingScheduleDTO
    let enabled: Bool
    let nextAt: String?
    let lastDate: String?
    let lastRun: TrackingRunDTO?

    enum CodingKeys: String, CodingKey {
        case id, title, question, symbols, schedule, enabled
        case nextAt = "next_at"
        case lastDate = "last_date"
        case lastRun = "last_run"
    }
}

struct TrackingScheduleDTO: Codable {
    let frequency: String
    let time: String
    let weekday: FlexibleInt?
}

struct TrackingRunDTO: Codable, Identifiable {
    let id: Int
    let trigger: String?
    let status: String?
    let dueAt: String?
    let startedAt: String?
    let finishedAt: String?
    let tradingDate: String?
    let error: String?
    let hasResult: Bool

    enum CodingKeys: String, CodingKey {
        case id, trigger, status, error
        case dueAt = "due_at"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
        case tradingDate = "trading_date"
        case hasResult = "has_result"
    }
}

struct TrackingRunsDTO: Codable {
    let runs: [TrackingRunDTO]
    let before: FlexibleInt?
}

struct TrackingRunResultDTO: Codable {
    let result: TrackingResultBodyDTO
}

struct TrackingResultBodyDTO: Codable {
    let artifact: TrackingArtifactDTO
    let report: String?
}

struct TrackingArtifactDTO: Codable {
    let tradingDate: String?
    let rows: [TrackingRowDTO]
    let eligible: FlexibleInt?
    let total: FlexibleInt?
    let provider: String?

    enum CodingKeys: String, CodingKey {
        case rows, eligible, total, provider
        case tradingDate = "trading_date"
    }
}

struct TrackingRowDTO: Codable, Identifiable {
    let symbol: String
    let name: String?
    let close: FlexibleDouble?
    let changePct: FlexibleDouble?

    var id: String { symbol }

    enum CodingKeys: String, CodingKey {
        case symbol, name, close
        case changePct = "change_pct"
    }
}

// MARK: - Research briefs & assistant

struct BriefObservationDTO: Decodable, Identifiable {
    let symbol: String
    let date: String?
    let close, changePct, rangeLow, rangeHigh, volumeRatio: FlexibleDouble?
    let aligned: Bool
    var id: String { symbol }
    enum CodingKeys: String, CodingKey {
        case symbol, date, close, aligned
        case changePct = "change_pct", rangeLow = "range_low", rangeHigh = "range_high", volumeRatio = "volume_ratio"
    }
}

struct BriefConditionDTO: Decodable, Identifiable {
    let symbol, code: String
    let basisDay, status: String?
    let threshold, actual: FlexibleDouble?
    var id: String { "\(symbol)-\(code)" }
    var metric: String { symbol + " " + (["upper":"上沿", "lower":"下沿", "volume":"简报量能（前 20 日中位数 × 1.5）"][code] ?? code) }
    enum CodingKeys: String, CodingKey {
        case symbol, code, status, threshold, actual, basisDay = "basis_day"
    }
}

struct BriefWalletDTO: Decodable, Identifiable {
    let currency: String
    let cash, equity: FlexibleInt?
    var id: String { currency }
}

struct BriefRiskDTO: Decodable, Identifiable {
    let code: String
    let symbol, currency: String?
    let pct: FlexibleDouble?
    let missing: FlexibleInt?
    var id: String { "\(code)-\(symbol ?? "")-\(currency ?? "")" }
    var title: String {
        ["coverage":"持仓缺价", "daily_gap":"缺少前收盘价", "concentration":"持仓集中", "drawdown":"浮亏"][code] ?? code
    }
    var detail: String {
        if let missing = missing?.int { return "\(currency ?? "") · \(missing) 只" }
        return "\(symbol ?? "—") · \(Money.percent(pct?.double))"
    }
}

struct BriefPositionDTO: Decodable, Identifiable {
    let symbol: String
    let currency: String?
    let quantity, basis, value: FlexibleInt?
    let pnlPct: FlexibleDouble?
    var id: String { symbol }
    func unitPrice(_ cents: FlexibleInt?) -> String {
        guard let cents = cents?.int, let n = quantity?.int, n > 0 else { return "—" }
        return String(format: "%.3f", Double(cents) / 100 / Double(n))
    }
    enum CodingKeys: String, CodingKey {
        case symbol, currency, quantity, basis, value, pnlPct = "return_pct"
    }
}

struct BriefFillDTO: Decodable, Identifiable {
    let id: Int
    let date, symbol, currency, side: String
    let price: String
    let quantity, realized: FlexibleInt?
    enum CodingKeys: String, CodingKey {
        case id, symbol, currency, side, price, quantity, realized, date = "filled_at"
    }
}

struct BriefComparisonDTO: Decodable {
    let status: String
    let checks: [BriefConditionDTO]
}

struct BriefModelDTO: Decodable {
    let name, text, status: String?
}

struct BriefDetailDTO: Decodable {
    let observations: [BriefObservationDTO]
    let conditions: [BriefConditionDTO]?
    let wallets: [BriefWalletDTO]
    let risks: [BriefRiskDTO]
    let positions: [BriefPositionDTO]
    let fills: [BriefFillDTO]
    let comparison: BriefComparisonDTO?
    let model: BriefModelDTO?
}

struct ScheduleTimesDTO: Codable {
    let pre: String?
    let post: String?
}

struct ScheduleScopeDTO: Codable {
    let daily: Bool?
}

struct ScheduleNextDTO: Codable {
    let pre: String?
    let post: String?
}

struct StationScheduleDTO: Codable {
    let enabled: Bool?
    let times: ScheduleTimesDTO?
    let scope: ScheduleScopeDTO?
    let nextAt: ScheduleNextDTO?

    enum CodingKeys: String, CodingKey {
        case enabled, times, scope
        case nextAt = "next_at"
    }
}

struct PortfolioStockDTO: Codable, Identifiable {
    let symbol: String
    let name: String?
    let sector: String?
    var id: String { symbol }
}

struct PortfolioDTO: Codable, Identifiable {
    let id: String
    let name: String?
    let stocks: [PortfolioStockDTO]
}

struct PortfoliosDTO: Codable {
    let portfolios: [PortfolioDTO]
}

struct ModelProviderDTO: Codable, Identifiable {
    let id: String
    let name: String?
    let savedUrl: String?
    let baseUrl: String?
    let model: String?
    let label: String?
    let hasKey: Bool?
    let requiresKey: Bool?

    enum CodingKeys: String, CodingKey {
        case id, name, model, label
        case savedUrl = "saved_url"
        case baseUrl = "base_url"
        case hasKey = "has_key"
        case requiresKey = "requires_key"
    }
}

struct ModelSettingsDTO: Codable {
    let active: String?
    let providers: [ModelProviderDTO]
}

struct ModelSaveDTO: Codable {
    let models: [String]
}

// MARK: - Data sources

struct ProviderHealthDTO: Codable, Identifiable {
    let provider: String
    let ok: Bool?
    let errors: FlexibleInt?
    let lastOk: String?
    let lastError: String?

    var id: String { provider }

    enum CodingKeys: String, CodingKey {
        case provider, ok, errors
        case lastOk = "last_ok"
        case lastError = "last_error"
    }

    init(provider: String, ok: Bool?, errors: FlexibleInt?, lastOk: String?, lastError: String?) {
        self.provider = provider
        self.ok = ok
        self.errors = errors
        self.lastOk = lastOk
        self.lastError = lastError
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(String.self, forKey: .provider)
        if let b = try? c.decode(Bool.self, forKey: .ok) {
            ok = b
        } else if let i = try? c.decode(Int.self, forKey: .ok) {
            ok = (i != 0)
        } else if let s = try? c.decode(String.self, forKey: .ok) {
            ok = (s == "1" || s.lowercased() == "true")
        } else {
            ok = nil
        }
        errors = try? c.decode(FlexibleInt.self, forKey: .errors)
        lastOk = try? c.decode(String.self, forKey: .lastOk)
        lastError = try? c.decode(String.self, forKey: .lastError)
    }
}

struct ArbitrationDTO: Codable, Identifiable {
    let symbol: String
    let primary: String?
    let secondary: String?
    let diffPct: FlexibleDouble?
    let state: String?
    var id: String { symbol }

    enum CodingKeys: String, CodingKey {
        case symbol, primary, secondary, state
        case diffPct = "diff_pct"
    }
}

struct CoverageDTO: Codable, Identifiable {
    let symbol: String
    let basis: String?
    let first: String?
    let last: String?
    let rows: FlexibleInt?
    let provider: String?
    let syncedAt: String?

    var id: String { symbol }

    enum CodingKeys: String, CodingKey {
        case symbol, basis, first, last, rows, provider
        case syncedAt = "synced_at"
    }
}

struct WarehouseDTO: Codable {
    let symbols: FlexibleInt?
    let health: [ProviderHealthDTO]
    let agreements: [ArbitrationDTO]
    let coverage: [CoverageDTO]

    enum CodingKeys: String, CodingKey { case symbols, health, agreements, coverage }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        symbols = try c.decodeIfPresent(FlexibleInt.self, forKey: .symbols)
        health = (try? c.decodeIfPresent([ProviderHealthDTO].self, forKey: .health)) ?? []
        agreements = (try? c.decodeIfPresent([ArbitrationDTO].self, forKey: .agreements)) ?? []
        coverage = (try? c.decodeIfPresent([CoverageDTO].self, forKey: .coverage)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(symbols, forKey: .symbols)
        try c.encode(health, forKey: .health)
        try c.encode(agreements, forKey: .agreements)
        try c.encode(coverage, forKey: .coverage)
    }
}

struct FeedDetailDTO: Codable {
    let primary: String?
    let secondary: String?
    let diffPct: FlexibleDouble?
    let state: String?
    let delaySeconds: FlexibleInt?

    enum CodingKeys: String, CodingKey {
        case primary, secondary, state
        case diffPct = "diff_pct"
        case delaySeconds = "delay_seconds"
    }
}

struct FeedsDTO: Codable {
    let rounds: FlexibleInt?
    let watched: FlexibleInt?
    let detail: [String: FeedDetailDTO]
    let diverged: [String]

    enum CodingKeys: String, CodingKey { case rounds, watched, detail, diverged }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rounds = try c.decodeIfPresent(FlexibleInt.self, forKey: .rounds)
        watched = try c.decodeIfPresent(FlexibleInt.self, forKey: .watched)
        detail = (try? c.decodeIfPresent([String: FeedDetailDTO].self, forKey: .detail)) ?? [:]
        diverged = (try? c.decodeIfPresent([String].self, forKey: .diverged)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(rounds, forKey: .rounds)
        try c.encodeIfPresent(watched, forKey: .watched)
        try c.encode(detail, forKey: .detail)
        try c.encode(diverged, forKey: .diverged)
    }
}

struct CalendarHoleDTO: Codable, Identifiable {
    let from: String
    let to: String
    var id: String { "\(from)-\(to)" }

    enum CodingKeys: String, CodingKey { case from, to }

    init(from: String, to: String) {
        self.from = from
        self.to = to
    }

    init(from decoder: Decoder) throws {
        if var unkeyed = try? decoder.unkeyedContainer() {
            let start = try unkeyed.decode(String.self)
            let end = (try? unkeyed.decode(String.self)) ?? start
            self.from = start
            self.to = end
            return
        }
        let keyed = try decoder.container(keyedBy: CodingKeys.self)
        self.from = try keyed.decode(String.self, forKey: .from)
        self.to = (try? keyed.decode(String.self, forKey: .to)) ?? self.from
    }

    func encode(to encoder: Encoder) throws {
        var keyed = encoder.container(keyedBy: CodingKeys.self)
        try keyed.encode(from, forKey: .from)
        try keyed.encode(to, forKey: .to)
    }
}

struct CalendarDTO: Codable {
    let reference: String?
    let start: String?
    let end: String?
    let openDays: [String]
    let holes: [CalendarHoleDTO]

    enum CodingKeys: String, CodingKey {
        case reference, start, end, holes
        case openDays = "open_days"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reference = try c.decodeIfPresent(String.self, forKey: .reference)
        start = try c.decodeIfPresent(String.self, forKey: .start)
        end = try c.decodeIfPresent(String.self, forKey: .end)
        openDays = (try? c.decodeIfPresent([String].self, forKey: .openDays)) ?? []
        holes = (try? c.decodeIfPresent([CalendarHoleDTO].self, forKey: .holes)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(reference, forKey: .reference)
        try c.encodeIfPresent(start, forKey: .start)
        try c.encodeIfPresent(end, forKey: .end)
        try c.encode(openDays, forKey: .openDays)
        try c.encode(holes, forKey: .holes)
    }
}

// MARK: - Settings

struct AgentPromptFieldDTO: Codable, Identifiable {
    let id: String
    let label: String?
}

struct AgentPromptBlockDTO: Codable, Identifiable {
    let id: String
    let letter: String?
    let label: String?
    let fields: [AgentPromptFieldDTO]
}

struct AgentPromptDTO: Codable {
    let revision: FlexibleInt?
    let name: String?
    let blocks: [AgentPromptBlockDTO]
    let prompt: [String: [String: String]]
    let defaultPrompt: [String: [String: String]]

    enum CodingKeys: String, CodingKey {
        case revision, name, blocks, prompt
        case defaultPrompt = "default"
    }
}

struct AgentImportDTO: Codable {
    let name: String?
    let prompt: [String: [String: String]]
}

// MARK: - Evolution lab

struct CampaignConfigDTO: Codable {
    let maxGenerations: FlexibleInt?
    let autoDeploy: Bool?

    enum CodingKeys: String, CodingKey {
        case maxGenerations = "max_generations"
        case autoDeploy = "auto_deploy"
    }
}

struct CampaignDTO: Codable, Identifiable {
    let id: String
    let goal: String?
    let status: String?
    let completedGenerations: FlexibleInt?
    let config: CampaignConfigDTO?
    let start: String?
    let end: String?

    enum CodingKeys: String, CodingKey {
        case id, goal, status, config, start, end
        case completedGenerations = "completed_generations"
    }
}

struct RoleDTO: Codable, Identifiable {
    let id: String
    let name: String?
    let description: String?
    let effectiveMode: String?
    let reasoningEffort: String?

    enum CodingKeys: String, CodingKey {
        case id, name, description
        case effectiveMode = "effective_mode"
        case reasoningEffort = "reasoning_effort"
    }
}

struct EvolutionModelDTO: Codable {
    let configured: Bool?
    let provider: String?
    let model: String?
}

struct EvolutionOverviewDTO: Codable {
    let campaigns: [CampaignDTO]
    let roles: [RoleDTO]
    let defaults: JSONValue?
    let templates: JSONValue?
    let model: EvolutionModelDTO?
}

struct HypothesisCriticDTO: Codable {
    let verdict: String?
    let vetoReasons: [String]?

    enum CodingKeys: String, CodingKey {
        case verdict
        case vetoReasons = "veto_reasons"
    }
}

struct GateCheckDTO: Codable {
    let passed: Bool?
}

struct GateDTO: Codable {
    let passed: Bool?
    let score: FlexibleDouble?
    let checks: [GateCheckDTO]
    let reasons: [String]?
}

struct OosStatsDTO: Codable {
    let returnPct: FlexibleDouble?
    let drawdownPct: FlexibleDouble?
    let sells: FlexibleInt?

    enum CodingKeys: String, CodingKey {
        case sells
        case returnPct = "return_pct"
        case drawdownPct = "drawdown_pct"
    }
}

struct ShadowStatsDTO: Codable {
    let returnPct: FlexibleDouble?

    enum CodingKeys: String, CodingKey {
        case returnPct = "return_pct"
    }
}

struct HypothesisMetricsDTO: Codable {
    let oos: OosStatsDTO?
    let shadow: ShadowStatsDTO?
    let error: String?
}

struct HypothesisRunDTO: Codable {
    let status: String?
    let gate: GateDTO?
    let metrics: HypothesisMetricsDTO?
}

struct HypothesisDTO: Codable, Identifiable {
    let id: String
    let generation: FlexibleInt?
    let seq: FlexibleInt?
    let status: String?
    let isChampion: Bool?
    let parentId: String?
    let thesis: String?
    let spec: JSONValue?
    let critic: HypothesisCriticDTO?
    let run: HypothesisRunDTO?
    let paperStrategyId: String?
    let backtestRunId: String?
    let generator: String?

    enum CodingKeys: String, CodingKey {
        case id, generation, seq, status, thesis, spec, critic, run, generator
        case isChampion = "is_champion"
        case parentId = "parent_id"
        case paperStrategyId = "paper_strategy_id"
        case backtestRunId = "backtest_run_id"
    }
}

struct TraceFinalDTO: Codable {
    let focusBrief: String?

    enum CodingKeys: String, CodingKey {
        case focusBrief = "focus_brief"
    }
}

struct TraceDTO: Codable, Identifiable {
    let id: String
    let role: String?
    let steps: FlexibleInt?
    let toolCalls: FlexibleInt?
    let status: String?
    let generation: FlexibleInt?
    let hypothesisId: String?
    let final: TraceFinalDTO?

    enum CodingKeys: String, CodingKey {
        case id, role, steps, status, generation, final
        case toolCalls = "tool_calls"
        case hypothesisId = "hypothesis_id"
    }
}

struct MemoryDTO: Codable, Identifiable {
    let outcome: String?
    let failureMode: String?
    let summary: String?
    let note: String?
    let confidence: FlexibleDouble?
    let sampleCount: FlexibleInt?

    var id: String { "\(outcome ?? "")-\(summary ?? "")" }

    enum CodingKeys: String, CodingKey {
        case outcome, summary, note, confidence
        case failureMode = "failure_mode"
        case sampleCount = "sample_count"
    }
}

struct SummaryCountsDTO: Codable {
    let total: FlexibleInt?
    let gatePassed: FlexibleInt?
    let deployed: FlexibleInt?
    let criticRejected: FlexibleInt?
    let failed: FlexibleInt?

    enum CodingKeys: String, CodingKey {
        case total, deployed, failed
        case gatePassed = "gate_passed"
        case criticRejected = "critic_rejected"
    }
}

struct CampaignDetailDTO: Codable {
    let campaign: CampaignDetailBodyDTO
    let hypotheses: [HypothesisDTO]
    let traces: [TraceDTO]
    let memories: [MemoryDTO]
    let summaryCounts: SummaryCountsDTO

    enum CodingKeys: String, CodingKey {
        case campaign, hypotheses, traces, memories
        case summaryCounts = "summary_counts"
    }
}

struct CampaignDetailBodyDTO: Codable {
    let goal: String?
    let status: String?
    let stage: String?
    let start: String?
    let end: String?
    let completedGenerations: FlexibleInt?
    let config: JSONValue?
    let summary: String?
    let symbols: [String]?
    let names: [String: String]?

    enum CodingKeys: String, CodingKey {
        case goal, status, stage, start, end, config, summary, symbols, names
        case completedGenerations = "completed_generations"
    }
}

struct PromotionDTO: Codable {
    let paperStrategy: JSONValue?
    var id: String? { paperStrategy?["id"]?.stringValue }
    enum CodingKeys: String, CodingKey { case detail, paperStrategy = "paper_strategy" }
    let detail: JSONValue?
}

struct SyncPaperDTO: Codable {
    let memoriesAdded: Int?
    let detail: JSONValue?

    enum CodingKeys: String, CodingKey {
        case detail
        case memoriesAdded = "memories_added"
    }
}

struct TraceStepDTO: Codable, Identifiable {
    let step: FlexibleInt?
    let kind: String?
    let action: String?
    let thought: String?
    let observationPreview: String?
    let error: String?

    var id: String { "\(step?.value ?? 0)-\(kind ?? "")" }

    enum CodingKeys: String, CodingKey {
        case step, kind, action, thought, error
        case observationPreview = "observation_preview"
    }
}

struct TraceDetailDTO: Codable {
    let error: String?
    let trace: [TraceStepDTO]
}

// MARK: - Portfolio optimization

struct VarCvarDTO: Codable {
    let varDaily: FlexibleDouble?
    let varAnnualized: FlexibleDouble?
    let cvarDaily: FlexibleDouble?
    let cvarAnnualized: FlexibleDouble?

    enum CodingKeys: String, CodingKey {
        case varDaily = "var_daily"
        case varAnnualized = "var_annualized"
        case cvarDaily = "cvar_daily"
        case cvarAnnualized = "cvar_annualized"
    }
}

struct OptimizationMetricsDTO: Codable {
    let expectedReturn: FlexibleDouble?
    let volatility: FlexibleDouble?
    let sharpe: FlexibleDouble?
    let maxWeight: FlexibleDouble?
    let diversificationRatio: FlexibleDouble?
    let effectiveBets: FlexibleDouble?
    let varCvar: VarCvarDTO?

    enum CodingKeys: String, CodingKey {
        case volatility, sharpe
        case expectedReturn = "expected_return"
        case maxWeight = "max_weight"
        case diversificationRatio = "diversification_ratio"
        case effectiveBets = "effective_bets"
        case varCvar = "var_cvar"
    }
}

struct RebalanceOrderDTO: Codable, Identifiable {
    let symbol: String
    let currentWeight: FlexibleDouble?
    let targetWeight: FlexibleDouble?
    let direction: String?
    let tradeValue: FlexibleInt?
    let estimatedFee: FlexibleInt?

    var id: String { symbol }

    enum CodingKeys: String, CodingKey {
        case symbol, direction
        case currentWeight = "current_weight"
        case targetWeight = "target_weight"
        case tradeValue = "trade_value"
        case estimatedFee = "estimated_fee"
    }
}

struct RebalanceDTO: Codable {
    let portfolioValue: FlexibleInt?
    let totalTradeValue: FlexibleInt?
    let estimatedTotalFee: FlexibleInt?
    let orders: [RebalanceOrderDTO]

    enum CodingKeys: String, CodingKey {
        case orders
        case portfolioValue = "portfolio_value"
        case totalTradeValue = "total_trade_value"
        case estimatedTotalFee = "estimated_total_fee"
    }
}

struct StressScenarioDTO: Codable, Identifiable {
    let name: String
    let portfolioReturn: FlexibleDouble?
    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name
        case portfolioReturn = "portfolio_return"
    }
}

struct OptimizationDTO: Codable {
    let metrics: OptimizationMetricsDTO?
    let weights: [String: Double]
    let names: [String: String]
    let rebalance: RebalanceDTO?
    let stress: [StressScenarioDTO]
    let sampleStart: String?
    let sampleEnd: String?
    let sampleSessions: FlexibleInt?

    enum CodingKeys: String, CodingKey {
        case metrics, weights, names, rebalance, stress
        case sampleStart = "sample_start"
        case sampleEnd = "sample_end"
        case sampleSessions = "sample_sessions"
    }
}

// MARK: - Symbols & backtest library

struct SymbolResultDTO: Codable, Identifiable {
    let symbol: String
    let name: String?
    var id: String { symbol }
}

struct SymbolSearchDTO: Codable {
    let results: [SymbolResultDTO]
}

struct SymbolResolveDTO: Codable {
    let items: [SymbolResultDTO]
}

struct BacktestListItemDTO: Codable, Identifiable {
    let id: String
    let label: String?
    let strategyLabel: String?
    let start: String?
    let end: String?

    enum CodingKeys: String, CodingKey {
        case id, label, start, end
        case strategyLabel = "strategy_label"
    }
}

struct FactorCatalogItemDTO: Codable, Identifiable {
    let label: String?
    let group: String?
    let description: String?
    var id: String { label ?? "" }
}

struct BacktestDefinitionsDTO: Codable {
    let versions: [JSONValue]
    let defaults: JSONValue?
    let templates: [String: JSONValue]
    let factorCatalog: [FactorCatalogItemDTO]

    enum CodingKeys: String, CodingKey {
        case versions, defaults, templates
        case factorCatalog = "factor_catalog"
    }
}

struct BacktestVariantDTO: Codable, Identifiable {
    let id: String
    let fills: [JSONValue]
    let daily: [JSONValue]
}

struct BacktestRunDTO: Codable, Identifiable {
    let id: String
    let label: String?
    let start: String?
    let end: String?
    let capital: FlexibleInt?
    let benchmarkPct: FlexibleDouble?
    let definition, rules, performance: JSONValue?
    let source: String?
    let inputHash: String?
    let walkForward: JSONValue?
    let variants: [BacktestVariantDTO]
    let coverage: [JSONValue]

    enum CodingKeys: String, CodingKey {
        case id, label, start, end, capital, source, variants, coverage, definition, rules, performance
        case benchmarkPct = "benchmark_pct"
        case inputHash = "input_hash"
        case walkForward = "walk_forward"
    }
}

struct VerifyAckDTO: Codable {
    let verified: Bool?
}

struct CompareAckDTO: Codable {
    let id: String?
}

struct SensitivityScenarioDTO: Codable, Identifiable {
    let index: FlexibleInt?
    let change: JSONValue?
    let unavailable: String?
    let stats: [String: JSONValue]?

    var id: String { "\(index?.value ?? 0)" }
}

struct SensitivityDTO: Codable {
    let id: String?
    let scenarios: [SensitivityScenarioDTO]
}

struct DateRangeDTO: Codable {
    let start: String?
    let end: String?
    let sessions: FlexibleInt?
}

struct RobustnessSelectedDTO: Codable {
    let change: [String: Double]?
    let score: FlexibleDouble?
    let index: FlexibleInt?
}

struct RobustnessTestStatsDTO: Codable {
    let returnPct: FlexibleDouble?
    let drawdownPct: FlexibleDouble?
    let pnl: FlexibleDouble?

    enum CodingKeys: String, CodingKey {
        case pnl
        case returnPct = "return_pct"
        case drawdownPct = "drawdown_pct"
    }
}

struct TruncatedCheckDTO: Codable {
    let tailSessions: FlexibleInt?
    let truncatedReturnPct: FlexibleDouble?
    let returnDeltaPct: FlexibleDouble?

    enum CodingKeys: String, CodingKey {
        case tailSessions = "tail_sessions"
        case truncatedReturnPct = "truncated_return_pct"
        case returnDeltaPct = "return_delta_pct"
    }
}

struct RobustnessGridRowDTO: Codable, Identifiable {
    let change: [String: Double]?
    let score: FlexibleDouble?
    let closed: FlexibleInt?
    let index: FlexibleInt?
    let stats: [String: JSONValue]

    var id: String { "\(index?.value ?? 0)" }
}

struct RobustnessDTO: Codable {
    let selected: RobustnessSelectedDTO?
    let training: DateRangeDTO?
    let testing: DateRangeDTO?
    let testStats: RobustnessTestStatsDTO?
    let truncatedCheck: TruncatedCheckDTO?
    let grid: [RobustnessGridRowDTO]

    enum CodingKeys: String, CodingKey {
        case selected, training, testing, grid
        case testStats = "test_stats"
        case truncatedCheck = "truncated_check"
    }
}

struct RiskMetricsDTO: Codable {
    let source: String?
    let sharpe: FlexibleDouble?
    let annualizedSharpe: FlexibleDouble?
    let volatilityAnnualized: FlexibleDouble?
    let maxDrawdown: FlexibleDouble?
    let varPct: FlexibleDouble?
    let expectedShortfall: FlexibleDouble?
    let kellyFraction: FlexibleDouble?
    let sampleCount: FlexibleInt?

    enum CodingKeys: String, CodingKey {
        case source, sharpe
        case varPct = "var"
        case annualizedSharpe = "annualized_sharpe"
        case volatilityAnnualized = "volatility_annualized"
        case maxDrawdown = "max_drawdown"
        case expectedShortfall = "expected_shortfall"
        case kellyFraction = "kelly_fraction"
        case sampleCount = "sample_count"
    }
}

struct ForecastRowDTO: Codable, Identifiable {
    let time: String
    let open: FlexibleDouble?
    let high: FlexibleDouble?
    let low: FlexibleDouble?
    let close: FlexibleDouble?
    var id: String { time }
}

struct ForecastDTO: Codable {
    let forecast: [ForecastRowDTO]
}
struct EvidenceDisplayDTO: Codable {
    let title: String?
    let symbol: String?
    let kind: String?
}

struct BriefCreateDTO: Codable {
    let id: Int
}
