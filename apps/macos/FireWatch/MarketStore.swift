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
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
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
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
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