import SwiftUI

enum ObservatoryAssetTab: String, CaseIterable, Identifiable {
    case equity = "股指"
    case etf = "ETF"
    case futures = "期货"
    case crypto = "加密货币"
    case commodity = "大宗商品"

    var id: String { rawValue }

    var apiClass: String {
        switch self {
        case .equity: return "equity"
        case .etf: return "etf"
        case .futures: return "futures"
        case .crypto: return "crypto"
        case .commodity: return "commodity"
        }
    }
}

struct MarketOverviewView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var marketStore: MarketStore
    @State private var assetTab: ObservatoryAssetTab = .equity
    @State private var equitySearchSymbol = ""

    var body: some View {
        FWPage(
            title: "市场观测台",
            subtitle: "\(model.account.name) · \(model.account.stocks.count) 只自选 · 全市场宽度与板块下钻",
            trailing: { trailingControls },
            bar: {
                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                    FWSegmentedControl(
                        options: ObservatoryAssetTab.allCases.map { FWSegmentedOption(value: $0, label: $0.rawValue) },
                        selection: $assetTab
                    )
                    .frame(maxWidth: 560, alignment: .leading)
                    if assetTab == .equity {
                        FWSegmentedControl(
                            options: Market.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                            selection: Binding(get: { model.market }, set: { model.changeMarket($0) })
                        )
                        .frame(maxWidth: FWLayout.marketPickerWidth, alignment: .leading)
                    }
                }
            },
            content: {
                switch assetTab {
                case .equity: EquityIndexObservatoryView(model: model)
                case .etf: AssetListTabView(model: model, assetClass: "etf",
                                            categories: [("all", "全部"), ("broad", "宽基指数"), ("industry", "行业主题"), ("cross_border", "跨境海外"), ("commodity", "商品与黄金"), ("bond", "债券固收"), ("money", "货币理财")],
                                            tabLabel: "ETF")
                case .futures: AssetListTabView(model: model, assetClass: "futures",
                                                categories: [("main", "国内主力连续"), ("contracts", "全部合约"), ("international", "国际期货")],
                                                tabLabel: "期货")
                case .crypto: CryptoObservatoryView(model: model)
                case .commodity: CommodityObservatoryView(model: model)
                }
            }
        )
        .task(id: model.market) { await marketStore.loadObservatory(market: model.market.rawValue) }
        .task(id: model.account.stocks.map(\.symbol)) {
            await marketStore.loadWatchlistEnrich(symbols: model.account.stocks.map(\.symbol))
        }
    }

    @ViewBuilder
    private var trailingControls: some View {
        switch assetTab {
        case .equity:
            HStack(spacing: FWSpacing.sm) {
                TextField("股票代码或名称", text: $equitySearchSymbol)
                    .textFieldStyle(GlassTextFieldStyle())
                    .frame(width: 200)
                    .onSubmit(openEquitySearch)
                Button("查看", action: openEquitySearch).buttonStyle(FWPrimaryButtonStyle())
            }
        case .crypto:
            EmptyView()
        default:
            EmptyView()
        }
    }

    func openEquitySearch() {
        let value = equitySearchSymbol.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { model.detailSymbol = value }
    }
}

// MARK: - 股指 Tab：指数参照带 + 宽度对照 + 自选分组 + 板块下钻

