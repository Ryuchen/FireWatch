import SwiftUI
import Charts

struct MarketOverviewView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var marketStore: MarketStore
    @State private var symbol = ""

    var body: some View {
        FWPage(
            title: "市场观测台",
            subtitle: "\(model.account.name) · \(model.account.stocks.count) 只本市场自选",
            trailing: {
                HStack(spacing: FWSpacing.sm) {
                    TextField("股票代码或名称", text: $symbol)
                        .textFieldStyle(GlassTextFieldStyle())
                        .frame(width: 200)
                        .onSubmit(openStock)
                    Button("查看", action: openStock).buttonStyle(FWPrimaryButtonStyle())
                }
            },
            bar: {
                FWSegmentedControl(
                    options: Market.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                    selection: Binding(get: { model.market }, set: { model.changeMarket($0) })
                )
                .frame(maxWidth: FWLayout.marketPickerWidth, alignment: .leading)
            },
            content: {
                if let loadError = marketStore.error { ErrorBanner(text: loadError) { Task { await load() } } }
                if marketStore.loading {
                    MarketOverviewSkeleton()
                } else {
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        SectionHeader(title: "主要指数", subtitle: model.connected ? "实时 / 快照" : "等待连接")
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 3), spacing: FWSpacing.md) {
                            ForEach(model.market.indices, id: \.self) { code in
                                IndexCard(code: code, quote: model.quotes[code])
                            }
                        }
                    }
                }
                HStack(alignment: .top, spacing: FWSpacing.lg) {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "我的自选", subtitle: "\(model.account.stocks.count) 只")
                            if model.account.stocks.isEmpty {
                                EmptyState(title: "还没有自选证券", detail: "到股票池搜索并加入自选。")
                            } else {
                                ForEach(model.account.stocks) { stock in
                                    Button {
                                        model.detailSymbol = stock.symbol
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                                                Text(stock.name).font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink)
                                                SymbolText(symbol: stock.symbol).font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                            }
                                            Spacer()
                                            QuoteValue(symbol: stock.symbol, model: model)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.vertical, FWSpacing.sm)
                                    Divider().overlay(FWColors.navLine)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(spacing: FWSpacing.lg) {
                        GlassPanel {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                SectionHeader(title: "我的持仓", subtitle: "模拟")
                                if let overview = marketStore.overview {
                                    WalletSummary(overview: overview)
                                } else {
                                    Text("尚未设置该币种的模拟资金").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                }
                            }
                        }
                        GlassPanel {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                SectionHeader(title: "最近研究")
                                if marketStore.recentBriefs.isEmpty {
                                    Text("当前市场暂无关联研究。").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                } else {
                                    ForEach(marketStore.recentBriefs.prefix(3)) { report in
                                        Button { model.selected = .briefs } label: {
                                            HStack {
                                                VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                                                    Text(report.kindLabel)
                                                        .font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink)
                                                    Text(report.sessionDay ?? "").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                                }
                                                Spacer()
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        GlassPanel {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                SectionHeader(title: "市场宽度", subtitle: "本市场指数与自选")
                                MarketBreadthView(model: model)
                            }
                        }
                        GlassPanel {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                SectionHeader(title: "板块观察")
                                if marketStore.sectors.isEmpty {
                                    Text("预置研究样本正在读取…").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                } else {
                                    LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.sm), GridItem(.flexible())], spacing: FWSpacing.sm) {
                                        ForEach(marketStore.sectors.prefix(8), id: \.self) { sector in
                                            Text(sector)
                                                .font(FWTypography.caption)
                                                .foregroundStyle(FWColors.muted)
                                                .lineLimit(1)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(.horizontal, FWSpacing.sm)
                                                .padding(.vertical, FWSpacing.sm)
                                                .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.pill))
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(width: FWLayout.rightColumnWidth, alignment: .topLeading)
                }
                }
            }
        )
        .task(id: model.activeAccountID) { await load() }
    }

    func openStock() {
        let value = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { model.detailSymbol = value }
    }

    func load() async {
        await marketStore.loadOverview(market: model.market, account: model.activeAccountID)
    }
}

