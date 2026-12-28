import SwiftUI
import Charts

struct QuoteValue: View {
    let symbol: String
    @ObservedObject var model: AppModel
    var body: some View {
        let quote = model.quotes[symbol]
        return VStack(alignment: .trailing, spacing: FWSpacing.xs) {
            Text(quote?.price.map { String(format: "%.2f %@", $0, quote?.currency ?? "") } ?? "—")
                .fwText(.cardTitle).monospacedDigit()
            Text(Money.percent(quote?.changePct))
                .fwText(.label)
                .foregroundStyle(FWColors.change(quote?.changePct))
            if let volume = quote?.volume, volume > 0 {
                Text("量 \(Quantity.format(volume))")
                    .fwText(.caption).foregroundStyle(FWColors.quiet).monospacedDigit()
            }
        }
    }
}

struct WalletSummary: View {
    let overview: PaperOverviewDTO
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            ForEach(overview.wallets) { wallet in
                HStack {
                    Text(wallet.currency)
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("可用").fwText(.detail).foregroundStyle(FWColors.quiet)
                        Text(Money.format(wallet.cash.value ?? 0, currency: wallet.currency))
                    }
                }
            }
            HStack {
                MetricView(label: "浮动盈亏", value: overview.unrealized?.value.map { Money.format($0) } ?? "—")
                MetricView(label: "已实现盈亏", value: overview.realized?.value.map { Money.format($0) } ?? "—")
            }
        }
    }
}

enum PoolMetric: String, CaseIterable, Identifiable {
    case name, symbol
    case price, changePct, amplitude, volume, turnoverAmount, turnoverPct, relativeVolume
    case pe, pb, marketCap, floatCap, fromOpen

    var id: String { rawValue }
    var label: String {
        switch self {
        case .name: return "证券名称"
        case .symbol: return "代码"
        case .price: return "最新价"
        case .changePct: return "涨跌幅"
        case .amplitude: return "振幅"
        case .volume: return "成交量"
        case .turnoverAmount: return "成交额"
        case .turnoverPct: return "换手率"
        case .relativeVolume: return "量比"
        case .pe: return "市盈率"
        case .pb: return "市净率"
        case .marketCap: return "总市值"
        case .floatCap: return "流通市值"
        case .fromOpen: return "较开盘涨跌"
        }
    }
    var unit: String? {
        switch self {
        case .marketCap, .floatCap: return "亿"
        case .turnoverAmount: return "万"
        case .volume: return "股"
        case .changePct, .amplitude, .turnoverPct, .fromOpen: return "%"
        case .relativeVolume: return "倍"
        default: return nil
        }
    }
    var factor: Double {
        switch self {
        case .marketCap, .floatCap: return 1e8
        case .turnoverAmount: return 1e4
        default: return 1
        }
    }
    var isRangeable: Bool { self != .name && self != .symbol }

    static var tableColumns: [PoolMetric] { [.price, .changePct, .volume, .turnoverAmount, .pe, .pb] }
}

struct PoolRange: Equatable {
    var min: String = ""
    var max: String = ""
}

enum PoolPreset: String, CaseIterable, Identifiable {
    case activity, valuation, range
    var id: String { rawValue }
    var title: String {
        switch self {
        case .activity: return "活跃股"
        case .valuation: return "低估值"
        case .range: return "低振幅"
        }
    }
    var icon: String {
        switch self {
        case .activity: return "flame"
        case .valuation: return "chart.bar"
        case .range: return "waveform"
        }
    }
}

struct PoolRow: Identifiable {
    let stock: CatalogSecurityDTO
    let watched: Bool
    var id: String { stock.symbol }
}

struct PoolFilters {
    var market: Market?
    var anchor: String?
    var query = ""
    var concept = ""
    var exchange = ""
    var offset = 0
    var sortMetric: PoolMetric = .changePct
    var ascending = false
    var ranges: [PoolMetric: PoolRange] = [:]
    var watchedOnly = false
    var showFilters = false
}

