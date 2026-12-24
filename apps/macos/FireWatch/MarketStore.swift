import Foundation

@MainActor
final class MarketStore: ObservableObject {
    @Published var overview: PaperOverviewDTO?
    @Published var recentBriefs: [BriefListItemDTO] = []
    @Published var sectors: [String] = []
    @Published var stockPool: [CatalogSecurityDTO] = []
    @Published var stockPoolTotal = 0
    @Published var stockDetail: StockDetailDTO?
    @Published var factors: [String: JSONValue] = [:]
    @Published var warehouse: WarehouseDTO?
    @Published var feeds: FeedsDTO?
    @Published var calendars: [Market: CalendarDTO] = [:]
    @Published var loading = false
    @Published var error: String?

    // MARK: - Observatory (multi-asset)

    @Published var observatory: ObservatoryOverviewDTO?
    @Published var observatoryLoading = false
    @Published var observatoryError: String?
    @Published var watchlistQuotes: [String: ObservatoryQuote] = [:]
    @Published var watchlistIndustries: [String: String] = [:]
    @Published var watchlistMissing: Set<String> = []
    @Published var watchlistLoading = false
    @Published var boardRows: [ObservatoryBoardItem] = []
    @Published var concepts: [ObservatoryBoardItem] = []
    @Published var selectedBoardId: String?
    @Published var selectedBoardName: String?
    @Published var boardMembers: [ObservatoryBoardMemberRow] = []
    @Published var boardMembersLoading = false
    @Published var boardMembersError: String?
    @Published var boardMembersTotal = 0
    @Published var assetListRows: [AssetListRowDTO] = []
    @Published var assetListTotal = 0
    @Published var assetListLoading = false
    @Published var assetListError: String?
    @Published var assetListPartial = false
    @Published var assetListSource: String?
    @Published var assetListNote: String?
    @Published var assetDetail: AssetDetailDTO?
    @Published var assetDetailLoading = false
    @Published var assetDetailError: String?
    @Published var assetBars: [Bar] = []
    @Published var stockPoolQuotes: [String: Quote] = [:]
    @Published var stockDetailQuotes: [String: Quote] = [:]

    private let apiProvider: @MainActor () -> APIClient

    init(apiProvider: @escaping @MainActor () -> APIClient) {
        self.apiProvider = apiProvider
    }

