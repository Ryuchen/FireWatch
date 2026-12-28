import Foundation

// MARK: - Observatory overview models

struct ObservatoryBreadthBucket: Codable, Hashable {
    let key: String?
    let label: String?
    let count: Int?
}

struct ObservatoryBreadth: Codable {
    let up: Int?
    let down: Int?
    let flat: Int?
    let traded: Int?
    let unquoted: Int?
    let total: Int?
    let limitUp: Int?
    let limitDown: Int?
    let strongUp: Int?
    let strongDown: Int?
    let medianPct: Double?
    let turnoverAmount: Double?
    let buckets: [ObservatoryBreadthBucket]

    enum CodingKeys: String, CodingKey {
        case up, down, flat, traded, unquoted, total, buckets
        case limitUp = "limit_up"
        case limitDown = "limit_down"
        case strongUp = "strong_up"
        case strongDown = "strong_down"
        case medianPct = "median_pct"
        case turnoverAmount = "turnover_amount"
    }
}

struct ObservatoryBoardLead: Codable {
    let symbol: String?
    let name: String?
    let price: Double?
    let changePct: Double?

    enum CodingKeys: String, CodingKey {
        case symbol, name, price
        case changePct = "change_pct"
    }
}

struct ObservatoryBoardItem: Codable, Identifiable {
    let boardId: String?
    let canonicalBoardId: String?
    let sourceBoardId: String?
    let name: String?
    let changePct: Double?
    let pct5d: Double?
    let pct20d: Double?
    let upCount: Double?
    let memberCount: Double?
    let turnoverAmount: Double?
    let mainInflow: Double?
    let turnoverPct: Double?
    let lead: ObservatoryBoardLead?
    let source: String?

    var id: String { canonicalBoardId ?? boardId ?? name ?? UUID().uuidString }

    enum CodingKeys: String, CodingKey {
        case name, lead, source
        case boardId = "board_id"
        case canonicalBoardId = "canonical_board_id"
        case sourceBoardId = "source_board_id"
        case changePct = "change_pct"
        case pct5d = "pct_5d"
        case pct20d = "pct_20d"
        case upCount = "up_count"
        case memberCount = "member_count"
        case turnoverAmount = "turnover_amount"
        case mainInflow = "main_inflow"
        case turnoverPct = "turnover_pct"
    }
}

private struct LossyElement<Element: Decodable>: Decodable {
    let value: Element?
    init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
}

struct ObservatoryOverviewDTO: Codable {
    let market: String?
    let asOf: String?
    let source: String?
    let stale: Bool?
    let warnings: [String]?
    let breadth: ObservatoryBreadth?
    let industries: [ObservatoryBoardItem]?
    let concepts: [ObservatoryBoardItem]?

    enum CodingKeys: String, CodingKey {
        case market, source, stale, warnings, breadth, industries, concepts
        case asOf = "as_of"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        market = try? c.decode(String.self, forKey: .market)
        asOf = try? c.decode(String.self, forKey: .asOf)
        source = try? c.decode(String.self, forKey: .source)
        stale = try? c.decode(Bool.self, forKey: .stale)
        warnings = try? c.decode([String].self, forKey: .warnings)
        breadth = try? c.decode(ObservatoryBreadth.self, forKey: .breadth)
        industries = (try? c.decode([LossyElement<ObservatoryBoardItem>].self, forKey: .industries))?.compactMap(\.value)
        concepts = (try? c.decode([LossyElement<ObservatoryBoardItem>].self, forKey: .concepts))?.compactMap(\.value)
    }
}

// MARK: - Watchlist enrich models

struct ObservatoryQuote: Equatable {
    let symbol: String
    let name: String
    let price: Double?
    let previousClose: Double?
    let changePct: Double?
    let changeBasis: String?
    let volume: Double?
    let turnoverAmount: Double?
    let currency: String
    let quoteCurrency: String?
    let source: String
    let asOf: String
    let open: Double?
    let high: Double?
    let low: Double?
    let turnoverPct: Double?
    let pe: Double?
    let pb: Double?
    let marketCap: Double?
    let floatCap: Double?
    let relativeVolume: Double?
    let amplitudePct: Double?
    let limitUp: Double?
    let limitDown: Double?
    let bid: [OrderBookLevel]
    let ask: [OrderBookLevel]
    let prevSettle: Double?
    let openInterest: Double?
    let unitLabel: String?
    let assetClass: String?