struct StockPoolView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var marketStore: MarketStore

    private let rangeMetrics = PoolMetric.allCases.filter(\.isRangeable)

    var stocks: [CatalogSecurityDTO] { marketStore.stockPool }
    var total: Int { marketStore.stockPoolTotal }
    var loading: Bool { marketStore.loading }
    var error: String? { marketStore.error }

    var rows: [PoolRow] {
        let watchSet = Set(model.account.stocks.map(\.symbol))
        return stocks.map { PoolRow(stock: $0, watched: watchSet.contains($0.symbol)) }
    }

    var filteredRows: [PoolRow] {
        let result = rows.filter { row in
            if marketStore.pool.watchedOnly, !row.watched { return false }
            let term = marketStore.pool.query.trimmingCharacters(in: .whitespaces).lowercased()
            if !term.isEmpty {
                let match = row.stock.symbol.lowercased().contains(term)
                    || row.stock.name.lowercased().contains(term)
                    || displayTicker(row.stock.symbol).lowercased().contains(term)
                if !match { return false }
            }
            for metric in rangeMetrics {
                guard let range = marketStore.pool.ranges[metric], let current = metricValue(metric, for: row.stock), current.isFinite else {
                    if marketStore.pool.ranges[metric] != nil, (marketStore.pool.ranges[metric]?.min.isEmpty == false || marketStore.pool.ranges[metric]?.max.isEmpty == false) { return false }
                    continue
                }
                let minText = range.min
                if !minText.isEmpty, let minValue = Double(minText), current < minValue * metric.factor { return false }
                let maxText = range.max
                if !maxText.isEmpty, let maxValue = Double(maxText), current > maxValue * metric.factor { return false }
            }
            return true
        }
        return sortedTableRows(result, sortKey: marketStore.pool.sortMetric.rawValue, ascending: marketStore.pool.ascending) { row in
            switch marketStore.pool.sortMetric {
            case .name: return .text(row.stock.name)
            case .symbol: return .text(row.stock.symbol)
            default: return .numeric(metricValue(marketStore.pool.sortMetric, for: row.stock))
            }
        }
    }

    var activeFilterCount: Int {
        var count = 0
        if !marketStore.pool.query.isEmpty { count += 1 }
        if !marketStore.pool.concept.isEmpty { count += 1 }
        if !marketStore.pool.exchange.isEmpty { count += 1 }
        if marketStore.pool.watchedOnly { count += 1 }
        for metric in rangeMetrics {
            if let range = marketStore.pool.ranges[metric], (!range.min.isEmpty || !range.max.isEmpty) { count += 1 }
        }
        return count
    }

    var body: some View {
        FWPage(
            title: "股票池",
            subtitle: "目录 \(min(marketStore.pool.offset + 1, total))–\(min(marketStore.pool.offset + stocks.count, total)) / \(total) · 匹配 \(filteredRows.count) 只",
            scrolls: false,
            trailing: {
                HStack(spacing: FWSpacing.sm) {
                    fwInput("代码或名称", text: $marketStore.pool.query)
                        .textFieldStyle(FWTextFieldStyle())
                        .frame(width: 150)
                        .onSubmit { Task { await load(reset: true) } }
                    fwInput("概念", text: $marketStore.pool.concept)
                        .textFieldStyle(FWTextFieldStyle())
                        .frame(width: 110)
                        .onSubmit { Task { await load(reset: true) } }
                    Button("筛选") { Task { await load(reset: true) } }
                        .buttonStyle(.fwPrimary)
                    Button("重置") { resetFilters() }.buttonStyle(.fwSecondary)
                }
            },
            bar: {
                FWSegmentedControl(
                    options: Market.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                    selection: Binding(get: { model.market }, set: { model.changeMarket($0) })
                )
                .frame(maxWidth: 440, alignment: .leading)
            },
            content: {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                filterPanel
                resultsTable
                paginationBar
            }
        )
        .task(id: model.market) {
            if marketStore.pool.market != model.market {
                marketStore.pool = PoolFilters(market:model.market)
            }
            await load()
        }
    }

    var filterPanel: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                HStack(spacing: FWSpacing.md) {
                    HStack(spacing: FWSpacing.sm) {
                        Text("排序").fwText(.label).foregroundStyle(FWColors.muted).fixedSize()
                        FWDropdown(
                            selection: $marketStore.pool.sortMetric,
                            options: PoolMetric.allCases.map { FWDropdownOption(value: $0, label: $0.label) },
                            minWidth: 130
                        )
                        .accessibilityLabel("排序指标")
                        FWDropdown(
                            selection: $marketStore.pool.ascending,
                            options: [FWDropdownOption(value: false, label: "降序"), FWDropdownOption(value: true, label: "升序")],
                            minWidth: 90
                        )
                        .accessibilityLabel("排序方向")
                    }
                    if model.market == .CN {
                        FWDropdown(
                            selection: $marketStore.pool.exchange,
                            options: [
                                FWDropdownOption(value: "", label: "全部"),
                                FWDropdownOption(value: "sh", label: "上交所"),
                                FWDropdownOption(value: "sz", label: "深交所"),
                                FWDropdownOption(value: "bj", label: "北交所"),
                            ],
                            minWidth: 110
                        )
                        .accessibilityLabel("交易所")
                        .onChange(of: marketStore.pool.exchange) { _, _ in Task { await load(reset: true) } }
                    }
                    Spacer(minLength: 0)
                    Toggle("仅看自选", isOn: $marketStore.pool.watchedOnly).fixedSize()
                    Button(marketStore.pool.showFilters ? "收起筛选" : "高级筛选") { marketStore.pool.showFilters.toggle() }
                        .buttonStyle(.fwSecondary)
                }
                if marketStore.pool.showFilters {
                    Divider().opacity(0.5)
                    HStack(spacing: FWSpacing.sm) {
                        Text("预设").fwText(.label).foregroundStyle(FWColors.muted)
                        ForEach(PoolPreset.allCases) { preset in
                            Button(action: { apply(preset) }) {
                                Label(preset.title, systemImage: preset.icon)
                            }
                            .buttonStyle(.fwSecondary)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                        ForEach(rangeMetrics) { metric in
                            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                Text(metric.label + (metric.unit.map { "（\($0)）" } ?? "")).fwText(.label).foregroundStyle(FWColors.muted)
                                HStack(spacing: FWSpacing.xs) {
                                    fwInput("下限", text: Binding(get: { marketStore.pool.ranges[metric]?.min ?? "" }, set: { update(metric, min: $0) }))
                                        .textFieldStyle(FWTextFieldStyle())
                                    Text("–").foregroundStyle(FWColors.quiet)
                                    fwInput("上限", text: Binding(get: { marketStore.pool.ranges[metric]?.max ?? "" }, set: { update(metric, max: $0) }))
                                        .textFieldStyle(FWTextFieldStyle())
                                }
                            }
                        }
                    }
                }
                if activeFilterCount > 0 {
                    HStack(alignment: .top, spacing: FWSpacing.sm) {
                        Text("已启用 \(activeFilterCount) 项筛选").fwText(.caption).foregroundStyle(FWColors.quiet).padding(.top, 4)
                        FWFlowLayout(spacing: FWSpacing.sm) {
                            ForEach(activeLabels, id: \.self) { label in
                                Badge(text: label)
                            }
                        }
                    }
                }
            }
        }
    }

    var resultsTable: some View {
        FWDataTable<PoolRow>(
            columns: poolColumns,
            rows: filteredRows,
            emptyText: stocks.isEmpty ? "没有符合条件的数据" : "没有符合条件的股票",
            loading: loading,
            expandsVertically: true,
            onRowTap: { row in model.detailSymbol = row.stock.symbol },
            externalSort: (marketStore.pool.sortMetric.rawValue, marketStore.pool.ascending),
            onSortChange: { key, nextAscending in
                if let key, let metric = PoolMetric(rawValue: key) {
                    marketStore.pool.sortMetric = metric
                    marketStore.pool.ascending = nextAscending
                } else {
                    // 表头第三态恢复默认顺序时，外部状态回落到初始的涨跌幅降序
                    marketStore.pool.sortMetric = .changePct
                    marketStore.pool.ascending = false
                }
            },
            scrollAnchor: $marketStore.pool.anchor
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    var poolColumns: [FWTableColumn<PoolRow>] {
        [.entity("name", "证券", width: .fixed(160), sortType: .text, sortValue: { .text($0.stock.name) }, { $0.stock.name }, { $0.stock.symbol })]
            + PoolMetric.tableColumns.map { metric in
                if metric == .changePct {
                    return .signed(metric.rawValue, metric.label, width: .flex(min: 88), sortType: .number,
                                   { format(metric, for: $0.stock) }, sign: { metricValue(metric, for: $0.stock) })
                }
                return .number(metric.rawValue, metric.label, width: .flex(min: 88), sortType: .number,
                               { format(metric, for: $0.stock) })
            }
            + [FWTableColumn(id: "actions", title: "操作", width: .fixed(196), alignment: .trailing) { row in
                AnyView(HStack(spacing: FWSpacing.sm) {
                    DecisionCapture(symbol: row.stock.symbol, origin: row.stock.sector.isEmpty ? "股票池" : "股票池 · " + row.stock.sector,
                                    item: .market(displayedQuote(row.stock)), title: "建档")
                        .disabled(MarketSymbol.isIndex(row.stock.symbol))
                    Button("研究") { model.detailSymbol = row.stock.symbol }.buttonStyle(.fwSecondary)
                    if row.watched {
                        Button("移除") { Task { await model.removeWatch(symbol: row.stock.symbol) } }
                            .buttonStyle(.fwSecondary)
                    } else {
                        Button("自选") { Task { await add(row.stock) } }
                            .buttonStyle(.fwSecondary)
                    }
                }.controlSize(.small))
            }]
    }

    var paginationBar: some View {
        HStack {
            Button("上一页") { Task { await previous() } }.buttonStyle(.fwSecondary).disabled(marketStore.pool.offset == 0 || loading)
            Spacer()
            Text("每页最多 \(MarketStore.stockPoolPageSize) 只").fwText(.caption).foregroundStyle(FWColors.quiet)
            Spacer()
            Button("下一页") { Task { await next() } }.buttonStyle(.fwSecondary).disabled(marketStore.pool.offset + stocks.count >= total || loading)
        }
    }

    var activeLabels: [String] {
        var labels: [String] = []
        if !marketStore.pool.query.isEmpty { labels.append("搜索 · \(marketStore.pool.query)") }
        if !marketStore.pool.concept.isEmpty { labels.append("概念 · \(marketStore.pool.concept)") }
        if !marketStore.pool.exchange.isEmpty { labels.append("交易所 · \(marketStore.pool.exchange)") }
        if marketStore.pool.watchedOnly { labels.append("仅看自选") }
        for metric in rangeMetrics {
            guard let range = marketStore.pool.ranges[metric], !range.min.isEmpty || !range.max.isEmpty else { continue }
            let unit = metric.unit ?? ""
            let bounds: String
            if !range.min.isEmpty, !range.max.isEmpty {
                bounds = "\(range.min)–\(range.max)"
            } else if !range.min.isEmpty {
                bounds = "≥ \(range.min)"
            } else {
                bounds = "≤ \(range.max)"
            }
            labels.append("\(metric.label) \(bounds)\(unit)")
        }
        return labels
    }

    func update(_ metric: PoolMetric, min value: String) {
        var range = marketStore.pool.ranges[metric] ?? PoolRange()
        range.min = value
        marketStore.pool.ranges[metric] = range
    }

    func update(_ metric: PoolMetric, max value: String) {
        var range = marketStore.pool.ranges[metric] ?? PoolRange()
        range.max = value
        marketStore.pool.ranges[metric] = range
    }

    func resetFilters() {
        marketStore.pool = PoolFilters(market:model.market)
        Task { await load() }
    }

    func apply(_ preset: PoolPreset) {
        var filters = marketStore.pool
        switch preset {
        case .activity:
            filters.ranges = [.changePct:PoolRange(min:"1"),.relativeVolume:PoolRange(min:"1.5")]
            filters.sortMetric = .relativeVolume
            filters.ascending = false
        case .valuation:
            filters.ranges = [.pe:PoolRange(min:"0.01",max:"15"),.pb:PoolRange(min:"0.01",max:"2")]
            filters.sortMetric = .pe
            filters.ascending = true
        case .range:
            filters.ranges = [.amplitude:PoolRange(max:"3")]
            filters.sortMetric = .amplitude
            filters.ascending = true
        }
        marketStore.pool = filters
    }

    func load(reset: Bool = false) async {
        if reset {
            marketStore.pool.offset = 0
            marketStore.pool.anchor = nil
        }
        let filters = marketStore.pool
        await marketStore.loadStockPool(market:model.market, account:model.activeAccountID, query:filters.query,
                                        concept:filters.concept, exchange:filters.exchange, offset:filters.offset)
    }

    func previous() async {
        marketStore.pool.offset = max(0, marketStore.pool.offset - MarketStore.stockPoolPageSize)
        await load()
    }

    func next() async {
        marketStore.pool.offset += MarketStore.stockPoolPageSize
        await load()
    }

    func add(_ stock: CatalogSecurityDTO) async {
        await model.addWatch(symbol: stock.symbol, name: stock.name, sector: stock.sector)
    }

    func displayTicker(_ symbol: String) -> String {
        symbol.replacingOccurrences(of: "sh", with: "").replacingOccurrences(of: "sz", with: "").replacingOccurrences(of: "bj", with: "")
    }

    private func displayedQuote(_ stock: CatalogSecurityDTO) -> Quote? {
        let live = model.quotes[stock.symbol] ?? marketStore.stockPoolQuotes[stock.symbol]
        return live?.price == nil ? stock.quote ?? live : live
    }

    func metricValue(_ metric: PoolMetric, for stock: CatalogSecurityDTO) -> Double? {
        let live = model.quotes[stock.symbol] ?? marketStore.stockPoolQuotes[stock.symbol]
        let catalog = stock.quote
        switch metric {
        case .name, .symbol: return nil
        case .price: return displayedQuote(stock)?.price
        case .changePct: return live?.changePct ?? catalog?.changePct
        case .amplitude:
            if let amp = live?.amplitudePct ?? catalog?.amplitudePct { return amp }
            guard let high = live?.high ?? catalog?.high, let low = live?.low ?? catalog?.low,
                  let prev = live?.previousClose ?? catalog?.previousClose, prev > 0 else { return nil }
            return 100 * (high - low) / prev
        case .volume: return live?.volume ?? catalog?.volume
        case .turnoverAmount: return live?.turnoverAmount ?? catalog?.turnoverAmount
        case .turnoverPct: return live?.turnoverPct ?? catalog?.turnoverPct
        case .relativeVolume: return live?.relativeVolume ?? catalog?.relativeVolume
        case .pe: return live?.pe ?? catalog?.pe
        case .pb: return live?.pb ?? catalog?.pb
        case .marketCap: return live?.marketCap ?? catalog?.marketCap
        case .floatCap: return live?.floatCap ?? catalog?.floatCap
        case .fromOpen:
            guard let price = live?.price ?? catalog?.price, let open = live?.open ?? catalog?.open, open > 0 else { return nil }
            return 100 * (price - open) / open
        }
    }

    func format(_ metric: PoolMetric, for stock: CatalogSecurityDTO) -> String {
        guard let value = metricValue(metric, for: stock), value.isFinite else { return "—" }
        switch metric {
        case .name, .symbol: return ""
        case .price: return String(format: "%.2f", value)
        case .changePct, .amplitude, .turnoverPct, .fromOpen: return Money.percent(value)
        case .volume, .turnoverAmount, .marketCap, .floatCap: return Quantity.format(value)
        case .relativeVolume, .pe, .pb: return String(format: "%.2f", value)
        }
    }


}

private enum StockDetailTab: String, CaseIterable, Identifiable {
    case trend, funds, news, finance, holders, profile, annotations
    var id: String { rawValue }
    var title: String {
        switch self {
        case .trend: "走势"
        case .funds: "资金"
        case .news: "资讯"
        case .finance: "财务"
        case .holders: "股东"
        case .profile: "资料"
        case .annotations: "标注"
        }
    }
}

private enum NewsSubTab: String, CaseIterable, Identifiable {
    case news, disclosures, reports
    var id: String { rawValue }
    var title: String {
        switch self {
        case .news: "新闻"
        case .disclosures: "公告"
        case .reports: "研报"
        }
    }
}

private func isMainlandSymbol(_ symbol: String) -> Bool {
    symbol.range(of: #"^(sh|sz|bj)\d{6}$"#, options: .regularExpression) != nil
}

struct StockDetailView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var marketStore: MarketStore
    let symbol: String
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var tab: StockDetailTab = .trend
    @State private var newsSubTab: NewsSubTab = .news
    @State private var period = "line"
    @State private var adjustment = "qfq"
    @State private var priceStudy: PriceStudy = .ma
    @State private var lowerStudy: LowerStudy = .macd
    @State private var bars: [Bar] = []
    @State private var loadedChart: JSONValue?
    @State private var loadingBars = false
    @State private var annotations: [ChartAnnotation] = []
    @State private var factorError: String?
    @State private var error: String?

    var detail: StockDetailDTO? { marketStore.stockDetail }
    var stockQuote: Quote? { model.quotes[symbol] ?? marketStore.stockDetailQuotes[symbol] }

    var body: some View {
        FWPage(
            title: stockQuote?.name ?? symbol,
            subtitle: "\(symbol) · 个股详情",
            trailing: {
                HStack(spacing: FWSpacing.lg) {
                    QuoteValue(symbol: symbol, model: model)
                    DecisionCapture(symbol: symbol, origin: "个股详情", item: .market(stockQuote))
                        .disabled(MarketSymbol.isIndex(symbol))
                    Button {
                        if let onClose { onClose() } else { dismiss() }
                    } label: {
                        HStack(spacing: FWSpacing.xs) {
                            FWIcon("lucide-chevron-down", size: 12).rotationEffect(.degrees(90))
                            Text("返回")
                        }
                    }
                    .buttonStyle(.fwSecondary)
                }
            },
            bar: {
                FWSegmentedControl(
                    options: StockDetailTab.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                    selection: $tab
                )
                .frame(maxWidth: 720, alignment: .leading)
            },
            content: {
                if let error { ErrorBanner(text: error) { Task { await reloadChart() } } }
                switch tab {
                case .trend: trendTab
                case .funds: fundsTab
                case .news: newsTab
                case .finance: financeTab
                case .holders: holdersTab
                case .profile: profileTab
                case .annotations: annotationsTab
                }
            }
        )
        .task(id: symbol) {
            model.focus(on: symbol)
            await marketStore.loadStockDetail(symbol: symbol, account: model.activeAccountID)
            if isMainlandSymbol(symbol) {
                async let reportsTask: Void = marketStore.loadIntelReports(symbol: symbol)
                async let dividendsTask: Void = marketStore.loadIntelDividends(symbol: symbol)
                async let businessTask: Void = marketStore.loadIntelBusiness(symbol: symbol)
                _ = await (reportsTask, dividendsTask, businessTask)
            }
            await refreshAnnotationsFromServer()
        }
        .task(id: "\(symbol)-\(tab.rawValue)-\(period)-\(adjustment)") {
            guard tab == .trend else { return }
            loadingBars = true
            error = nil
            if period == "day" || period == "week" || period == "month" {
                do {
                    try await fetchChart()
                } catch {
                    self.error = (error as? APIError)?.message ?? error.localizedDescription
                }
            }
            loadingBars = false
            if period == "line" || period == "line5" { await marketStore.loadIntraday(symbol: symbol, period: period) }
            if period == "line" {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(15)) } catch { break }
                    if Task.isCancelled { break }
                    await marketStore.loadIntraday(symbol: symbol, period: "line", silent: true)
                }
            }
        }
    }

    var periodTitle: String {
        switch period {
        case "line": "分时走势"
        case "line5": "五日走势"
        case "day": "日K线"
        case "week": "周K线"
        default: "月K线"
        }
    }

    var trendTab: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                    HStack(spacing: FWSpacing.lg) {
                        Text("周期").fwText(.label).foregroundStyle(FWColors.muted)
                        FWSegmentedControl(
                            options: [
                                FWSegmentedOption(value: "line", label: "分时"),
                                FWSegmentedOption(value: "line5", label: "五日"),
                                FWSegmentedOption(value: "day", label: "日K"),
                                FWSegmentedOption(value: "week", label: "周K"),
                                FWSegmentedOption(value: "month", label: "月K")
                            ],
                            selection: $period
                        )
                        .frame(width: 340)
                        Spacer()
                        if ["day","week","month"].contains(period),let chart = loadedChart,let basis = chart["adjustment"]?.stringValue {
                            if let item = DecisionEvidence.chart(chart, symbol: symbol, period: period) {
                                DecisionCapture(symbol: symbol, origin: "个股图表", item: item, title: "引用 K 线")
                                    .disabled(loadingBars || basis != adjustment)
                            }
                            Button("带入研究") {
                                do {
                                    model.researchSnapshot = try ResearchSnapshot(chart:chart,symbol:symbol,period:period,basis:basis)
                                    model.assistantOpen = true
                                } catch { self.error = error.fireWatchMessage }
                            }
                            .buttonStyle(.fwSecondary)
                            .disabled(loadingBars || model.researchBusy || chart["stale"] == .bool(true) || chart["period"] != .text(period))
                        }
                    }
                    if period == "day" || period == "week" || period == "month" {
                        HStack(spacing: FWSpacing.lg) {
                            Text("复权").fwText(.label).foregroundStyle(FWColors.muted)
                            FWDropdown(
                                selection: $adjustment,
                                options: [FWDropdownOption(value: "qfq", label: "前复权"), FWDropdownOption(value: "raw", label: "不复权")],
                                minWidth: 100
                            )
                            Text("主图").fwText(.label).foregroundStyle(FWColors.muted)
                            FWSegmentedControl(
                                options: PriceStudy.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                                selection: $priceStudy
                            )
                            .frame(width: 300)
                            Text("副图").fwText(.label).foregroundStyle(FWColors.muted)
                            FWSegmentedControl(
                                options: LowerStudy.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                                selection: $lowerStudy
                            )
                            Spacer()
                        }
                    }
                }
            }
            HStack(alignment: .top, spacing: FWSpacing.lg) {
                FWSection {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        SectionHeader(title: periodTitle, subtitle: friendlySeriesSourceLabel(marketStore.intradaySource) ?? "")
                        if period == "line" || period == "line5" {
                            IntradayChart(
                                points: marketStore.intradayPoints,
                                prevClose: marketStore.intradayPrevClose,
                                loading: marketStore.intradayLoading,
                                error: marketStore.intradayError
                            ) { Task { await marketStore.loadIntraday(symbol: symbol, period: period) } }
                        } else if loadingBars {
                            LoadingBlock(rows: 6).frame(maxWidth: .infinity, minHeight: 360)
                        } else if bars.isEmpty {
                            Text("暂无行情数据。").foregroundStyle(FWColors.quiet).frame(maxWidth: .infinity, minHeight: 360)
                        } else {
                            let displayed = Array(bars.suffix(120))
                            CandlestickChart(bars: displayed, priceStudy: Indicators.priceStudy(bars: displayed, kind: priceStudy), lowerStudy: Indicators.lowerStudy(bars: displayed, kind: lowerStudy))
                                .frame(minHeight: 360)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    FWSection {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "五档盘口")
                            if model.market.indices.contains(symbol) {
                                Text("指数不提供五档盘口").foregroundStyle(FWColors.quiet)
                            } else if let quote = stockQuote, !quote.bid.isEmpty || !quote.ask.isEmpty {
                                OrderBookView(bid: quote.bid, ask: quote.ask, mainland: isMainlandSymbol(symbol))
                            } else {
                                Text("暂无盘口数据").foregroundStyle(FWColors.quiet)
                            }
                        }
                    }
                    .frame(width: 300)
                    if let quote = stockQuote {
                        FWSection {
                            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                SectionHeader(title: "盘口指标")
                                MetricView(label: "昨收", value: quote.previousClose.map { String(format: "%.2f", $0) } ?? "—")
                                MetricView(label: "换手率", value: quote.turnoverPct.map { String(format: "%.2f%%", $0) } ?? "—")
                            }
                        }
                        .frame(width: 300)
                    }
                }
            }
            if let industry = detail?.profile?.industry, !industry.isEmpty {
                FWFlowLayout(spacing: FWSpacing.sm) {
                    Text(industry).fwText(.label).foregroundStyle(FWColors.accentText)
                        .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.xs)
                        .background(FWColors.accentDim, in: Capsule())
                }
            }
            quoteSummaryPanel
        }
    }

    var quoteSummaryPanel: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                SectionHeader(title: "行情与估值摘要", subtitle: stockQuote?.asOf ?? "")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 5), spacing: FWSpacing.sm) {
                    MetricView(label: "今开", value: stockQuote?.open.map { String(format: "%.2f", $0) } ?? "—")
                    MetricView(label: "昨收", value: stockQuote?.previousClose.map { String(format: "%.2f", $0) } ?? "—")
                    MetricView(label: "最高", value: stockQuote?.high.map { String(format: "%.2f", $0) } ?? "—")
                    MetricView(label: "最低", value: stockQuote?.low.map { String(format: "%.2f", $0) } ?? "—")
                    MetricView(label: "成交额", value: Quantity.format(stockQuote?.turnoverAmount))
                    MetricView(label: "换手率", value: stockQuote?.turnoverPct.map { String(format: "%.2f%%", $0) } ?? "—")
                    MetricView(label: "量比", value: stockQuote?.relativeVolume.map { String(format: "%.2f", $0) } ?? "—")
                    MetricView(label: "振幅", value: stockQuote?.amplitudePct.map { String(format: "%.2f%%", $0) } ?? "—")
                    MetricView(label: "市盈率", value: stockQuote?.pe.map { String(format: "%.2f", $0) } ?? "—")
                    MetricView(label: "市净率", value: stockQuote?.pb.map { String(format: "%.2f", $0) } ?? "—")
                    MetricView(label: "总市值", value: Quantity.format(stockQuote?.marketCap))
                    MetricView(label: "流通市值", value: Quantity.format(stockQuote?.floatCap))
                    MetricView(label: "涨停价", value: stockQuote?.limitUp.map { String(format: "%.2f", $0) } ?? "—")
                    MetricView(label: "跌停价", value: stockQuote?.limitDown.map { String(format: "%.2f", $0) } ?? "—")
                }
            }
        }
    }

    var fundsTab: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            if let error = marketStore.detailSectionErrors["flow"] {
                ErrorBanner(text: error) { Task { await marketStore.loadStockSection("flow", symbol: symbol, account: model.activeAccountID) } }
            }
            FlowSection(items: detail?.flow ?? [])
        }
    }

    var newsTab: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWSegmentedControl(
                options: NewsSubTab.allCases.filter { $0 != .reports || isMainlandSymbol(symbol) }.map { FWSegmentedOption(value: $0, label: $0.title) },
                selection: $newsSubTab
            )
            .frame(width: 240, alignment: .leading)
            switch newsSubTab {
            case .news:
                NewsListPanel(
                    items: detail?.news ?? [],
                    loading: false,
                    error: marketStore.detailSectionErrors["news"],
                    onRetry: { Task { await marketStore.loadStockSection("news", symbol: symbol, account: model.activeAccountID) } }
                )
            case .disclosures:
                DisclosuresPanel(
                    latest: detail?.disclosures ?? [],
                    periodic: marketStore.disclosureFinancials,
                    loading: false,
                    error: marketStore.detailSectionErrors["disclosures"],
                    onRetry: { Task { await marketStore.loadStockSection("disclosures", symbol: symbol, account: model.activeAccountID) } }
                )
            case .reports:
                if isMainlandSymbol(symbol) {
                    ReportsPanel(
                        items: marketStore.intelReports,
                        loading: marketStore.intelReportsLoading,
                        error: marketStore.intelReportsError,
                        onRetry: { Task { await marketStore.loadIntelReports(symbol: symbol) } }
                    )
                } else {
                    FWSection { Text("研报数据当前仅接入 A 股。").foregroundStyle(FWColors.quiet) }
                }
            }
        }
    }

    var financeTab: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            if let error = marketStore.detailSectionErrors["financials"] {
                ErrorBanner(text: error) { Task { await marketStore.loadStockSection("financials", symbol: symbol, account: model.activeAccountID) } }
            }
            FinancialsSection(items: detail?.financials ?? [])
            if isMainlandSymbol(symbol) {
                DividendsPanel(
                    items: marketStore.intelDividends,
                    loading: marketStore.intelDividendsLoading,
                    error: marketStore.intelDividendsError,
                    onRetry: { Task { await marketStore.loadIntelDividends(symbol: symbol) } }
                )
            } else {
                FWSection { Text("分红送配数据当前仅接入 A 股。").foregroundStyle(FWColors.quiet) }
            }
        }
    }

    var holdersTab: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            if let error = marketStore.detailSectionErrors["holders"] {
                ErrorBanner(text: error) { Task { await marketStore.loadStockSection("holders", symbol: symbol, account: model.activeAccountID) } }
            }
            HoldersSection(counts: detail?.holders.counts ?? [], history: detail?.holders.institutionalHistory ?? [], positions: detail?.holders.positions ?? [], floatPositions: detail?.holders.floatPositions ?? [], events: detail?.holders.events ?? [])
        }
    }

    var profileTab: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                if marketStore.loading { FWSection { LoadingBlock(rows: 6) } }
                if let error = marketStore.detailSectionErrors["profile"] {
                    ErrorBanner(text: error) { Task { await marketStore.loadStockSection("profile", symbol: symbol, account: model.activeAccountID) } }
                }
                FWSection {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "公司资料")
                        if let profile = detail?.profile {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                if let name = profile.name { Text(name).fwText(.cardTitle) }
                                if let english = profile.englishName { Text(english).fwText(.detail).foregroundStyle(FWColors.quiet) }
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 2), spacing: FWSpacing.md) {
                                    MetricView(label: "交易所", value: profile.exchange ?? "—")
                                    MetricView(label: "行业", value: profile.industry ?? "—")
                                    MetricView(label: "成立日期", value: profile.founded ?? "—")
                                    MetricView(label: "上市日期", value: profile.listed ?? "—")
                                    MetricView(label: "董事长", value: profile.chair ?? "—")
                                    MetricView(label: "员工人数", value: profile.employees?.value.map(String.init) ?? "—")
                                }
                                if let site = profile.site, let url = URL(string: site) {
                                    Link("官方网站", destination: url).fwText(.body)
                                }
                                if let address = profile.address {
                                    Text("总部地址").fwText(.label).foregroundStyle(FWColors.muted)
                                    Text(address).fwText(.body)
                                }
                                if let description = profile.description {
                                    Text("公司简介").fwText(.label).foregroundStyle(FWColors.muted)
                                    Text(description).fwText(.body).fixedSize(horizontal: false, vertical: true)
                                }
                                if let business = profile.business {
                                    Text("经营范围").fwText(.label).foregroundStyle(FWColors.muted)
                                    Text(business).fwText(.body).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        } else {
                            Text("该公司暂无资料。").foregroundStyle(FWColors.quiet)
                        }
                    }
                }
                if isMainlandSymbol(symbol) {
                    BusinessPanel(
                        items: marketStore.intelBusiness,
                        dates: marketStore.intelBusinessDates,
                        selectedDate: marketStore.intelBusinessSelectedDate,
                        loading: marketStore.intelBusinessLoading,
                        error: marketStore.intelBusinessError,
                        onRetry: { Task { await marketStore.loadIntelBusiness(symbol: symbol) } },
                        onSelectDate: { date in Task { await marketStore.loadIntelBusiness(symbol: symbol, reportDate: date) } }
                    )
                }
            }
    }

    var annotationsTab: some View {
        ChartAnnotationListView(account: model.activeAccountID, symbol: symbol, period: period, adjustment: adjustment)
    }

    private func fetchChart() async throws {
        let current = period, basis = adjustment
        loadedChart = nil
        let data = try await model.api.request("/api/market/series?symbol=\(symbol)&period=\(current)&adjustment=\(basis)")
        try Task.checkCancellation()
        guard current == period,basis == adjustment else { return }
        bars = data["rows"]?.arrayValue?.compactMap(Bar.init(value:)) ?? []
        loadedChart = data
    }

    func reloadChart() async {
        loadingBars = true
        error = nil
        if period == "day" || period == "week" || period == "month" {
            do {
                try await fetchChart()
            } catch {
                self.error = (error as? APIError)?.message ?? error.localizedDescription
            }
        }
        loadingBars = false
        await marketStore.loadIntraday(symbol: symbol, period: period)
    }

    private func refreshAnnotationsFromServer() async {
        let remote = await AnnotationStore.shared.pullAnnotations(account: model.activeAccountID, symbol: symbol, period: period, adjustment: adjustment)
        if !remote.isEmpty, remote != annotations {
            annotations = remote
        }
    }
}