struct MarketOverviewSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xl) {
            GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "主要指数"); LoadingBlock(rows: 2) } }
            HStack(alignment: .top, spacing: FWSpacing.xl) {
                GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "我的自选"); LoadingBlock(rows: 5) } }.frame(maxWidth: .infinity)
                VStack(spacing: FWSpacing.xl) {
                    GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "我的持仓"); LoadingBlock(rows: 2) } }
                    GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "最近研究"); LoadingBlock(rows: 2) } }
                    GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "市场宽度"); LoadingBlock(rows: 2) } }
                    GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "板块观察"); LoadingBlock(rows: 3) } }
                }
                .frame(width: FWLayout.rightColumnWidth)
            }
        }
    }
}

struct MarketBreadthView: View {
    @ObservedObject var model: AppModel

    var symbols: [String] { model.market.indices + model.account.stocks.map(\.symbol) }
    var aligned: [Quote] {
        symbols.compactMap { model.quotes[$0] }.filter { $0.changePct != nil }
    }
    var up: Int { aligned.filter { ($0.changePct ?? 0) > 0 }.count }
    var down: Int { aligned.filter { ($0.changePct ?? 0) < 0 }.count }
    var flat: Int { aligned.filter { ($0.changePct ?? 0) == 0 }.count }
    var average: Double {
        aligned.isEmpty ? 0 : aligned.reduce(0) { $0 + ($1.changePct ?? 0) } / Double(aligned.count)
    }