    init?(value: JSONValue) {
        guard let symbol = value["symbol"]?.stringValue else { return nil }
        self.symbol = symbol
        name = value["name"]?.stringValue ?? symbol
        price = value["price"]?.doubleValue
        previousClose = value["previous_close"]?.doubleValue
        changePct = value["change_pct"]?.doubleValue
        changeBasis = value["change_basis"]?.stringValue
        volume = value["volume"]?.doubleValue
        turnoverAmount = value["turnover_amount"]?.doubleValue
        currency = value["currency"]?.stringValue ?? "CNY"
        quoteCurrency = value["quote_currency"]?.stringValue
        source = value["source"]?.stringValue ?? ""
        asOf = value["as_of"]?.stringValue ?? ""
        open = value["open"]?.doubleValue
        high = value["high"]?.doubleValue
        low = value["low"]?.doubleValue
        turnoverPct = value["turnover_pct"]?.doubleValue
        pe = value["pe"]?.doubleValue
        pb = value["pb"]?.doubleValue
        marketCap = value["market_cap"]?.doubleValue
        floatCap = value["float_cap"]?.doubleValue
        relativeVolume = value["relative_volume"]?.doubleValue
        amplitudePct = value["amplitude_pct"]?.doubleValue
        limitUp = value["limit_up"]?.doubleValue
        limitDown = value["limit_down"]?.doubleValue
        bid = value["bid"]?.arrayValue?.compactMap(OrderBookLevel.init(value:)) ?? []
        ask = value["ask"]?.arrayValue?.compactMap(OrderBookLevel.init(value:)) ?? []
        prevSettle = value["prev_settle"]?.doubleValue
        openInterest = value["open_interest"]?.doubleValue
        unitLabel = value["unit_label"]?.stringValue
        assetClass = value["asset_class"]?.stringValue
    }
}

struct ObservatoryIndustryInfo: Codable {
    let boardId: String?
    let name: String?

    enum CodingKeys: String, CodingKey {
        case name
        case boardId = "board_id"
    }
}

struct WatchlistEnrichDTO: Codable {
    let asOf: String?
    let quotes: [String: JSONValue]?
    let industries: [String: ObservatoryIndustryInfo]?
    let missing: [String]?
    let assetClasses: [String: String]?

    enum CodingKeys: String, CodingKey {
        case quotes, industries, missing
        case asOf = "as_of"
        case assetClasses = "asset_classes"
    }
}

// MARK: - Board members models

struct ObservatoryBoardMemberRow: Codable, Identifiable {
    let symbol: String
    let name: String?
    let industry: String?
    let price: Double?
    let changePct: Double?
    let turnoverAmount: Double?
    let turnoverPct: Double?
    let pe: Double?
    let pb: Double?
    let marketCap: Double?
    let relativeVolume: Double?
    let asOf: String?
    let source: String?

    var id: String { symbol }

    enum CodingKeys: String, CodingKey {
        case symbol, name, industry, price, pe, pb, source
        case changePct = "change_pct"
        case turnoverAmount = "turnover_amount"
        case turnoverPct = "turnover_pct"
        case marketCap = "market_cap"
        case relativeVolume = "relative_volume"
        case asOf = "as_of"
    }
}

struct ObservatoryBoardMembersDTO: Codable {
    let boardId: String?
    let name: String?
    let kind: String?
    let market: String?
    let total: Int?
    let offset: Int?
    let limit: Int?
    let rows: [ObservatoryBoardMemberRow]?
    let missingQuotes: Int?
    let source: String?
    let asOf: String?

    enum CodingKeys: String, CodingKey {
        case name, kind, market, total, offset, limit, rows, source
        case boardId = "board_id"
        case missingQuotes = "missing_quotes"
        case asOf = "as_of"
    }
}

// MARK: - Multi-asset list & detail models

struct AssetListRowDTO: Codable, Identifiable {
    let symbol: String
    let name: String?
    let price: Double?
    let changePct: Double?
    let currency: String?
    let quoteCurrency: String?
    let source: String?
    let asOf: String?
    let instrument: String?
    let unitLabel: String?
    let changeBasis: String?
    let category: String?
    let categoryLabel: String?
    let changeAmount: Double?
    let volume: Double?
    let high: Double?
    let low: Double?
    let open: Double?
    let previousClose: Double?
    let prevSettle: Double?
    let prevClose: Double?
    let openInterest: Double?
    let mainInflow: Double?
    let turnoverPct: Double?
    let turnoverAmount: Double?