struct EquityIndexObservatoryView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var marketStore: MarketStore
    @State private var groupMode: WatchlistGroupMode = .industry
    @State private var boardKind: BoardKind = .industry
    @State private var watchlistQuery = ""
    @State private var collapsedGroups: Set<String> = []

    enum BoardKind: String, CaseIterable, Identifiable {
        case industry = "一级行业"
        case concept = "概念热点"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            indexStrip
            HStack(alignment: .top, spacing: FWSpacing.lg) {
                wholeMarketBreadthPanel
                watchlistPerformancePanel
            }
            watchlistGroupedTables
            boardStrengthAndDrilldown
        }
    }

    var indexStrip: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "核心指数参照", subtitle: model.connected ? "实时推送" : "等待连接")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.sm), count: 3), spacing: FWSpacing.sm) {
                    ForEach(model.market.indices, id: \.self) { code in
                        IndexStripCell(code: code, quote: model.quotes[code])
                    }
                }
            }
        }
    }

    var wholeMarketBreadthPanel: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "全市场宽度", subtitle: marketStore.observatory?.asOf ?? "")
                if let breadth = marketStore.observatory?.breadth {
                    HStack(spacing: FWSpacing.md) {
                        breadthNumber(label: "上涨", value: breadth.up ?? 0, tone: FWColors.up)
                        breadthNumber(label: "平盘", value: breadth.flat ?? 0, tone: FWColors.muted)
                        breadthNumber(label: "下跌", value: breadth.down ?? 0, tone: FWColors.down)
                    }
                    breadthRatioBar(breadth: breadth)
                    ForEach(breadth.buckets, id: \.self) { bucket in
                        HStack {
                            Text(bucket.label ?? bucket.key ?? "—").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                            Spacer()
                            Text("\(bucket.count ?? 0)").font(FWTypography.bodySemibold).monospacedDigit().foregroundStyle(FWColors.ink)
                        }
                    }
                    HStack(spacing: FWSpacing.lg) {
                        MetricView(label: "涨停", value: "\(breadth.limitUp ?? 0)")
                        MetricView(label: "跌停", value: "\(breadth.limitDown ?? 0)")
                        MetricView(label: "成交额", value: Quantity.format(breadth.turnoverAmount))
                        MetricView(label: "涨跌中位数", value: Money.percent(breadth.medianPct), tone: (breadth.medianPct ?? 0) >= 0 ? FWColors.up : FWColors.down)
                    }
                    Text("样本：沪深京 A 股全样本 \(breadth.total ?? 0) 只")
                        .font(FWTypography.caption).foregroundStyle(FWColors.muted)
                    if marketStore.observatory?.stale == true {
                        Text("缓存快照 · 数据源暂不可用").font(FWTypography.caption).foregroundStyle(FWColors.warning)
                    }
                } else if marketStore.observatoryLoading {
                    ProgressView().controlSize(.small)
                } else {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        let warningText = marketStore.observatory?.warnings?.joined(separator: "；") ?? ""
                        Text(marketStore.observatoryError ?? (warningText.isEmpty ? "全市场宽度数据暂不可用" : warningText))
                            .font(FWTypography.body).foregroundStyle(FWColors.muted)
                        Button("重试") { Task { await marketStore.loadObservatory(market: model.market.rawValue) } }
                            .buttonStyle(FWSecondaryButtonStyle())
                            .controlSize(.small)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func breadthNumber(label: String, value: Int, tone: Color) -> some View {
        VStack(spacing: FWSpacing.xs) {
            Text("\(value)").font(FWTypography.metricValue).monospacedDigit().foregroundStyle(tone)
            Text(label).font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, FWSpacing.sm)
        .background(tone.opacity(0.08), in: RoundedRectangle(cornerRadius: FWRadius.control))
    }

    func breadthRatioBar(breadth: ObservatoryBreadth) -> some View {
        GeometryReader { geometry in
            let total = max(1, (breadth.up ?? 0) + (breadth.flat ?? 0) + (breadth.down ?? 0))
            HStack(spacing: 0) {
                Rectangle().fill(FWColors.up).frame(width: geometry.size.width * Double(breadth.up ?? 0) / Double(total))
                Rectangle().fill(FWColors.muted.opacity(0.4)).frame(width: geometry.size.width * Double(breadth.flat ?? 0) / Double(total))
                Rectangle().fill(FWColors.down).frame(width: geometry.size.width * Double(breadth.down ?? 0) / Double(total))
            }
            .clipShape(RoundedRectangle(cornerRadius: FWRadius.pill))
        }
        .frame(height: 8)
    }

    var watchlistPerformancePanel: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "我的自选表现", subtitle: "\(model.account.stocks.count) 只")
                HStack(spacing: FWSpacing.lg) {
                    MetricView(label: "有行情自选", value: "\(quotedWatchlist.count)/\(model.account.stocks.count)")
                    MetricView(label: "自选平均涨跌", value: Money.percent(watchlistAverage), tone: (watchlistAverage ?? 0) >= 0 ? FWColors.up : FWColors.down)
                    MetricView(label: "上涨/下跌/平盘", value: "\(watchlistUp)/\(watchlistDown)/\(watchlistFlat)")
                }
                if let median = marketStore.observatory?.breadth?.medianPct, watchlistAverage != nil {
                    Text(watchlistAverage! >= median ? "跑赢市场中位数 \(String(format: "%.2f", watchlistAverage! - median))%" : "跑输市场中位数 \(String(format: "%.2f", median - watchlistAverage!))%")
                        .font(FWTypography.captionMedium)
                        .foregroundStyle(watchlistAverage! >= median ? FWColors.up : FWColors.down)
                } else {
                    Text("相对基准待全市场数据").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                }
                if let leader = topWatchlist(by: 1).first {
                    watchlistLeaderRow(leader, title: "领涨自选")
                }
                if let laggard = topWatchlist(by: -1).first {
                    watchlistLeaderRow(laggard, title: "领跌自选")
                }
                Button("刷新自选行情") {
                    Task { await marketStore.loadWatchlistEnrich(symbols: model.account.stocks.map(\.symbol)) }
                }
                .buttonStyle(FWSecondaryButtonStyle())
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func watchlistLeaderRow(_ stock: WatchStock, title: String) -> some View {
        Button {
            model.detailSymbol = stock.symbol
        } label: {
            HStack {
                Text(title).font(FWTypography.caption).foregroundStyle(FWColors.muted)
                Text(stock.name).font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink)
                Spacer()
                Text(Money.percent(marketStore.watchlistQuotes[stock.symbol]?.changePct))
                    .font(FWTypography.bodySemibold).monospacedDigit()
                    .foregroundStyle((marketStore.watchlistQuotes[stock.symbol]?.changePct ?? 0) >= 0 ? FWColors.up : FWColors.down)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var quotedWatchlist: [WatchStock] {
        model.account.stocks.filter { marketStore.watchlistQuotes[$0.symbol] != nil }
    }

    var watchlistAverage: Double? {
        let values = quotedWatchlist.compactMap { marketStore.watchlistQuotes[$0.symbol]?.changePct }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    var watchlistUp: Int { quotedWatchlist.filter { (marketStore.watchlistQuotes[$0.symbol]?.changePct ?? 0) > 0 }.count }
    var watchlistDown: Int { quotedWatchlist.filter { (marketStore.watchlistQuotes[$0.symbol]?.changePct ?? 0) < 0 }.count }
    var watchlistFlat: Int { quotedWatchlist.filter { (marketStore.watchlistQuotes[$0.symbol]?.changePct ?? 0) == 0 }.count }

    func topWatchlist(by direction: Int) -> [WatchStock] {
        quotedWatchlist.sorted { lhs, rhs in
            let left = marketStore.watchlistQuotes[lhs.symbol]?.changePct ?? 0
            let right = marketStore.watchlistQuotes[rhs.symbol]?.changePct ?? 0
            return direction > 0 ? left > right : left < right
        }
    }

    var filteredWatchlist: [WatchStock] {
        let term = watchlistQuery.trimmingCharacters(in: .whitespaces).lowercased()
        guard !term.isEmpty else { return model.account.stocks }
        return model.account.stocks.filter { $0.name.lowercased().contains(term) || $0.symbol.lowercased().contains(term) }
    }

    var industryBenchmarks: [String: Double] {
        var map: [String: Double] = [:]
        for item in marketStore.observatory?.industries ?? [] {
            if let name = item.name, let pct = item.changePct { map[name] = pct }
        }
        return map
    }

    var watchlistGroups: [WatchlistGroup] {
        WatchlistGrouper.group(stocks: filteredWatchlist,
                               quotes: marketStore.watchlistQuotes,
                               industries: marketStore.watchlistIndustries,
                               mode: groupMode,
                               industryBenchmarks: industryBenchmarks)
    }

    var watchlistGroupedTables: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            HStack(spacing: FWSpacing.md) {
                FWSegmentedControl(
                    options: WatchlistGroupMode.allCases.map { FWSegmentedOption(value: $0, label: $0 == .industry ? "按行业板块" : "按研究分组") },
                    selection: $groupMode
                )
                .frame(width: 260)
                TextField("名称或代码过滤", text: $watchlistQuery)
                    .textFieldStyle(GlassTextFieldStyle())
                    .frame(width: 200)
                if marketStore.watchlistLoading {
                    ProgressView().controlSize(.small)
                }
                if !marketStore.watchlistMissing.isEmpty {
                    Text("\(marketStore.watchlistMissing.count) 只自选暂无行情").font(FWTypography.caption).foregroundStyle(FWColors.warning)
                }
            }
            if model.account.stocks.isEmpty {
                VStack(spacing: FWSpacing.md) {
                    EmptyState(title: "还没有自选证券", detail: "到股票池搜索并加入自选，或从 ETF/期货/加密资产列表一键加自选。")
                    Button("前往股票池") { model.selected = .stocks }
                        .buttonStyle(FWPrimaryButtonStyle())
                }
            } else if let error = marketStore.observatoryError, marketStore.watchlistQuotes.isEmpty {
                ErrorBanner(text: error) { Task { await marketStore.loadWatchlistEnrich(symbols: model.account.stocks.map(\.symbol)) } }
            } else {
                ForEach(watchlistGroups) { group in
                    watchlistGroupSection(group)
                }
            }
        }
    }

    func watchlistGroupSection(_ group: WatchlistGroup) -> some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            Button {
                if collapsedGroups.contains(group.key) { collapsedGroups.remove(group.key) } else { collapsedGroups.insert(group.key) }
            } label: {
                HStack(spacing: FWSpacing.sm) {
                    FWIcon(collapsedGroups.contains(group.key) ? "lucide-chevron-right" : "lucide-chevron-down", size: 12)
                        .foregroundStyle(FWColors.muted)
                    Text(group.title).font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink)
                    Text("\(group.quotedCount)/\(group.members.count) 有行情").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                    Spacer()
                    if let avg = group.averageChangePct {
                        Text("自选均涨 \(Money.percent(avg))")
                            .font(FWTypography.captionMedium)
                            .foregroundStyle(avg >= 0 ? FWColors.up : FWColors.down)
                    }
                    if let industry = group.industryChangePct {
                        Text("行业 \(Money.percent(industry))")
                            .font(FWTypography.captionMedium)
                            .foregroundStyle(industry >= 0 ? FWColors.up : FWColors.down)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !collapsedGroups.contains(group.key) {
                FWDataTable(
                    columns: watchlistColumns,
                    rows: group.members,
                    emptyText: "该分组暂无自选",
                    onRowTap: { stock in model.detailSymbol = stock.symbol }
                )
            }
        }
    }

    var watchlistColumns: [FWTableColumn<WatchStock>] {
        [.entity("name", "证券", width: .fixed(180), sortType: .text, { $0.name }, { $0.symbol.uppercased() })]
            + [
                FWTableColumn.signed("changePct", "涨跌幅", width: .flex(min: 90), sortType: .number,
                                     { row in Money.percent(marketStore.watchlistQuotes[row.symbol]?.changePct) },
                                     sign: { row in marketStore.watchlistQuotes[row.symbol]?.changePct }),
                FWTableColumn.number("turnoverPct", "换手率", width: .flex(min: 80), sortType: .number,
                                     { row in marketStore.watchlistQuotes[row.symbol]?.turnoverPct.map { String(format: "%.2f%%", $0) } ?? "—" }),
                FWTableColumn.number("turnoverAmount", "成交额", width: .flex(min: 90), sortType: .number,
                                     { row in Quantity.format(marketStore.watchlistQuotes[row.symbol]?.turnoverAmount) }),
                FWTableColumn.number("pe", "市盈率", width: .flex(min: 80), sortType: .number,
                                     { row in marketStore.watchlistQuotes[row.symbol]?.pe.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn(id: "actions", title: "操作", width: .fixed(112), alignment: .leading) { row in
                    AnyView(Button("移除") {
                        Task { await model.removeWatch(symbol: row.symbol) }
                    }
                    .buttonStyle(FWSecondaryButtonStyle())
                    .controlSize(.small))
                },
            ]
    }

    var boardItems: [ObservatoryBoardItem] {
        boardKind == .industry ? marketStore.boardRows : marketStore.concepts
    }

    var boardStrengthAndDrilldown: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            FWSegmentedControl(
                options: BoardKind.allCases.map { FWSegmentedOption(value: $0, label: $0.rawValue) },
                selection: $boardKind
            )
            .frame(width: 240, alignment: .leading)
            if boardItems.isEmpty {
                Text(marketStore.observatory?.warnings?.joined(separator: "；") ?? "当前市场板块排行暂无数据")
                    .font(FWTypography.body).foregroundStyle(FWColors.muted)
                    .padding(FWSpacing.md)
                    .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
            } else {
                FWDataTable(
                    columns: boardColumns,
                    rows: boardItems,
                    emptyText: "暂无板块数据",
                    maxHeight: 340,
                    onRowTap: { item in
                        Task { await marketStore.loadBoardMembers(boardId: item.id, name: item.name ?? item.boardId ?? "") }
                    }
                )
                boardDrilldownPanel
            }
        }
    }

    var boardColumns: [FWTableColumn<ObservatoryBoardItem>] {
        [.entity("name", "板块", width: .flex(min: 140), sortType: .text,
                 { $0.name ?? "—" },
                 { item in "\(Int(item.upCount ?? 0))/\(Int(item.memberCount ?? 0)) 上涨" })]
            + [
                FWTableColumn.signed("changePct", "今日涨跌幅", width: .flex(min: 90), sortType: .number,
                                     { item in Money.percent(item.changePct) }, sign: { $0.changePct }),
                FWTableColumn.signed("pct5d", "5日涨跌", width: .flex(min: 80), sortType: .number,
                                     { item in item.pct5d.map { Money.percent($0) } ?? "—" }, sign: { $0.pct5d }),
                FWTableColumn.number("turnoverAmount", "成交额", width: .flex(min: 90), sortType: .number,
                                     { item in Quantity.format(item.turnoverAmount) }),
                FWTableColumn.signed("mainInflow", "主力净流入", width: .flex(min: 90), sortType: .number,
                                     { item in item.mainInflow.map { Quantity.format($0) } ?? "—" }, sign: { $0.mainInflow }),
                FWTableColumn.text("lead", "领涨股", width: .flex(min: 120)) { item in
                    if let lead = item.lead {
                        return "\(lead.name ?? lead.symbol ?? "—") \(Money.percent(lead.changePct))"
                    }
                    return "—"
                },
            ]
    }

    @ViewBuilder
    var boardDrilldownPanel: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            HStack {
                SectionHeader(title: "板块下钻 · \(marketStore.selectedBoardName ?? "未选中")",
                              subtitle: "成分 \(marketStore.boardMembersTotal) 只 · 点击个股查看详情")
                if let lead = marketStore.boardRows.first(where: { $0.id == marketStore.selectedBoardId })?.lead {
                    Button("领涨：\(lead.name ?? lead.symbol ?? "")") {
                        if let symbol = lead.symbol { model.detailSymbol = symbol }
                    }
                    .buttonStyle(FWSecondaryButtonStyle())
                    .controlSize(.small)
                }
            }
            if let error = marketStore.boardMembersError {
                ErrorBanner(text: error) {
                    Task { await marketStore.loadBoardMembers(boardId: marketStore.selectedBoardId ?? "", name: marketStore.selectedBoardName ?? "") }
                }
            }
            FWDataTable(
                columns: boardMemberColumns,
                rows: marketStore.boardMembers,
                emptyText: "该板块暂无成分数据",
                loading: marketStore.boardMembersLoading,
                maxHeight: 380,
                onRowTap: { row in model.detailSymbol = row.symbol }
            )
        }
    }

    var boardMemberColumns: [FWTableColumn<ObservatoryBoardMemberRow>] {
        [.entity("name", "证券", width: .flex(min: 150), sortType: .text, { $0.name ?? $0.symbol }, { $0.symbol.uppercased() })]
            + [
                FWTableColumn.number("price", "最新价", width: .flex(min: 80), sortType: .number,
                                     { row in row.price.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.signed("changePct", "涨跌幅", width: .flex(min: 80), sortType: .number,
                                     { row in Money.percent(row.changePct) }, sign: { $0.changePct }),
                FWTableColumn.number("turnoverPct", "换手率", width: .flex(min: 80), sortType: .number,
                                     { row in row.turnoverPct.map { String(format: "%.2f%%", $0) } ?? "—" }),
                FWTableColumn.number("turnoverAmount", "成交额", width: .flex(min: 90), sortType: .number,
                                     { row in Quantity.format(row.turnoverAmount) }),
                FWTableColumn.number("relativeVolume", "量比", width: .flex(min: 70), sortType: .number,
                                     { row in row.relativeVolume.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.number("pe", "市盈率", width: .flex(min: 70), sortType: .number,
                                     { row in row.pe.map { String(format: "%.2f", $0) } ?? "—" }),
            ]
    }
}

struct IndexStripCell: View {
    let code: String
    let quote: Quote?

    var rangeProgress: Double {
        guard let quote, let low = quote.low, let high = quote.high, let price = quote.price, high > low else { return 0.5 }
        return (price - low) / (high - low)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(quote?.name ?? code).font(FWTypography.captionMedium).foregroundStyle(FWColors.ink).lineLimit(1)
                Spacer()
                Text(quote?.price.map { String(format: "%.2f", $0) } ?? "—")
                    .font(.system(size: 20, weight: .semibold)).monospacedDigit().foregroundStyle(FWColors.ink)
            }
            HStack {
                Text(Money.percent(quote?.changePct))
                    .font(FWTypography.bodySemibold).monospacedDigit()
                    .foregroundStyle((quote?.changePct ?? 0) >= 0 ? FWColors.up : FWColors.down)
                Spacer()
                Text(code.uppercased()).font(FWTypography.caption).foregroundStyle(FWColors.muted)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(FWColors.track).frame(height: 3)
                    Capsule().fill((quote?.changePct ?? 0) >= 0 ? FWColors.up : FWColors.down)
                        .frame(width: max(3, geometry.size.width * rangeProgress), height: 3)
                }
            }
            .frame(height: 3)
            Text(quote?.stale == true ? "快照 · \(stripSourceLabel(quote?.source))" : quote?.asOf.isEmpty == false ? quote!.asOf : "等待报价")
                .font(.system(size: 10)).foregroundStyle(quote?.stale == true ? FWColors.warning : FWColors.muted).lineLimit(1)
        }
        .padding(FWSpacing.sm)
        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
    }
}