    var body: some View {
        if aligned.isEmpty {
            Text("等待行情连接…").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                HStack(spacing: FWSpacing.md) {
                    breadthPill(label: "上涨", count: up, tone: .green)
                    breadthPill(label: "下跌", count: down, tone: .red)
                    breadthPill(label: "平盘", count: flat, tone: .secondary)
                }
                HStack {
                    MetricView(label: "平均涨跌幅", value: Money.percent(average), tone: average >= 0 ? .green : .red)
                    Spacer()
                    Text("样本 \(aligned.count)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    func breadthPill(label: String, count: Int, tone: Color) -> some View {
        VStack(spacing: FWSpacing.xs) {
            Text("\(count)").font(FWTypography.metricValue).monospacedDigit().foregroundStyle(tone)
            Text(label).font(FWTypography.captionMedium).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, FWSpacing.sm)
        .background(tone.opacity(0.08), in: RoundedRectangle(cornerRadius: FWRadius.control))
    }
}

struct IndexCard: View {
    let code: String
    let quote: Quote?

    var rangeProgress: Double {
        guard let quote, let low = quote.low, let high = quote.high, let price = quote.price, high > low else { return 0.5 }
        return (price - low) / (high - low)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            HStack(alignment: .firstTextBaseline, spacing: FWSpacing.sm) {
                Text(quote?.name ?? code).font(FWTypography.bodySemibold).lineLimit(1)
                Spacer()
                SymbolText(symbol: code).font(FWTypography.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: FWSpacing.sm) {
                Text(quote?.price.map { String(format: "%.2f", $0) } ?? "—")
                    .font(FWTypography.metricValue)
                Spacer()
                Text(Money.percent(quote?.changePct))
                    .font(FWTypography.bodySemibold)
                    .foregroundStyle((quote?.changePct ?? 0) >= 0 ? FWColors.up : FWColors.down)
            }
            if let quote, let low = quote.low, let high = quote.high, high > low {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary).frame(height: 3)
                        Capsule().fill((quote.changePct ?? 0) >= 0 ? FWColors.up : FWColors.down)
                            .frame(width: max(3, width * rangeProgress), height: 3)
                    }
                }
                .frame(height: 3)
                HStack {
                    Text(String(format: "低 %.2f", low)).font(FWTypography.caption).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Text(String(format: "高 %.2f", high)).font(FWTypography.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            HStack(spacing: FWSpacing.sm) {
                if let volume = quote?.volume, volume > 0 {
                    Text("量 \(Quantity.format(volume))")
                        .font(FWTypography.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Text(quote?.stale == true ? "旧数据 · \(quote?.source ?? "来源待核对")" : quote?.asOf.isEmpty == false ? quote!.asOf : "等待报价")
                    .font(FWTypography.caption).foregroundStyle(quote?.stale == true ? .orange : .secondary).lineLimit(1)
            }
        }
        .glassInset()
    }
}

struct QuoteValue: View {
    let symbol: String
    @ObservedObject var model: AppModel
    var body: some View {
        let quote = model.quotes[symbol]
        return VStack(alignment: .trailing, spacing: FWSpacing.xs) {
            Text(quote?.price.map { String(format: "%.2f %@", $0, quote?.currency ?? "") } ?? "—")
                .font(FWTypography.bodySemibold).monospacedDigit()
            Text(Money.percent(quote?.changePct))
                .font(FWTypography.captionMedium)
                .foregroundStyle((quote?.changePct ?? 0) >= 0 ? FWColors.up : FWColors.down)
            if let volume = quote?.volume, volume > 0 {
                Text("量 \(Quantity.format(volume))")
                    .font(FWTypography.caption).foregroundStyle(.secondary).monospacedDigit()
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
                        Text("可用").font(.caption).foregroundStyle(.secondary)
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

struct StockPoolView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var marketStore: MarketStore
    @State private var query = ""
    @State private var concept = ""
    @State private var exchange = ""
    @State private var offset = 0
    @State private var sortMetric: PoolMetric = .changePct
    @State private var ascending = false
    @State private var ranges: [PoolMetric: PoolRange] = [:]
    @State private var watchedOnly = false
    @State private var showFilters = false

    private let batchSize = 32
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
        var result = rows.filter { row in
            if watchedOnly, !row.watched { return false }
            let term = query.trimmingCharacters(in: .whitespaces).lowercased()
            if !term.isEmpty {
                let match = row.stock.symbol.lowercased().contains(term)
                    || row.stock.name.lowercased().contains(term)
                    || displayTicker(row.stock.symbol).lowercased().contains(term)
                if !match { return false }
            }
            for metric in rangeMetrics {
                guard let range = ranges[metric], let current = metricValue(metric, for: row.stock), current.isFinite else {
                    if ranges[metric] != nil, (ranges[metric]?.min.isEmpty == false || ranges[metric]?.max.isEmpty == false) { return false }
                    continue
                }
                let minText = range.min
                if !minText.isEmpty, let minValue = Double(minText), current < minValue * metric.factor { return false }
                let maxText = range.max
                if !maxText.isEmpty, let maxValue = Double(maxText), current > maxValue * metric.factor { return false }
            }
            return true
        }
        result.sort {
            let left = sortValue(for: $0.stock)
            let right = sortValue(for: $1.stock)
            return ascending ? compareValues(left, right) : compareValues(right, left)
        }
        return result
    }

    var activeFilterCount: Int {
        var count = 0
        if !query.isEmpty { count += 1 }
        if !concept.isEmpty { count += 1 }
        if !exchange.isEmpty { count += 1 }
        if watchedOnly { count += 1 }
        for metric in rangeMetrics {
            if let range = ranges[metric], (!range.min.isEmpty || !range.max.isEmpty) { count += 1 }
        }
        return count
    }

    var body: some View {
        FWPage(
            title: "股票池",
            subtitle: "目录 \(min(offset + 1, total))–\(min(offset + stocks.count, total)) / \(total) · 匹配 \(filteredRows.count) 只",
            scrolls: false,
            trailing: {
                HStack(spacing: FWSpacing.sm) {
                    TextField("代码或名称", text: $query)
                        .textFieldStyle(GlassTextFieldStyle())
                        .frame(width: 150)
                        .onSubmit { Task { await load(reset: true) } }
                    TextField("概念", text: $concept)
                        .textFieldStyle(GlassTextFieldStyle())
                        .frame(width: 110)
                        .onSubmit { Task { await load(reset: true) } }
                    Button("筛选") { Task { await load(reset: true) } }
                        .buttonStyle(FWPrimaryButtonStyle())
                    Button("重置") { resetFilters() }.buttonStyle(FWSecondaryButtonStyle())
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
        .task(id: model.market) { await load(reset: true) }
    }

    var filterPanel: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                HStack(spacing: FWSpacing.md) {
                    HStack(spacing: FWSpacing.sm) {
                        Text("排序").font(.callout).foregroundStyle(.secondary)
                        FWDropdown(
                            selection: $sortMetric,
                            options: PoolMetric.allCases.map { FWDropdownOption(value: $0, label: $0.label) },
                            minWidth: 130
                        )
                        FWDropdown(
                            selection: $ascending,
                            options: [FWDropdownOption(value: false, label: "降序"), FWDropdownOption(value: true, label: "升序")],
                            minWidth: 90
                        )
                    }
                    if model.market == .CN {
                        FWDropdown(
                            selection: $exchange,
                            options: [
                                FWDropdownOption(value: "", label: "全部"),
                                FWDropdownOption(value: "sh", label: "上交所"),
                                FWDropdownOption(value: "sz", label: "深交所"),
                                FWDropdownOption(value: "bj", label: "北交所"),
                            ],
                            minWidth: 110
                        )
                        .onChange(of: exchange) { _, _ in Task { await load(reset: true) } }
                    }
                    Toggle("仅看自选", isOn: $watchedOnly)
                    Spacer()
                    Button(showFilters ? "收起筛选" : "高级筛选") { showFilters.toggle() }
                        .buttonStyle(FWSecondaryButtonStyle())
                }
                if showFilters {
                    Divider().opacity(0.5)
                    HStack(spacing: FWSpacing.sm) {
                        Text("预设").font(.callout).foregroundStyle(.secondary)
                        ForEach(PoolPreset.allCases) { preset in
                            Button(action: { apply(preset) }) {
                                Label(preset.title, systemImage: preset.icon)
                            }
                            .buttonStyle(FWSecondaryButtonStyle())
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                        ForEach(rangeMetrics) { metric in
                            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                Text(metric.label + (metric.unit.map { "（\($0)）" } ?? "")).font(.caption).foregroundStyle(.secondary)
                                HStack(spacing: FWSpacing.xs) {
                                    TextField("下限", text: Binding(get: { ranges[metric]?.min ?? "" }, set: { update(metric, min: $0) }))
                                        .textFieldStyle(GlassTextFieldStyle())
                                    Text("–").foregroundStyle(.secondary)
                                    TextField("上限", text: Binding(get: { ranges[metric]?.max ?? "" }, set: { update(metric, max: $0) }))
                                        .textFieldStyle(GlassTextFieldStyle())
                                }
                            }
                        }
                    }
                }
                if activeFilterCount > 0 {
                    HStack(alignment: .top, spacing: FWSpacing.sm) {
                        Text("已启用 \(activeFilterCount) 项筛选").font(FWTypography.caption).foregroundStyle(FWColors.muted).padding(.top, 4)
                        FWFlowLayout(spacing: FWSpacing.sm) {
                            ForEach(activeLabels, id: \.self) { label in
                                Badge(text: label, tone: FWColors.accent)
                            }
                        }
                    }
                }
            }
        }
    }

    var resultsTable: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                tableHeader
                if loading && stocks.isEmpty {
                    LoadingBlock(rows: 6).padding(FWSpacing.lg).frame(maxWidth: .infinity, minHeight: 200, alignment: .top)
                } else if filteredRows.isEmpty {
                    EmptyState(title: stocks.isEmpty ? "没有符合条件的数据" : "没有符合条件的股票", detail: "可放宽筛选条件或重置。")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filteredRows.prefix(64))) { row in
                                tableRow(row)
                                Divider().opacity(0.5)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var tableHeader: some View {
        HStack(spacing: FWSpacing.md) {
            Text("证券").font(FWTypography.captionMedium).foregroundStyle(.secondary).frame(width: 160, alignment: .leading)
            Spacer()
            ForEach(tableColumns, id: \.self) { metric in
                Button { sortMetric = metric; ascending = sortMetric == metric ? !ascending : false } label: {
                    HStack(spacing: FWSpacing.xxs) {
                        Text(metric.label).font(FWTypography.captionMedium).foregroundStyle(.secondary)
                        if sortMetric == metric {
                            Image(systemName: ascending ? "chevron.up" : "chevron.down").font(FWTypography.caption)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // 指标列宽允许在 64–80 间弹性收缩：最小窗口宽度下优先压缩列宽而不是裁切尾部操作列
                .frame(minWidth: 64, idealWidth: 80, maxWidth: 80, alignment: .trailing)
            }
            Text("操作").font(FWTypography.captionMedium).foregroundStyle(.secondary).frame(width: 116, alignment: .trailing)
        }
        .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.sm)
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: FWRadius.control))
    }

    var tableColumns: [PoolMetric] { [.price, .changePct, .volume, .turnoverAmount, .pe, .pb] }

    func tableRow(_ row: PoolRow) -> some View {
        HStack(spacing: FWSpacing.md) {
            VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                Text(row.stock.name).font(FWTypography.bodySemibold).lineLimit(1)
                SymbolText(symbol: row.stock.symbol).font(FWTypography.caption).foregroundStyle(.secondary)
            }
            .frame(width: 160, alignment: .leading)
            Spacer()
            ForEach(tableColumns, id: \.self) { metric in
                Text(format(metric, for: row.stock))
                    .font(FWTypography.body.monospacedDigit())
                    .foregroundStyle(metric == .changePct ? changeTone(for: row.stock) : .primary)
                    .frame(minWidth: 64, idealWidth: 80, maxWidth: 80, alignment: .trailing)
            }
            HStack(spacing: FWSpacing.sm) {
                Button("研究") { model.detailSymbol = row.stock.symbol }.buttonStyle(FWSecondaryButtonStyle())
                if row.watched {
                    Button("移除") { Task { await model.removeWatch(symbol: row.stock.symbol) } }
                        .buttonStyle(FWPrimaryButtonStyle())
                } else {
                    Button("自选") { Task { await add(row.stock) } }
                        .buttonStyle(FWSecondaryButtonStyle())
                }
            }
            .frame(width: 116, alignment: .trailing)
        }
        .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.sm)
        .background(Color.accentColor.opacity(0.025))
        .contentShape(Rectangle())
        .onTapGesture { model.detailSymbol = row.stock.symbol }
    }

    var paginationBar: some View {
        HStack {
            Button("上一页") { Task { await previous() } }.buttonStyle(FWSecondaryButtonStyle()).disabled(offset == 0 || loading)
            Spacer()
            Text("每批 \(batchSize) 只 · 本批显示前 64 只匹配结果").font(FWTypography.caption).foregroundStyle(FWColors.muted)
            Spacer()
            Button("下一页") { Task { await next() } }.buttonStyle(FWSecondaryButtonStyle()).disabled(offset + stocks.count >= total || loading)
        }
        .padding(.trailing, 132)
    }

    var activeLabels: [String] {
        var labels: [String] = []
        if !query.isEmpty { labels.append("搜索 · \(query)") }
        if !concept.isEmpty { labels.append("概念 · \(concept)") }
        if !exchange.isEmpty { labels.append("交易所 · \(exchange)") }
        if watchedOnly { labels.append("仅看自选") }
        for metric in rangeMetrics {
            guard let range = ranges[metric], !range.min.isEmpty || !range.max.isEmpty else { continue }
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
        var range = ranges[metric] ?? PoolRange()
        range.min = value
        ranges[metric] = range
    }

    func update(_ metric: PoolMetric, max value: String) {
        var range = ranges[metric] ?? PoolRange()
        range.max = value
        ranges[metric] = range
    }

    func resetFilters() {
        query = ""; concept = ""; exchange = ""
        sortMetric = .changePct; ascending = false
        ranges = [:]; watchedOnly = false
        Task { await load(reset: true) }
    }

    func apply(_ preset: PoolPreset) {
        ranges = [:]
        switch preset {
        case .activity:
            var range = PoolRange(); range.min = "1"; ranges[.changePct] = range
            range = PoolRange(); range.min = "1.5"; ranges[.relativeVolume] = range
            sortMetric = .relativeVolume; ascending = false
        case .valuation:
            var range = PoolRange(); range.min = "0.01"; range.max = "15"; ranges[.pe] = range
            range = PoolRange(); range.min = "0.01"; range.max = "2"; ranges[.pb] = range
            sortMetric = .pe; ascending = true
        case .range:
            var range = PoolRange(); range.max = "3"; ranges[.amplitude] = range
            sortMetric = .amplitude; ascending = true
        }
    }

    func load(reset: Bool = false) async {
        if reset { offset = 0 }
        await marketStore.loadStockPool(market: model.market, account: model.activeAccountID, query: query, concept: concept, exchange: exchange, offset: offset)
    }

    func previous() async {
        offset = max(0, offset - batchSize)
        await load()
    }

    func next() async {
        offset += batchSize
        await load()
    }

    func add(_ stock: CatalogSecurityDTO) async {
        await model.addWatch(symbol: stock.symbol, name: stock.name, sector: stock.sector)
    }

    func displayTicker(_ symbol: String) -> String {
        symbol.replacingOccurrences(of: "sh", with: "").replacingOccurrences(of: "sz", with: "").replacingOccurrences(of: "bj", with: "")
    }

    func metricValue(_ metric: PoolMetric, for stock: CatalogSecurityDTO) -> Double? {
        let live = model.quotes[stock.symbol]
        let catalog = stock.quote
        switch metric {
        case .name, .symbol: return nil
        case .price: return live?.price ?? catalog?.price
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

    func sortValue(for stock: CatalogSecurityDTO) -> Any {
        switch sortMetric {
        case .name: return stock.name
        case .symbol: return stock.symbol
        default:
            if let value = metricValue(sortMetric, for: stock), value.isFinite { return value }
            return Double.infinity * (ascending ? 1 : -1)
        }
    }

    func compareValues(_ lhs: Any, _ rhs: Any) -> Bool {
        if let a = lhs as? Double, let b = rhs as? Double { return a < b }
        if let a = lhs as? String, let b = rhs as? String { return a < b }
        return false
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

    func changeTone(for stock: CatalogSecurityDTO) -> Color {
        guard let value = metricValue(.changePct, for: stock), value.isFinite else { return .primary }
        return value >= 0 ? FWColors.up : FWColors.down
    }
}

private enum StockDetailTab: String, CaseIterable, Identifiable {
    case chart, book, profile, disclosures, annotations
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chart: "行情"
        case .book: "盘口"
        case .profile: "公司资料"
        case .disclosures: "公告披露"
        case .annotations: "标注"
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
    @State private var tab: StockDetailTab = .chart
    @State private var period = "day"
    @State private var adjustment = "qfq"
    @State private var priceStudy: PriceStudy = .ma
    @State private var lowerStudy: LowerStudy = .macd
    @State private var bars: [Bar] = []
    @State private var loadingBars = false
    @State private var annotations: [ChartAnnotation] = []
    @State private var factorError: String?
    @State private var error: String?

    var detail: StockDetailDTO? { marketStore.stockDetail }

    var body: some View {
        FWPage(
            title: model.quotes[symbol]?.name ?? symbol,
            subtitle: "\(symbol) · 个股详情",
            trailing: {
                HStack(spacing: FWSpacing.lg) {
                    QuoteValue(symbol: symbol, model: model)
                    Button {
                        if let onClose { onClose() } else { dismiss() }
                    } label: {
                        HStack(spacing: FWSpacing.xs) {
                            FWIcon("lucide-chevron-down", size: 12).rotationEffect(.degrees(90))
                            Text("返回")
                        }
                    }
                    .buttonStyle(FWSecondaryButtonStyle())
                }
            },
            bar: {
                FWSegmentedControl(
                    options: StockDetailTab.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                    selection: $tab
                )
                .frame(maxWidth: 560, alignment: .leading)
            },
            content: {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                switch tab {
                case .chart: chartTab
                case .book: bookTab
                case .profile: profileTab
                case .disclosures: disclosuresTab
                case .annotations: annotationsTab
                }
            }
        )
        .task(id: "\(tab)-\(period)-\(adjustment)-\(symbol)") { model.focus(on: symbol); await load() }
    }

    var chartTab: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                HStack(spacing: FWSpacing.lg) {
                    Text("周期").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                    FWSegmentedControl(
                        options: [FWSegmentedOption(value: "day", label: "日线"), FWSegmentedOption(value: "week", label: "周线"), FWSegmentedOption(value: "month", label: "月线")],
                        selection: $period
                    )
                    .frame(width: 240)
                    Text("复权").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                    FWDropdown(
                        selection: $adjustment,
                        options: [FWDropdownOption(value: "qfq", label: "前复权"), FWDropdownOption(value: "raw", label: "不复权")],
                        minWidth: 100
                    )
                    Spacer()
                }
                HStack(spacing: FWSpacing.lg) {
                    Text("主图").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                    FWSegmentedControl(
                        options: PriceStudy.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                        selection: $priceStudy
                    )
                    .frame(width: 300)
                    Text("副图").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                    FWSegmentedControl(
                        options: LowerStudy.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                        selection: $lowerStudy
                    )
                    Spacer()
                }
            }
            }
            GlassPanel {
                if loadingBars {
                    LoadingBlock(rows: 6).frame(maxWidth: .infinity, minHeight: 360)
                } else if bars.isEmpty {
                    Text("暂无行情数据。").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 360)
                } else {
                    let displayed = Array(bars.suffix(120))
                    CandlestickChart(bars: displayed, priceStudy: Indicators.priceStudy(bars: displayed, kind: priceStudy), lowerStudy: Indicators.lowerStudy(bars: displayed, kind: lowerStudy))
                        .frame(minHeight: 360)
                }
            }
            HStack(alignment: .top, spacing: FWSpacing.lg) {
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        SectionHeader(title: "技术指标与因子", subtitle: marketStore.factors["as_of"]?.stringValue)
                        if let factorError { ErrorBanner(text: factorError) }
                        FactorSnapshotView(value: .object(marketStore.factors))
                    }
                }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        SectionHeader(title: "财务指标")
                        FundamentalView(rows: detail?.fundamentals ?? [])
                    }
                }
            }
        }
    }