struct StudyPoint: Identifiable {
    let time: String
    let value: Double
    var id: String { time }
}

private struct IndexedStudyValue: Identifiable {
    let id: Int
    let value: Double
}

private func indexedNonNilValues(_ values: [Double?], limit: Int) -> [IndexedStudyValue] {
    values.prefix(limit).enumerated().compactMap { idx, val in val.map { IndexedStudyValue(id: idx, value: $0) } }
}

struct CandlestickChart: View {
    let bars: [Bar]
    let priceStudy: [StudyLine]
    let lowerStudy: StudyResult

    var body: some View {
        let minPrice = bars.map(\.low).min() ?? 0
        let maxPrice = bars.map(\.high).max() ?? 0
        let padding = (maxPrice - minPrice) * 0.04
        let maxVolume = bars.map(\.volume).max() ?? 0
        let ticks = IntradayParsing.chartTickIndices(count: bars.count, desired: 6)

        VStack(spacing: FWSpacing.sm) {
            Chart {
                ForEach(bars.indices, id: \.self) { idx in
                    let bar = bars[idx]
                    let up = bar.close >= bar.open
                    let color = up ? FWColors.up : FWColors.down
                    RuleMark(x: .value("索引", idx), yStart: .value("最低", bar.low), yEnd: .value("最高", bar.high))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1))
                    RectangleMark(x: .value("索引", idx), yStart: .value("开盘", bar.open), yEnd: .value("收盘", bar.close), width: .fixed(5))
                        .foregroundStyle(color)
                }
                ForEach(priceStudy) { line in
                    ForEach(indexedNonNilValues(line.values, limit: bars.count)) { point in
                        LineMark(x: .value("索引", point.id), y: .value(line.label, point.value))
                            .foregroundStyle(by: .value("指标", line.label))
                            .lineStyle(StrokeStyle(lineWidth: 1.4))
                    }
                }
            }
            .chartYScale(domain: (minPrice - padding)...(maxPrice + padding))
            .chartXAxis {
                AxisMarks(values: ticks) { value in
                    AxisGridLine().foregroundStyle(FWColors.border.opacity(0.3))
                    AxisTick().foregroundStyle(FWColors.muted)
                    AxisValueLabel {
                        let idx = value.as(Int.self) ?? -1
                        if bars.indices.contains(idx) {
                            Text(shortBarDate(bars[idx].time)).fwText(.caption).foregroundStyle(FWColors.quiet)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(FWColors.border)
                    AxisValueLabel {
                        if let d = value.as(Double.self) {
                            Text(String(format: "%.2f", d)).fwText(.caption).foregroundStyle(FWColors.quiet)
                        }
                    }
                }
            }
            .chartForegroundStyleScale(range: [FWColors.chart, FWColors.benchmark, FWColors.series3, FWColors.series4])
            .chartLegend(position: .top, alignment: .leading)
            .frame(minHeight: 240)

            HStack(spacing: 0) {
                if lowerStudy.lines.isEmpty {
                    Chart {
                        ForEach(bars.indices, id: \.self) { idx in
                            let bar = bars[idx]
                            let up = bar.close >= bar.open
                            BarMark(x: .value("索引", idx), y: .value("成交量", bar.volume), width: .fixed(4))
                                .foregroundStyle(up ? FWColors.up.opacity(0.7) : FWColors.down.opacity(0.7))
                        }
                    }
                    .chartYScale(domain: 0...(max(maxVolume, 1) * 1.1))
                } else {
                    lowerChart
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 72)
        }
    }

    func shortBarDate(_ time: String) -> String {
        time.count >= 10 ? String(time.dropFirst(5).prefix(5)) : time
    }

    var lowerChart: some View {
        Chart {
            if let barsLine = lowerStudy.bars {
                ForEach(indexedNonNilValues(barsLine.values, limit: bars.count)) { point in
                    BarMark(x: .value("索引", point.id), y: .value(barsLine.label, point.value), width: .fixed(3))
                        .foregroundStyle(point.value >= 0 ? FWColors.up.opacity(0.8) : FWColors.down.opacity(0.8))
                }
            }
            ForEach(lowerStudy.lines) { line in
                ForEach(indexedNonNilValues(line.values, limit: bars.count)) { point in
                    LineMark(x: .value("索引", point.id), y: .value(line.label, point.value))
                        .foregroundStyle(by: .value("指标", line.label))
                        .lineStyle(StrokeStyle(lineWidth: 1.25))
                }
            }
            ForEach(lowerStudy.levels, id: \.self) { level in
                RuleMark(y: .value("水平", level))
                    .foregroundStyle(FWColors.lighterBorder)
                    .lineStyle(StrokeStyle(lineWidth: 0.5, dash: [4, 4]))
            }
        }
        .chartYScale(domain: lowerStudy.bounds ?? autoLowerDomain)
    }

    var autoLowerDomain: ClosedRange<Double> {
        let values = lowerStudy.lines.flatMap(\.values).compactMap { $0 }
        let min = values.min() ?? 0
        let max = values.max() ?? 1
        let padding = (max - min) * 0.1
        return (min - padding)...(max + padding)
    }
}

extension StudyLine {
    func points(bars: [Bar]) -> [StudyPoint] {
        zip(bars.map(\.time), values).compactMap { time, value in
            value.map { StudyPoint(time: time, value: $0) }
        }
    }
}

struct OrderBookView: View {
    let bid: [OrderBookLevel]
    let ask: [OrderBookLevel]
    let mainland: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            table
            ScrollView(.horizontal) { table }
        }
    }

    private var table: some View {
        Grid(alignment: .trailing, horizontalSpacing: FWSpacing.sm, verticalSpacing: 0) {
            GridRow(alignment: .firstTextBaseline) {
                Text("档位").frame(minHeight: 32).gridColumnAlignment(.center)
                Text("买价")
                Text("买量")
                Text("卖价")
                Text("卖量")
            }
            .fwText(.label).foregroundStyle(FWColors.muted)
            ForEach(0..<(mainland ? 5 : 1), id: \.self) { index in
                let buy = bid.indices.contains(index) ? bid[index] : nil
                let sell = ask.indices.contains(index) ? ask[index] : nil
                GridRow(alignment: .firstTextBaseline) {
                    Text("\(index + 1)").fwText(.caption).foregroundStyle(FWColors.quiet).frame(minHeight: 38)
                    Text(formatPrice(buy?.price)).foregroundStyle(FWColors.upText)
                    Text(Quantity.format(buy?.size))
                    Text(formatPrice(sell?.price)).foregroundStyle(FWColors.downText)
                    Text(Quantity.format(sell?.size))
                }
                .fwText(.body).monospacedDigit().foregroundStyle(FWColors.ink)
            }
        }
        .fixedSize(horizontal: true, vertical: true)
        .frame(maxWidth: .infinity)
    }

    private func formatPrice(_ price: Double?) -> String {
        guard let price, price.isFinite else { return "—" }
        return String(format: "%.2f", price)
    }
}