// MARK: - ETF / 期货通用列表 Tab

struct AssetListTabView: View {
    let model: AppModel
    let assetClass: String
    let categories: [(String, String)]
    let tabLabel: String
    @EnvironmentObject var marketStore: MarketStore
    @State private var category: String
    @State private var offset = 0
    @State private var sortKey = "change_pct"
    private let pageSize = 50

    init(model: AppModel, assetClass: String, categories: [(String, String)], tabLabel: String) {
        self.model = model
        self.assetClass = assetClass
        self.categories = categories
        self.tabLabel = tabLabel
        _category = State(initialValue: categories.first?.0 ?? "all")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            HStack(spacing: FWSpacing.md) {
                FWSegmentedControl(
                    options: categories.map { FWSegmentedOption(value: $0.0, label: $0.1) },
                    selection: $category
                )
                .frame(maxWidth: 640, alignment: .leading)
                Button("刷新") { Task { await load() } }
                    .buttonStyle(FWSecondaryButtonStyle())
                    .controlSize(.small)
                if assetClass == "futures" {
                    Text("涨跌幅口径：较昨结算").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                }
                Text("共 \(marketStore.assetListTotal) 条 · 第 \(offset / pageSize + 1) 页")
                    .font(FWTypography.caption).foregroundStyle(FWColors.muted)
            }
            if let note = marketStore.assetListNote, !note.isEmpty {
                Text(note).font(FWTypography.caption).foregroundStyle(FWColors.warning)
                    .padding(FWSpacing.sm)
                    .background(FWColors.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: FWRadius.control))
            }
            if let error = marketStore.assetListError {
                ErrorBanner(text: error) { Task { await load() } }
            }
            FWDataTable(
                columns: columns,
                rows: marketStore.assetListRows,
                emptyText: "暂无\(tabLabel)数据",
                loading: marketStore.assetListLoading,
                onRowTap: { row in model.assetRoute = AssetRoute(symbol: row.symbol, assetClass: assetClass) }
            )
            HStack {
                Button("上一页") { offset = max(0, offset - pageSize); Task { await load() } }
                    .buttonStyle(FWSecondaryButtonStyle())
                    .disabled(offset == 0 || marketStore.assetListLoading)
                Spacer()
                Button("下一页") { offset += pageSize; Task { await load() } }
                    .buttonStyle(FWSecondaryButtonStyle())
                    .disabled(offset + pageSize >= marketStore.assetListTotal || marketStore.assetListLoading)
            }
        }
        .task(id: "\(assetClass)-\(category)") { await load(reset: true) }
    }

    func load(reset: Bool = false) async {
        if reset { offset = 0 }
        await marketStore.loadAssetList(assetClass: assetClass, category: category, sort: sortKey, offset: offset, limit: pageSize)
    }

    var columns: [FWTableColumn<AssetListRowDTO>] {
        let base: [FWTableColumn<AssetListRowDTO>] = [
            .entity("name", assetClass == "futures" ? "合约" : "证券", width: .flex(min: 160), sortType: .text, { $0.name ?? $0.symbol }, { AssetFormat.displayCode($0.symbol) }),
            FWTableColumn.number("price", "最新价", width: .flex(min: 90), sortType: .number,
                                 { row in row.price.map { String(format: self.assetClass == "etf" ? "%.3f" : "%.2f", $0) } ?? "—" }),
            FWTableColumn.signed("changePct", "涨跌幅", width: .flex(min: 90), sortType: .number,
                                 { row in Money.percent(row.changePct) }, sign: { $0.changePct }),
        ]
        if assetClass == "futures" {
            return base + [
                FWTableColumn.number("volume", "成交量(手)", width: .flex(min: 100), sortType: .number,
                                     { row in row.volume.map { Int64($0).formatted() } ?? "—" }),
                FWTableColumn.number("openInterest", "持仓量", width: .flex(min: 100), sortType: .number,
                                     { row in row.openInterest.map { Int64($0).formatted() } ?? "—" }),
                FWTableColumn.number("prevSettle", "昨结算", width: .flex(min: 90), sortType: .number,
                                     { row in (row.prevSettle ?? row.previousClose).map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.number("turnoverAmount", "成交额", width: .flex(min: 90), sortType: .number,
                                     { row in Quantity.format(row.turnoverAmount) }),
            ]
        }
        return base + [
            FWTableColumn.text("categoryLabel", "分类", width: .flex(min: 100), sortType: .text, { $0.categoryLabel ?? "—" }),
            FWTableColumn.number("turnoverAmount", "成交额", width: .flex(min: 90), sortType: .number,
                                 { row in Quantity.format(row.turnoverAmount) }),
            FWTableColumn.number("turnoverPct", "换手率", width: .flex(min: 80), sortType: .number,
                                 { row in row.turnoverPct.map { String(format: "%.2f%%", $0) } ?? "—" }),
            FWTableColumn.signed("mainInflow", "主力净流入", width: .flex(min: 100), sortType: .number,
                                 { row in row.mainInflow.map { Quantity.format($0) } ?? "—" }, sign: { $0.mainInflow }),
            FWTableColumn(id: "actions", title: "操作", width: .fixed(96), alignment: .leading) { row in
                AnyView(watchlistButton(for: row))
            },
        ]
    }

    @ViewBuilder
    func watchlistButton(for row: AssetListRowDTO) -> some View {
        if model.account.stocks.contains(where: { $0.symbol == row.symbol }) {
            Button("移除") { Task { await model.removeWatch(symbol: row.symbol) } }
                .buttonStyle(FWSecondaryButtonStyle())
                .controlSize(.small)
        } else {
            Button("加自选") {
                Task { await model.addWatch(symbol: row.symbol, name: row.name ?? row.symbol, sector: tabLabel) }
            }
            .buttonStyle(FWSecondaryButtonStyle())
            .controlSize(.small)
        }
    }
}

// MARK: - 加密货币 Tab

struct CryptoObservatoryView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var marketStore: MarketStore
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            HStack(spacing: FWSpacing.sm) {
                TextField("输入币种代码查询（如 BTC、ETH）", text: $query)
                    .textFieldStyle(GlassTextFieldStyle())
                    .frame(width: 280)
                    .onSubmit(openQuery)
                Button("查询") { openQuery() }
                    .buttonStyle(FWPrimaryButtonStyle())
                Button("刷新") { Task { await marketStore.loadAssetList(assetClass: "crypto", category: "all", sort: "change_pct", offset: 0, limit: 50) } }
                    .buttonStyle(FWSecondaryButtonStyle())
            }
            if let error = marketStore.assetListError {
                ErrorBanner(text: error) { Task { await marketStore.loadAssetList(assetClass: "crypto", category: "all", sort: "change_pct", offset: 0, limit: 50) } }
            }
            FWDataTable(
                columns: columns,
                rows: marketStore.assetListRows,
                emptyText: "暂无加密货币行情",
                loading: marketStore.assetListLoading,
                onRowTap: { row in model.assetRoute = AssetRoute(symbol: row.symbol, assetClass: "crypto") }
            )
            Text("不同数据源计价币可能为 USDT 或 USD，请以「计价币」列为准。").font(FWTypography.caption).foregroundStyle(FWColors.muted)
        }
        .task { await marketStore.loadAssetList(assetClass: "crypto", category: "all", sort: "change_pct", offset: 0, limit: 50) }
    }

    func openQuery() {
        let term = query.trimmingCharacters(in: .whitespaces).uppercased()
        guard !term.isEmpty else { return }
        if let row = marketStore.assetListRows.first(where: { $0.symbol.uppercased().contains(term) || ($0.name ?? "").uppercased().contains(term) }) {
            model.assetRoute = AssetRoute(symbol: row.symbol, assetClass: "crypto")
        }
    }

    var columns: [FWTableColumn<AssetListRowDTO>] {
        [.entity("name", "币种", width: .flex(min: 140), sortType: .text,
                 { $0.name ?? $0.symbol },
                 { row in AssetFormat.displayCode(row.symbol.replacingOccurrences(of: "CRYPTO:", with: "")) })]
            + [
                FWTableColumn.number("price", "最新价", width: .flex(min: 100), sortType: .number,
                                     { row in AssetFormat.price(row.price) }),
                FWTableColumn.signed("changePct", "24h涨跌", width: .flex(min: 90), sortType: .number,
                                     { row in Money.percent(row.changePct) }, sign: { $0.changePct }),
                FWTableColumn.number("high", "24h最高", width: .flex(min: 90), sortType: .number,
                                     { row in row.high.map { AssetFormat.price($0) } ?? "—" }),
                FWTableColumn.number("low", "24h最低", width: .flex(min: 90), sortType: .number,
                                     { row in row.low.map { AssetFormat.price($0) } ?? "—" }),
                FWTableColumn.number("turnoverAmount", "24h成交额", width: .flex(min: 100), sortType: .number,
                                     { row in Quantity.format(row.turnoverAmount) }),
                FWTableColumn.text("quoteCurrency", "计价币", width: .fixed(80)) { row in AssetFormat.quoteCurrencyLabel(row) },
            ]
    }
}