    func loadOverview(market: Market, account: String) async {
        loading = true; error = nil
        do {
            async let paperTask: PaperOverviewDTO = apiProvider().requestCodable("/api/paper", account: account)
            async let briefsTask: BriefListResponseDTO = apiProvider().requestCodable("/api/station/briefs", account: account)
            async let catalogTask: CatalogDTO = apiProvider().requestCodable("/api/research-catalog")
            overview = try await paperTask
            recentBriefs = try await briefsTask.reports
            sectors = (try await catalogTask).sectorNames
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func loadStockPool(market: Market, account: String, query: String, concept: String, exchange: String, offset: Int) async {
        loading = true; error = nil
        do {
            var path = "/api/catalog/securities?market=\(market.rawValue)&offset=\(offset)&limit=32"
            if !query.isEmpty { path += "&q=\(query)" }
            if !concept.isEmpty { path += "&concept=\(concept)" }
            if market == .CN, !exchange.isEmpty { path += "&tag=\(exchange)" }
            let pool: CatalogPoolDTO = try await apiProvider().requestCodable(path, account: account)
            stockPool = pool.rows
            stockPoolTotal = pool.total
            await enrichStockPoolQuotes(symbols: pool.rows.map(\.symbol))
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    private func enrichStockPoolQuotes(symbols: [String]) async {
        guard !symbols.isEmpty else { return }
        do {
            let body = JSONValue.object(["symbols": .array(symbols.map(JSONValue.text))])
            let value = try await apiProvider().request("/api/market/assets/quotes", method: "POST", body: body)
            var updated: [String: Quote] = [:]
            for (symbol, raw) in value["quotes"]?.objectValue ?? [:] {
                if let quote = Quote(value: raw) { updated[symbol] = quote }
            }
            stockPoolQuotes = updated
        } catch {
            // 目录行情补全失败不阻断股票池主列表展示
        }
    }

    func loadStockDetail(symbol: String, account: String) async {
        loading = true; error = nil
        do {
            async let fundamentalsTask: FundamentalsDTO = apiProvider().requestCodable("/api/market/fundamentals/\(symbol)", account: account)
            async let factorsTask = apiProvider().request("/api/market/factors/\(symbol)", account: account)
            async let profileTask: CompanyProfileDTO = apiProvider().requestCodable("/api/market/company/profile?symbol=\(symbol)", account: account)
            async let financialsTask: FinancialsDTO = apiProvider().requestCodable("/api/market/company/financials?symbol=\(symbol)", account: account)
            async let flowTask: FlowDTO = apiProvider().requestCodable("/api/market/company/flow?symbol=\(symbol)", account: account)
            async let holdersTask: HolderCountsDTO = apiProvider().requestCodable("/api/market/company/holders?symbol=\(symbol)", account: account)
            async let newsTask: NewsDTO = apiProvider().requestCodable("/api/market/company/news?symbol=\(symbol)", account: account)
            async let disclosuresTask: DisclosuresDTO = apiProvider().requestCodable("/api/market/disclosures?symbol=\(symbol)", account: account)
            let fundamentals = try await fundamentalsTask
            factors = (try await factorsTask)["factors"]?.objectValue ?? [:]
            stockDetail = StockDetailDTO(
                fundamentals: fundamentals.rows,
                profile: try await profileTask,
                financials: (try await financialsTask).items,
                flow: (try await flowTask).items,
                holders: try await holdersTask,
                news: (try await newsTask).items,
                disclosures: (try await disclosuresTask).items
            )
            await enrichStockDetailQuote(symbol: symbol)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    private func enrichStockDetailQuote(symbol: String) async {
        do {
            let body = JSONValue.object(["symbols": .array([.text(symbol)])])
            let value = try await apiProvider().request("/api/market/assets/quotes", method: "POST", body: body)
            if let raw = value["quotes"]?[symbol], let quote = Quote(value: raw) {
                stockDetailQuotes[symbol] = quote
            }
        } catch {
            // 个股行情兜底失败时继续依赖 WS 推送与目录快照
        }
    }

    // MARK: - Observatory loading

    func loadObservatory(market: String) async {
        observatoryLoading = true; observatoryError = nil
        do {
            observatory = try await apiProvider().requestCodable("/api/market/observatory/overview?market=\(market)")
            boardRows = observatory?.industries ?? []
            concepts = observatory?.concepts ?? []
            if selectedBoardId == nil, let first = boardRows.first {
                await loadBoardMembers(boardId: first.id, name: first.name ?? first.boardId ?? "")
            }
        } catch {
            observatoryError = (error as? APIError)?.message ?? error.localizedDescription
        }
        observatoryLoading = false
    }

    func loadWatchlistEnrich(symbols: [String]) async {
        guard !symbols.isEmpty else { watchlistQuotes = [:]; watchlistIndustries = [:]; watchlistMissing = []; return }
        watchlistLoading = true
        do {
            let body = JSONValue.object(["symbols": .array(symbols.map(JSONValue.text))])
            let value = try await apiProvider().request("/api/market/observatory/watchlist-enrich", method: "POST", body: body)
            var quotes: [String: ObservatoryQuote] = [:]
            for (symbol, raw) in value["quotes"]?.objectValue ?? [:] {
                if let quote = ObservatoryQuote(value: raw) { quotes[symbol] = quote }
            }
            watchlistQuotes = quotes
            watchlistIndustries = (value["industries"]?.objectValue ?? [:]).reduce(into: [String: String]()) { result, entry in
                if let name = entry.value["name"]?.stringValue { result[entry.key] = name }
            }
            watchlistMissing = Set(value["missing"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        } catch {
            observatoryError = (error as? APIError)?.message ?? error.localizedDescription
        }
        watchlistLoading = false
    }

    func loadBoardMembers(boardId: String, name: String) async {
        selectedBoardId = boardId
        selectedBoardName = name
        boardMembersLoading = true; boardMembersError = nil
        do {
            let dto: ObservatoryBoardMembersDTO = try await apiProvider().requestCodable("/api/market/observatory/board-members?board=\(boardId)&offset=0&limit=100")
            boardMembers = dto.rows ?? []
            boardMembersTotal = dto.total ?? boardMembers.count
        } catch {
            boardMembersError = (error as? APIError)?.message ?? error.localizedDescription
        }
        boardMembersLoading = false
    }

    func loadAssetList(assetClass: String, category: String, sort: String, offset: Int, limit: Int) async {
        assetListLoading = true; assetListError = nil
        do {
            let dto: AssetListDTO = try await apiProvider().requestCodable("/api/market/assets/list?asset_class=\(assetClass)&category=\(category)&sort=\(sort)&direction=desc&offset=\(offset)&limit=\(limit)")
            assetListRows = dto.rows ?? []
            assetListTotal = dto.total ?? assetListRows.count
            assetListPartial = dto.partial ?? false
            assetListSource = dto.source
            assetListNote = dto.note
        } catch {
            assetListError = (error as? APIError)?.message ?? error.localizedDescription
        }
        assetListLoading = false
    }

    func fetchQuotes(symbols: [String], assetClass: String? = nil) async -> [String: ObservatoryQuote] {
        guard !symbols.isEmpty else { return [:] }
        var fields: [String: JSONValue] = ["symbols": .array(symbols.map(JSONValue.text))]
        if let assetClass { fields["asset_class"] = .text(assetClass) }
        do {
            let value = try await apiProvider().request("/api/market/assets/quotes", method: "POST", body: .object(fields))
            var result: [String: ObservatoryQuote] = [:]
            for (symbol, raw) in value["quotes"]?.objectValue ?? [:] {
                if let quote = ObservatoryQuote(value: raw) { result[symbol] = quote }
            }
            return result
        } catch {
            return [:]
        }
    }

    func loadAssetDetail(symbol: String, assetClass: String) async {
        assetDetailLoading = true; assetDetailError = nil
        do {
            assetDetail = try await apiProvider().requestCodable("/api/market/assets/detail?symbol=\(symbol)&asset_class=\(assetClass)")
            assetBars = (assetDetail?.bars ?? []).compactMap(Bar.init(value:))
        } catch {
            assetDetailError = (error as? APIError)?.message ?? error.localizedDescription
        }
        assetDetailLoading = false
    }

    func loadAssetBars(symbol: String, assetClass: String, period: String) async {
        do {
            let value = try await apiProvider().request("/api/market/assets/bars?symbol=\(symbol)&asset_class=\(assetClass)&period=\(period)&adjustment=raw")
            assetBars = (value["rows"]?.arrayValue ?? []).compactMap(Bar.init(value:))
        } catch {
            assetDetailError = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func loadDataSource() async {
        loading = true; error = nil
        do {
            async let warehouseTask: WarehouseDTO = apiProvider().requestCodable("/api/market/warehouse")
            async let feedsTask: FeedsDTO = apiProvider().requestCodable("/api/market/feeds")
            warehouse = try await warehouseTask
            feeds = try await feedsTask
            await loadCalendars(from: warehouse?.coverage ?? [])
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    private func loadCalendars(from coverage: [CoverageDTO]) async {
        let dates = coverage.flatMap { [$0.first, $0.last] }.compactMap { $0 }
        guard let start = dates.min(), let end = dates.max() else { return }
        for market in [Market.CN, .HK, .US] {
            do {
                calendars[market] = try await apiProvider().requestCodable("/api/market/calendar/\(market.rawValue)?start=\(start)&end=\(end)")
            } catch {
                // 单个市场日历失败不阻断整体数据源视图
            }
        }
    }
}

struct CatalogPoolDTO: Codable {
    let rows: [CatalogSecurityDTO]
    let total: Int
}

struct FundamentalsDTO: Codable {
    let rows: [FundamentalRowDTO]
}

struct FinancialsDTO: Codable {
    let items: [FinancialItemDTO]
}

struct FlowDTO: Codable {
    let items: [FlowItemDTO]
}

struct NewsDTO: Codable {
    let items: [NewsItemDTO]
}

struct DisclosuresDTO: Codable {
    let items: [DisclosureItemDTO]
}