    var id: String { symbol }

    enum CodingKeys: String, CodingKey {
        case symbol, name, price, currency, source, category, volume, high, low, open, instrument
        case quoteCurrency = "quote_currency"
        case asOf = "as_of"
        case changePct = "change_pct"
        case unitLabel = "unit_label"
        case changeBasis = "change_basis"
        case categoryLabel = "category_label"
        case changeAmount = "change_amount"
        case previousClose = "previous_close"
        case prevSettle = "prev_settle"
        case prevClose = "prev_close"
        case openInterest = "open_interest"
        case mainInflow = "main_inflow"
        case turnoverPct = "turnover_pct"
        case turnoverAmount = "turnover_amount"
    }
}

struct AssetListDTO: Codable {
    let rows: [AssetListRowDTO]?
    let assetClass: String?
    let total: Int?
    let category: String?
    let offset: Int?
    let limit: Int?
    let source: String?
    let sources: [String]?
    let partial: Bool?
    let stale: Bool?
    let missing: [String]?
    let degraded: [JSONValue]?
    let asOf: String?
    let note: String?

    enum CodingKeys: String, CodingKey {
        case rows, total, category, offset, limit, source, sources, partial, stale, missing, degraded, note
        case assetClass = "asset_class"
        case asOf = "as_of"
    }
}

struct AssetContractDTO: Codable {
    let instrument: String?
    let exchange: String?
    let unitLabel: String?
    let multiplier: Double?
    let prevSettle: Double?
    let openInterest: Double?
    let changeBasis: String?
    let margin: Double?

    enum CodingKeys: String, CodingKey {
        case instrument, exchange, multiplier, margin
        case unitLabel = "unit_label"
        case prevSettle = "prev_settle"
        case openInterest = "open_interest"
        case changeBasis = "change_basis"
    }
}

struct AssetRelatedItemDTO: Codable, Identifiable {
    let symbol: String
    let assetClass: String?
    let label: String?

    var id: String { symbol }

    enum CodingKeys: String, CodingKey {
        case symbol, label
        case assetClass = "asset_class"
    }
}

struct AssetSourceComparisonDTO: Codable, Identifiable {
    let adapter: String?
    let name: String?
    let available: Bool?
    let price: Double?
    let currency: String?
    let quoteCurrency: String?
    let changePct: Double?
    let asOf: String?
    let reason: String?
    let medianPrice: Double?
    let deviationPct: Double?

    var id: String { adapter ?? name ?? UUID().uuidString }

    enum CodingKeys: String, CodingKey {
        case adapter, name, available, price, currency, reason
        case quoteCurrency = "quote_currency"
        case changePct = "change_pct"
        case asOf = "as_of"
        case medianPrice = "median_price"
        case deviationPct = "deviation_pct"
    }
}

struct AssetLinkageLegDTO: Codable, Identifiable {
    let leg: String?
    let symbol: String?
    let label: String?
    let available: Bool?
    let price: Double?
    let changePct: Double?
    let currency: String?
    let unitLabel: String?
    let instrument: String?
    let source: String?
    let asOf: String?

    var id: String { leg ?? symbol ?? UUID().uuidString }

    enum CodingKeys: String, CodingKey {
        case leg, symbol, label, available, price, currency, source
        case changePct = "change_pct"
        case unitLabel = "unit_label"
        case instrument
        case asOf = "as_of"
    }
}

struct AssetBarsMetaDTO: Codable {
    let basis: String?
    let source: String?
    let sourceUrl: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case basis, source, error
        case sourceUrl = "source_url"
    }
}

struct AssetDetailDTO: Codable {
    let symbol: String?
    let assetClass: String?
    let name: String?
    let currency: String?
    let unitLabel: String?
    let instrument: String?
    let quote: JSONValue?
    let bars: [JSONValue]?
    let barsMeta: AssetBarsMetaDTO?
    let partial: Bool?
    let degraded: [JSONValue]?
    let asOf: String?
    let source: String?
    let sources: [String]?
    let contract: AssetContractDTO?
    let related: [AssetRelatedItemDTO]?
    let sourcesComparison: [AssetSourceComparisonDTO]?
    let linkage: [AssetLinkageLegDTO]?
    let linkSpreadPct: Double?
    let linkNote: String?
    let category: String?
    let categoryLabel: String?