    var bookTab: some View {
        GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    SectionHeader(title: "盘口", subtitle: "买卖档位 · 随行情推送更新")
                    if model.market.indices.contains(symbol) {
                        Text("指数提供行情与成交数据。").foregroundStyle(.secondary)
                    } else if let quote = model.quotes[symbol], !quote.bid.isEmpty || !quote.ask.isEmpty {
                        OrderBookView(bid: quote.bid, ask: quote.ask, mainland: isMainlandSymbol(symbol))
                    } else {
                        EmptyState(title: "暂无盘口数据", detail: "等待行情连接或切换至支持档位的证券。", systemImage: "book.closed")
                    }
                }
        }
    }

    var profileTab: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                if marketStore.loading { GlassPanel { LoadingBlock(rows: 6) } }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "公司资料")
                        if let profile = detail?.profile {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                if let name = profile.name { Text(name).font(.headline) }
                                if let english = profile.englishName { Text(english).font(.callout).foregroundStyle(.secondary) }
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 2), spacing: FWSpacing.md) {
                                    MetricView(label: "交易所", value: profile.exchange ?? "—")
                                    MetricView(label: "行业", value: profile.industry ?? "—")
                                    MetricView(label: "成立日期", value: profile.founded ?? "—")
                                    MetricView(label: "上市日期", value: profile.listed ?? "—")
                                    MetricView(label: "董事长", value: profile.chair ?? "—")
                                    MetricView(label: "员工人数", value: profile.employees?.value.map(String.init) ?? "—")
                                }
                                if let site = profile.site, let url = URL(string: site) {
                                    Link("官方网站", destination: url).font(.callout)
                                }
                                if let address = profile.address {
                                    Text("总部地址").font(.caption).foregroundStyle(.secondary)
                                    Text(address).font(.callout)
                                }
                                if let description = profile.description {
                                    Text("公司简介").font(.caption).foregroundStyle(.secondary)
                                    Text(description).font(.callout).fixedSize(horizontal: false, vertical: true)
                                }
                                if let business = profile.business {
                                    Text("经营范围").font(.caption).foregroundStyle(.secondary)
                                    Text(business).font(.callout).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        } else {
                            Text("该公司暂无资料。").foregroundStyle(.secondary)
                        }
                    }
                }
                FinancialsSection(items: detail?.financials ?? [])
                FlowSection(items: detail?.flow ?? [])
                HoldersSection(counts: detail?.holders.counts ?? [], history: detail?.holders.institutionalHistory ?? [], positions: detail?.holders.positions ?? [], floatPositions: detail?.holders.floatPositions ?? [], events: detail?.holders.events ?? [])
                NewsSection(items: detail?.news ?? [])
            }
    }

    var disclosuresTab: some View {
        GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    SectionHeader(title: "公告披露")
                    if marketStore.loading {
                        LoadingBlock(rows: 5)
                    } else {
                        let items = detail?.disclosures ?? []
                        if items.isEmpty {
                            Text("暂无公告数据。").foregroundStyle(.secondary)
                        } else {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                ForEach(Array(items.prefix(20))) { item in
                                    HStack(alignment: .top, spacing: FWSpacing.md) {
                                        VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                            if let url = URL(string: item.url) {
                                                Link(item.title, destination: url)
                                            } else {
                                                Text(item.title).font(.callout)
                                            }
                                            Text(item.date).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                    }
                                    Divider().opacity(0.5)
                                }
                            }
                        }
                    }
                }
            }
    }

    var annotationsTab: some View {
        ChartAnnotationListView(account: model.activeAccountID, symbol: symbol, period: period, adjustment: adjustment)
    }

    func load() async {
        error = nil; factorError = nil; loadingBars = true
        annotations = AnnotationStore.shared.annotations(account: model.activeAccountID, symbol: symbol, period: period, adjustment: adjustment)
        do {
            bars = try await model.bars(for: symbol, period: period, adjustment: adjustment)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        await marketStore.loadStockDetail(symbol: symbol, account: model.activeAccountID)
        loadingBars = false
        Task { await refreshAnnotationsFromServer() }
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

struct CandlestickChart: View {
    let bars: [Bar]
    let priceStudy: [StudyLine]
    let lowerStudy: StudyResult

    var body: some View {
        let minPrice = bars.map(\.low).min() ?? 0
        let maxPrice = bars.map(\.high).max() ?? 0
        let padding = (maxPrice - minPrice) * 0.04
        let maxVolume = bars.map(\.volume).max() ?? 0

        VStack(spacing: FWSpacing.sm) {
            Chart {
                ForEach(bars) { bar in
                    let up = bar.close >= bar.open
                    let color = up ? FWColors.up : FWColors.down
                    RuleMark(x: .value("日期", bar.time), yStart: .value("最低", bar.low), yEnd: .value("最高", bar.high))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1))
                    RectangleMark(x: .value("日期", bar.time), yStart: .value("开盘", bar.open), yEnd: .value("收盘", bar.close), width: .fixed(6))
                        .foregroundStyle(color)
                }
                ForEach(priceStudy) { line in
                    ForEach(line.points(bars: bars)) { point in
                        LineMark(x: .value("日期", point.time), y: .value(line.label, point.value))
                            .foregroundStyle(by: .value("指标", line.label))
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                    }
                }
            }
            .chartYScale(domain: (minPrice - padding)...(maxPrice + padding))
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) }
            .chartLegend(position: .top, alignment: .trailing)
            .frame(minHeight: 240)

            HStack(spacing: 0) {
                if lowerStudy.lines.isEmpty {
                    Chart(bars) { bar in
                        let up = bar.close >= bar.open
                        BarMark(x: .value("日期", bar.time), y: .value("成交量", bar.volume), width: .fixed(5))
                            .foregroundStyle(up ? FWColors.up.opacity(0.7) : FWColors.down.opacity(0.7))
                    }
                    .chartYScale(domain: 0...(maxVolume * 1.1))
                } else {
                    lowerChart
                }
            }
            .chartXAxis(.hidden)
            .frame(height: 72)
        }
    }

    var lowerChart: some View {
        Chart {
            if let barsLine = lowerStudy.bars {
                ForEach(barsLine.points(bars: bars)) { point in
                    BarMark(x: .value("日期", point.time), y: .value(barsLine.label, point.value), width: .fixed(4))
                        .foregroundStyle(point.value >= 0 ? FWColors.up.opacity(0.8) : FWColors.down.opacity(0.8))
                }
            }
            ForEach(lowerStudy.lines) { line in
                ForEach(line.points(bars: bars)) { point in
                    LineMark(x: .value("日期", point.time), y: .value(line.label, point.value))
                        .foregroundStyle(by: .value("指标", line.label))
                        .lineStyle(StrokeStyle(lineWidth: 1.25))
                }
            }
            ForEach(lowerStudy.levels, id: \.self) { level in
                RuleMark(y: .value("水平", level))
                    .foregroundStyle(.secondary.opacity(0.4))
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

struct OrderBookRowView: View {
    let index: Int
    let bid: [OrderBookLevel]
    let ask: [OrderBookLevel]

    var bidLevel: OrderBookLevel? { bid.indices.contains(index) ? bid[index] : nil }
    var askLevel: OrderBookLevel? { ask.indices.contains(index) ? ask[index] : nil }

    var body: some View {
        HStack(spacing: FWSpacing.md) {
            Text("\(index + 1)").font(.callout).foregroundStyle(.secondary).frame(width: 40, alignment: .center)
            Text(formatPrice(bidLevel?.price))
                .font(.callout.monospacedDigit())
                .foregroundStyle(FWColors.upText)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Text(Quantity.format(bidLevel?.size))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Text(formatPrice(askLevel?.price))
                .font(.callout.monospacedDigit())
                .foregroundStyle(FWColors.downText)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Text(Quantity.format(askLevel?.size))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, FWSpacing.md)
        .padding(.vertical, FWSpacing.xs)
        .background(index % 2 == 0 ? Color.clear : Color(nsColor: .quaternaryLabelColor).opacity(0.12))
    }

    func formatPrice(_ price: Double?) -> String {
        guard let price, price.isFinite else { return "—" }
        return String(format: "%.2f", price)
    }
}

struct OrderBookView: View {
    let bid: [OrderBookLevel]
    let ask: [OrderBookLevel]
    let mainland: Bool

    var levels: Int { mainland ? 5 : 1 }
    var rows: [Int] { Array(0..<levels) }

    var body: some View {
        VStack(spacing: FWSpacing.sm) {
            HStack(spacing: FWSpacing.md) {
                Text("档位").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 40, alignment: .center)
                Text("买价").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                Text("买量").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                Text("卖价").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                Text("卖量").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, FWSpacing.md)
            ForEach(rows, id: \.self) { index in
                OrderBookRowView(index: index, bid: bid, ask: ask)
            }
        }
    }
}