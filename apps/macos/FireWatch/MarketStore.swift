import Foundation

@MainActor
final class MarketStore: ObservableObject {
    @Published var overview: PaperOverviewDTO?
    @Published var recentBriefs: [BriefListItemDTO] = []
    @Published var sectors: [String] = []
    static let stockPoolPageSize = 32
    @Published var pool = PoolFilters()
    private var poolRequest = UUID()
    @Published var stockPool: [CatalogSecurityDTO] = []
    @Published var stockPoolTotal = 0
    @Published var stockDetail: StockDetailDTO?
    @Published var stockDetailSymbol: String?
    @Published var factors: [String: JSONValue] = [:]
    @Published var detailSectionErrors: [String: String] = [:]
    @Published var intelReports: [IntelReportItemDTO] = []
    @Published var intelReportsLoading = false
    @Published var intelReportsError: String?
    @Published var intelDividends: [IntelDividendItemDTO] = []
    @Published var intelDividendsLoading = false
    @Published var intelDividendsError: String?
    @Published var intelBusiness: [IntelBusinessItemDTO] = []
    @Published var intelBusinessDates: [String] = []
    @Published var intelBusinessSelectedDate: String?
    @Published var intelBusinessLoading = false
    @Published var intelBusinessError: String?
    @Published var intradayPoints: [IntradayPoint] = []
    @Published var intradayPrevClose: Double?
    @Published var intradayLoading = false
    @Published var intradayError: String?
    @Published var intradaySource: String?
    @Published var disclosureFinancials: [DisclosureItemDTO] = []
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
        let request = UUID()
        poolRequest = request
        loading = true; error = nil
        defer { if poolRequest == request { loading = false } }
        do {
            let pool = try await apiProvider().stockPool(market: market.rawValue, query: query, concept: concept,
                                                         tag: market == .CN ? exchange : "", offset: offset,
                                                         limit: Self.stockPoolPageSize, account: account)
            guard request == poolRequest, !Task.isCancelled else { return }
            stockPool = pool.rows
            stockPoolTotal = pool.total
            if let notice = pool.notice { error = notice }
            await enrichStockPoolQuotes(symbols: pool.rows.map(\.symbol), request:request)
        } catch {
            guard request == poolRequest, !Task.isCancelled else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    private func enrichStockPoolQuotes(symbols: [String], request: UUID) async {
        guard !symbols.isEmpty else { return }
        do {
            let body = JSONValue.object(["symbols": .array(symbols.map(JSONValue.text))])
            let value = try await apiProvider().request("/api/market/assets/quotes", method: "POST", body: body)
            var updated: [String: Quote] = [:]
            for (symbol, raw) in value["quotes"]?.objectValue ?? [:] {
                if let quote = Quote(value: raw) { updated[symbol] = quote }
            }
            guard request == poolRequest, !Task.isCancelled else { return }
            stockPoolQuotes = updated
        } catch {
            // 目录行情补全失败不阻断股票池主列表展示
        }
    }

    nonisolated static func emptyStockDetail() -> StockDetailDTO {
        let raw = #"{"fundamentals":[],"profile":null,"financials":[],"flow":[],"holders":{"counts":[],"institutional_history":[],"positions":[],"float_positions":[],"events":[]},"news":[],"disclosures":[]}"#
        return try! JSONDecoder().decode(StockDetailDTO.self, from: Data(raw.utf8))
    }

    private func captureSection<T>(_ key: String, _ work: @escaping () async throws -> T) async -> (value: T?, message: String?) {
        do {
            return (try await work(), nil)
        } catch {
            return (nil, (error as? APIError)?.message ?? error.localizedDescription)
        }
    }

    func loadStockDetail(symbol: String, account: String) async {
        if stockDetail == nil || stockDetailSymbol != symbol {
            stockDetail = Self.emptyStockDetail()
            stockDetailSymbol = symbol
            disclosureFinancials = []
        }
        loading = true
        error = nil
        detailSectionErrors = [:]
        async let fundamentalsR = captureSection("fundamentals") { try await self.apiProvider().requestCodable("/api/market/fundamentals/\(symbol)", account: account) as FundamentalsDTO }
        async let factorsR = captureSection("factors") {
            let key = try MarketSymbol.normalize(symbol)
            let series = try await self.apiProvider().request("/api/market/series?symbol=\(key)&period=day&adjustment=qfq", account: account)
            return try Indicators.snapshot(series: series)
        }
        async let profileR = captureSection("profile") { try await self.apiProvider().requestCodable("/api/market/company/profile?symbol=\(symbol)", account: account) as CompanyProfileDTO }
        async let financialsR = captureSection("financials") { try await self.apiProvider().requestCodable("/api/market/company/financials?symbol=\(symbol)", account: account) as FinancialsDTO }
        async let flowR = captureSection("flow") { try await self.apiProvider().requestCodable("/api/market/company/flow?symbol=\(symbol)", account: account) as FlowDTO }
        async let holdersR = captureSection("holders") { try await self.apiProvider().requestCodable("/api/market/company/holders?symbol=\(symbol)", account: account) as HolderCountsDTO }
        async let newsR = captureSection("news") { try await self.apiProvider().requestCodable("/api/market/company/news?symbol=\(symbol)", account: account) as NewsDTO }
        async let disclosuresR = captureSection("disclosures") { try await self.apiProvider().requestCodable("/api/market/disclosures?symbol=\(symbol)", account: account) as DisclosuresDTO }
        let rFund = await fundamentalsR
        let rFac = await factorsR
        let rProf = await profileR
        let rFin = await financialsR
        let rFlow = await flowR
        let rHold = await holdersR
        let rNews = await newsR
        let rDisc = await disclosuresR
        guard stockDetailSymbol == symbol else { return }
        if stockDetail == nil { stockDetail = Self.emptyStockDetail() }
        if let v = rFund.value { stockDetail?.fundamentals = v.rows; detailSectionErrors["fundamentals"] = nil } else { detailSectionErrors["fundamentals"] = rFund.message }
        if let v = rFac.value { factors = v["factors"]?.objectValue ?? [:]; detailSectionErrors["factors"] = nil } else { detailSectionErrors["factors"] = rFac.message }
        if let v = rProf.value { stockDetail?.profile = v; detailSectionErrors["profile"] = nil } else { detailSectionErrors["profile"] = rProf.message }
        if let v = rFin.value { stockDetail?.financials = v.items; detailSectionErrors["financials"] = nil } else { detailSectionErrors["financials"] = rFin.message }
        if let v = rFlow.value { stockDetail?.flow = v.items; detailSectionErrors["flow"] = nil } else { detailSectionErrors["flow"] = rFlow.message }
        if let v = rHold.value { stockDetail?.holders = v; detailSectionErrors["holders"] = nil } else { detailSectionErrors["holders"] = rHold.message }
        if let v = rNews.value { stockDetail?.news = v.items; detailSectionErrors["news"] = nil } else { detailSectionErrors["news"] = rNews.message }
        if let v = rDisc.value { stockDetail?.disclosures = v.items; disclosureFinancials = v.financials; detailSectionErrors["disclosures"] = nil } else { detailSectionErrors["disclosures"] = rDisc.message }
        await enrichStockDetailQuote(symbol: symbol)
        loading = false
    }

    func loadStockSection(_ section: String, symbol: String, account: String, reportDate: String? = nil) async {
        if stockDetail == nil { stockDetail = Self.emptyStockDetail() }
        switch section {
        case "profile":
            do {
                let profile: CompanyProfileDTO = try await apiProvider().requestCodable("/api/market/company/profile?symbol=\(symbol)", account: account)
                stockDetail?.profile = profile
                detailSectionErrors["profile"] = nil
            } catch { detailSectionErrors["profile"] = (error as? APIError)?.message ?? error.localizedDescription }
        case "fundamentals":
            do {
                let fundamentals: FundamentalsDTO = try await apiProvider().requestCodable("/api/market/fundamentals/\(symbol)", account: account)
                stockDetail?.fundamentals = fundamentals.rows
                detailSectionErrors["fundamentals"] = nil
            } catch { detailSectionErrors["fundamentals"] = (error as? APIError)?.message ?? error.localizedDescription }
        case "financials":
            do {
                let financials: FinancialsDTO = try await apiProvider().requestCodable("/api/market/company/financials?symbol=\(symbol)", account: account)
                stockDetail?.financials = financials.items
                detailSectionErrors["financials"] = nil
            } catch { detailSectionErrors["financials"] = (error as? APIError)?.message ?? error.localizedDescription }
        case "flow":
            do {
                let flow: FlowDTO = try await apiProvider().requestCodable("/api/market/company/flow?symbol=\(symbol)", account: account)
                stockDetail?.flow = flow.items
                detailSectionErrors["flow"] = nil
            } catch { detailSectionErrors["flow"] = (error as? APIError)?.message ?? error.localizedDescription }
        case "holders":
            do {
                let holders: HolderCountsDTO = try await apiProvider().requestCodable("/api/market/company/holders?symbol=\(symbol)", account: account)
                stockDetail?.holders = holders
                detailSectionErrors["holders"] = nil
            } catch { detailSectionErrors["holders"] = (error as? APIError)?.message ?? error.localizedDescription }
        case "news":
            do {
                let news: NewsDTO = try await apiProvider().requestCodable("/api/market/company/news?symbol=\(symbol)", account: account)
                stockDetail?.news = news.items
                detailSectionErrors["news"] = nil
            } catch { detailSectionErrors["news"] = (error as? APIError)?.message ?? error.localizedDescription }
        case "disclosures":
            do {
                let dto: DisclosuresDTO = try await apiProvider().requestCodable("/api/market/disclosures?symbol=\(symbol)", account: account)
                stockDetail?.disclosures = dto.items
                disclosureFinancials = dto.financials
                detailSectionErrors["disclosures"] = nil
            } catch { detailSectionErrors["disclosures"] = (error as? APIError)?.message ?? error.localizedDescription }
        case "reports":
            await loadIntelReports(symbol: symbol)
        case "dividends":
            await loadIntelDividends(symbol: symbol)
        case "business":
            await loadIntelBusiness(symbol: symbol, reportDate: reportDate)
        default:
            break
        }
    }

    func loadIntraday(symbol: String, period: String, silent: Bool = false) async {
        if !silent { intradayLoading = true }
        do {
            let dto: IntradaySeriesDTO = try await apiProvider().requestCodable("/api/market/series?symbol=\(symbol)&period=\(period)&adjustment=raw")
            intradayPoints = IntradayParsing.parseIntradayPoints(from: dto.rows)
            intradayPrevClose = dto.previousClose?.double
            intradaySource = dto.source
            intradayError = nil
        } catch {
            let message = (error as? APIError)?.message ?? error.localizedDescription
            if !silent || intradayPoints.isEmpty { intradayError = message }
        }
        if !silent { intradayLoading = false }
    }

    func loadIntelReports(symbol: String) async {
        intelReportsLoading = true; intelReportsError = nil
        do {
            let dto: IntelReportsDTO = try await apiProvider().requestCodable("/api/market/company-intel/reports?symbol=\(symbol)")
            intelReports = dto.items
        } catch {
            intelReportsError = (error as? APIError)?.message ?? error.localizedDescription
        }
        intelReportsLoading = false
    }

    func loadIntelDividends(symbol: String) async {
        intelDividendsLoading = true; intelDividendsError = nil
        do {
            let dto: IntelDividendsDTO = try await apiProvider().requestCodable("/api/market/company-intel/dividends?symbol=\(symbol)")
            intelDividends = dto.items
        } catch {
            intelDividendsError = (error as? APIError)?.message ?? error.localizedDescription
        }
        intelDividendsLoading = false
    }

    func loadIntelBusiness(symbol: String, reportDate: String? = nil) async {
        intelBusinessLoading = true; intelBusinessError = nil
        do {
            var path = "/api/market/company-intel/business?symbol=\(symbol)"
            if let reportDate { path += "&report_date=\(reportDate)" }
            let dto: IntelBusinessDTO = try await apiProvider().requestCodable(path)
            intelBusiness = dto.items
            intelBusinessDates = dto.reportDates
            intelBusinessSelectedDate = dto.selectedDate
        } catch {
            intelBusinessError = (error as? APIError)?.message ?? error.localizedDescription
        }
        intelBusinessLoading = false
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
        assetDetailError = nil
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
    var notice: String? = nil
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
    var financials: [DisclosureItemDTO] = []

    enum CodingKeys: String, CodingKey {
        case items, financials
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decode([DisclosureItemDTO].self, forKey: .items)
        financials = (try? container.decode([DisclosureItemDTO].self, forKey: .financials)) ?? []
    }
}

struct IntelReportItemDTO: Codable, Identifiable {
    let title: String
    let org: String?
    let rating: String?
    let date: String?
    let researchers: String?
    let epsThisYear: FlexibleDouble?
    let epsNextYear: FlexibleDouble?
    let targetPriceLow: FlexibleDouble?
    let targetPriceHigh: FlexibleDouble?
    let url: String?

    var id: String { "\(date ?? "")-\(title)" }

    enum CodingKeys: String, CodingKey {
        case title, org, rating, date, researchers, url
        case epsThisYear = "eps_this_year"
        case epsNextYear = "eps_next_year"
        case targetPriceLow = "target_price_low"
        case targetPriceHigh = "target_price_high"
    }
}

struct IntelReportsDTO: Codable {
    let items: [IntelReportItemDTO]
}

struct IntelDividendItemDTO: Codable, Identifiable {
    let date: String?
    let plan: String?
    let progress: String?
    let recordDate: String?
    let exDate: String?
    let cashPer10: FlexibleDouble?
    let bonusRatio: FlexibleDouble?
    let transferRatio: FlexibleDouble?
    let totalTransferRatio: FlexibleDouble?

    var id: String { "\(date ?? "")-\(plan ?? "")" }

    enum CodingKeys: String, CodingKey {
        case date, plan, progress
        case recordDate = "record_date"
        case exDate = "ex_date"
        case cashPer10 = "cash_per_10"
        case bonusRatio = "bonus_ratio"
        case transferRatio = "transfer_ratio"
        case totalTransferRatio = "total_transfer_ratio"
    }
}

struct IntelDividendsDTO: Codable {
    let items: [IntelDividendItemDTO]
}

struct IntelBusinessItemDTO: Codable, Identifiable {
    let reportDate: String?
    let categoryType: String?
    let categoryLabel: String?
    let item: String?
    let income: FlexibleDouble?
    let incomeRatioPct: FlexibleDouble?
    let cost: FlexibleDouble?
    let grossMarginPct: FlexibleDouble?

    var id: String { "\(reportDate ?? "")-\(categoryLabel ?? "")-\(item ?? "")" }

    enum CodingKeys: String, CodingKey {
        case item, income, cost
        case reportDate = "report_date"
        case categoryType = "category_type"
        case categoryLabel = "category_label"
        case incomeRatioPct = "income_ratio_pct"
        case grossMarginPct = "gross_margin_pct"
    }
}

struct IntelBusinessDTO: Codable {
    let items: [IntelBusinessItemDTO]
    let reportDates: [String]
    let selectedDate: String?

    enum CodingKeys: String, CodingKey {
        case items
        case reportDates = "report_dates"
        case selectedDate = "selected_date"
    }
}

struct IntradaySeriesDTO: Codable {
    let previousClose: FlexibleDouble?
    let source: String?
    let rows: [JSONValue]

    enum CodingKeys: String, CodingKey {
        case rows, source
        case previousClose = "previous_close"
    }
}