    enum CodingKeys: String, CodingKey {
        case symbol, name, currency, quote, bars, partial, degraded, source, sources, contract, related, linkage, category
        case assetClass = "asset_class"
        case unitLabel = "unit_label"
        case instrument
        case barsMeta = "bars_meta"
        case asOf = "as_of"
        case sourcesComparison = "sources_comparison"
        case linkSpreadPct = "link_spread_pct"
        case linkNote = "link_note"
        case categoryLabel = "category_label"
    }
}

// MARK: - Pure grouping & formatting logic (testable without UI)

enum WatchlistGroupMode: String, CaseIterable {
    case industry, research
}

struct WatchlistGroup: Identifiable {
    let key: String
    let title: String
    let members: [WatchStock]
    let quotes: [String: ObservatoryQuote]
    let industryChangePct: Double?

    var id: String { key }

    var quotedCount: Int { members.filter { quotes[$0.symbol] != nil }.count }

    var averageChangePct: Double? {
        let values = members.compactMap { quotes[$0.symbol]?.changePct }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    var upCount: Int { members.filter { (quotes[$0.symbol]?.changePct ?? 0) > 0 }.count }
    var downCount: Int { members.filter { (quotes[$0.symbol]?.changePct ?? 0) < 0 }.count }
    var flatCount: Int { members.filter { (quotes[$0.symbol]?.changePct ?? 0) == 0 }.count }
}

enum WatchlistGrouper {
    static let unclassifiedIndustryKey = "未分类行业"
    static let ungroupedResearchKey = "未分组"

    static func group(stocks: [WatchStock],
                      quotes: [String: ObservatoryQuote],
                      industries: [String: String],
                      mode: WatchlistGroupMode,
                      industryBenchmarks: [String: Double] = [:]) -> [WatchlistGroup] {
        var buckets: [String: [WatchStock]] = [:]
        for stock in stocks {
            let key: String
            switch mode {
            case .industry:
                key = industries[stock.symbol] ?? unclassifiedIndustryKey
            case .research:
                key = stock.sector.isEmpty ? ungroupedResearchKey : stock.sector
            }
            buckets[key, default: []].append(stock)
        }
        var groups = buckets.map { key, members in
            WatchlistGroup(
                key: key,
                title: key,
                members: members,
                quotes: quotes,
                industryChangePct: mode == .industry ? industryBenchmarks[key] : nil
            )
        }
        groups.sort { lhs, rhs in
            switch (lhs.averageChangePct, rhs.averageChangePct) {
            case (let left?, let right?):
                if left != right { return left > right }
                return lhs.key < rhs.key
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return lhs.key < rhs.key
            }
        }
        return groups
    }
}

enum AssetFormat {
    static func displayCode(_ symbol: String) -> String { symbol.uppercased() }

    static func price(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        if value >= 1000 { return String(format: "%.2f", value) }
        if value >= 100 { return String(format: "%.2f", value) }
        return String(format: "%.3f", value)
    }

    static func changeBasisLabel(_ basis: String?) -> String {
        switch basis {
        case "prev_settle": return "较昨结算"
        case "24h": return "24小时"
        default: return ""
        }
    }

    static func quoteCurrencyLabel(_ row: AssetListRowDTO) -> String {
        row.quoteCurrency ?? row.currency ?? "—"
    }
}

func formatDegradedEntries(_ entries: [JSONValue]?) -> String {
    guard let entries, !entries.isEmpty else { return "" }
    let adapters: [String: String] = [
        "tencent": "腾讯财经", "eastmoney": "东方财富", "sina": "新浪财经", "sina_etf": "新浪基金", "sina_futures": "新浪期货",
        "local_compute": "本地计算", "yahoo": "Yahoo Finance", "binance": "币安", "coingecko": "CoinGecko",
    ]
    let reasons: [String: String] = [
        "CircuitOpenError": "熔断保护中", "RemoteProtocolError": "连接中断", "TimeoutError": "请求超时",
        "HTTPStatusError": "接口拒绝访问", "UnsupportedCapability": "不支持该数据",
    ]
    let parts = entries.compactMap { entry -> String? in
        if let text = entry.stringValue { return text }
        guard let adapter = entry["adapter"]?.stringValue else { return nil }
        let name = adapters[adapter] ?? adapter
        guard let reason = entry["reason"]?.stringValue, !reason.isEmpty else { return name }
        return "\(name)（\(reasons[reason] ?? reason)）"
    }
    return parts.joined(separator: "、")
}