// MARK: - 大宗商品 Tab：基准表 + 内外盘联动

struct CommodityObservatoryView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var marketStore: MarketStore
    @State private var selectedSymbol: String?

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            GlassPanel {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "商品基准行情", subtitle: "点击行查看内外盘联动")
                    FWDataTable(
                        columns: columns,
                        rows: marketStore.assetListRows,
                        emptyText: "暂无商品基准数据",
                        loading: marketStore.assetListLoading,
                        onRowTap: { row in
                            selectedSymbol = row.symbol
                            Task { await marketStore.loadAssetDetail(symbol: row.symbol, assetClass: "commodity") }
                        }
                    )
                }
            }
            linkagePanel
        }
        .task { await marketStore.loadAssetList(assetClass: "commodity", category: "all", sort: "change_pct", offset: 0, limit: 50) }
    }

    var columns: [FWTableColumn<AssetListRowDTO>] {
        [.entity("name", "商品", width: .flex(min: 140), sortType: .text,
                 { $0.name ?? $0.symbol },
                 { row in AssetFormat.displayCode(row.instrument ?? row.symbol) })]
            + [
                FWTableColumn.number("price", "最新价", width: .flex(min: 90), sortType: .number,
                                     { row in row.price.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.signed("changePct", "涨跌幅", width: .flex(min: 90), sortType: .number,
                                     { row in Money.percent(row.changePct) }, sign: { $0.changePct }),
                FWTableColumn.number("high", "最高", width: .flex(min: 80), sortType: .number,
                                     { row in row.high.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.number("low", "最低", width: .flex(min: 80), sortType: .number,
                                     { row in row.low.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.number("previousClose", "昨收", width: .flex(min: 80), sortType: .number,
                                     { row in row.previousClose.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.text("unitLabel", "单位", width: .fixed(100)) { row in row.unitLabel ?? "—" },
            ]
    }

    @ViewBuilder
    var linkagePanel: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            HStack {
                SectionHeader(title: "内外盘联动对照 · \(selectedSymbol ?? "未选中")", subtitle: "国际基准 / 国内主力期货 / 相关主题 ETF")
                Spacer()
                if let symbol = selectedSymbol {
                    Button("完整走势与详情") {
                        model.assetRoute = AssetRoute(symbol: symbol, assetClass: "commodity")
                    }
                    .buttonStyle(FWPrimaryButtonStyle())
                    .controlSize(.small)
                }
            }
            if let error = marketStore.assetDetailError {
                ErrorBanner(text: error) {
                    if let symbol = selectedSymbol { Task { await marketStore.loadAssetDetail(symbol: symbol, assetClass: "commodity") } }
                }
            }
            if let detail = marketStore.assetDetail, let linkage = detail.linkage, !linkage.isEmpty {
                FWDataTable(
                    columns: linkageColumns,
                    rows: linkage,
                    emptyText: "暂无联动数据",
                    onRowTap: { leg in
                        guard let symbol = leg.symbol, leg.leg == "cn_futures" || leg.leg == "etf" else { return }
                        model.assetRoute = AssetRoute(symbol: symbol, assetClass: leg.leg == "cn_futures" ? "futures" : "etf")
                    }
                )
                if let spread = detail.linkSpreadPct {
                    Text("内外盘联动差：\(String(format: "%.2f", spread)) 个百分点").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                }
                if let note = detail.linkNote, !note.isEmpty {
                    Text(note).font(FWTypography.caption).foregroundStyle(FWColors.muted)
                }
            } else if selectedSymbol != nil {
                Text("该商品暂无联动数据。").font(FWTypography.body).foregroundStyle(FWColors.muted)
            }
        }
    }

    var linkageColumns: [FWTableColumn<AssetLinkageLegDTO>] {
        let labelColumn: FWTableColumn<AssetLinkageLegDTO> = FWTableColumn.text("label", "区块", width: .flex(min: 140)) { leg in leg.label ?? leg.leg ?? "—" }
        let priceColumn: FWTableColumn<AssetLinkageLegDTO> = FWTableColumn.number("price", "最新价", width: .flex(min: 90), sortType: .number,
                                                                                  { leg in leg.price.map { String(format: "%.2f", $0) } ?? "—" })
        let changeColumn: FWTableColumn<AssetLinkageLegDTO> = FWTableColumn.signed("changePct", "涨跌幅", width: .flex(min: 90), sortType: .number,
                                                                                   { leg in leg.changePct.map { Money.percent($0) } ?? "—" }, sign: { $0.changePct })
        let unitColumn: FWTableColumn<AssetLinkageLegDTO> = FWTableColumn.text("unit", "计价单位", width: .flex(min: 100)) { leg in leg.unitLabel ?? leg.currency ?? "—" }
        let instrumentColumn: FWTableColumn<AssetLinkageLegDTO> = FWTableColumn.text("instrument", "跟踪合约", width: .flex(min: 100)) { leg in leg.instrument.map { AssetFormat.displayCode($0) } ?? "—" }
        let statusColumn: FWTableColumn<AssetLinkageLegDTO> = FWTableColumn.text("status", "状态", width: .fixed(100)) { leg in leg.available == true ? "正常" : (leg.source ?? "该源暂不可用") }
        return [labelColumn, priceColumn, changeColumn, unitColumn, instrumentColumn, statusColumn]
    }
}

func stripSourceLabel(_ source: String?) -> String {
    switch source {
    case "tencent": return "腾讯财经"
    case "sina": return "新浪财经"
    case "eastmoney": return "东方财富"
    default: return source?.isEmpty == false ? source! : "多源"
    }
}
