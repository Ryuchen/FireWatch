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

    private var commonQuote: Quote? {
        let quotes = model.market.indices.compactMap { model.quotes[$0] }
        guard let first = quotes.first, quotes.count == model.market.indices.count,
              quotes.allSatisfy({ $0.asOf == first.asOf && $0.source == first.source && $0.stale == first.stale })
        else { return nil }
        return first
    }

    var body: some View {
        FWPage(
            title: "市场观测台",
            subtitle: "\(model.account.name) · \(model.account.stocks.count) 只自选",
            trailing: { trailingControls },
            bar: {
                HStack(spacing: FWSpacing.md) {
                    FWSegmentedControl(
                        options: ObservatoryAssetTab.allCases.map { FWSegmentedOption(value: $0, label: $0.rawValue) },
                        selection: $assetTab
                    )
                    .frame(maxWidth: 436, alignment: .leading)
                    Spacer(minLength: 0)
                    if assetTab == .equity {
                        if let quote = commonQuote {
                            Text((quote.stale ? "快照 · " : "") + stripSourceLabel(quote.source) + " · " + quote.asOf)
                                .fwText(.caption).monospacedDigit()
                                .foregroundStyle(quote.stale ? FWColors.warningText : FWColors.quiet)
                                .lineLimit(1)
                                .help("\(quote.source) · \(quote.asOf)")
                        }
                        Text(model.market.currency)
                            .fwText(.caption)
                            .foregroundStyle(FWColors.quiet)
                        FWDropdown(
                            selection: Binding(get: { model.market }, set: { model.changeMarket($0) }),
                            options: Market.allCases.map { FWDropdownOption(value: $0, label: $0.title) },
                            minWidth: 104
                        )
                        .accessibilityLabel("市场")
                    }
                }
            },
            content: {
                switch assetTab {
                case .equity: EquityIndexObservatoryView(model: model, sharedStamp: commonQuote != nil)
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
                fwInput("股票代码或名称", text: $equitySearchSymbol)
                    .textFieldStyle(FWTextFieldStyle())
                    .frame(width: 200)
                    .onSubmit(openEquitySearch)
                Button("查看", action: openEquitySearch)
                    .buttonStyle(.fwPrimary)
                    .disabled(equitySearchSymbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
    let sharedStamp: Bool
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
            HStack(alignment: .top, spacing: FWSpacing.xxl) {
                wholeMarketBreadthPanel
                if model.account.stocks.isEmpty {
                    FWSection {
                        SectionHeader(title: "自选表现")
                        EmptyState(title: "还没有自选证券", detail: "从股票池、ETF、期货或加密资产列表加入自选。")
                        Button("前往股票池") { model.selected = .stocks }
                            .buttonStyle(.fwPrimary)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    watchlistPerformancePanel
                }
            }
            if !model.account.stocks.isEmpty {
                FWSection { watchlistGroupedTables }
            }
            FWSection { boardStrengthAndDrilldown }
        }
    }

    var indexStrip: some View {
        FWSection {
            ViewThatFits(in: .horizontal) {
                indexGrid(columns: model.market.indices.count)
                    .frame(minWidth: CGFloat(model.market.indices.count) * 164)
                indexGrid(columns: 3)
            }
        }
    }

    private func indexGrid(columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns),
                  spacing: FWSpacing.lg) {
            ForEach(Array(model.market.indices.enumerated()), id: \.element) { index, code in
                IndexStripCell(code: code, quote: model.quotes[code], sharedStamp: sharedStamp)
                    .padding(.leading, index % columns == 0 ? 0 : FWSpacing.lg)
                    .padding(.trailing, index % columns == columns - 1 ? 0 : FWSpacing.lg)
                    .overlay(alignment: .leading) {
                        if index % columns != 0 { Rectangle().fill(FWColors.border).frame(width: 1) }
                    }
            }
        }
    }

    var wholeMarketBreadthPanel: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "全市场宽度", subtitle: marketStore.observatory?.asOf).frame(minHeight: 28)
                if let breadth = marketStore.observatory?.breadth {
                    HStack(spacing: FWSpacing.md) {
                        MetricView(label: "上涨", value: countLabel(breadth.up), tone: FWColors.upText)
                        MetricView(label: "平盘", value: countLabel(breadth.flat))
                        MetricView(label: "下跌", value: countLabel(breadth.down), tone: FWColors.downText)
                    }
                    if let up = breadth.up, let flat = breadth.flat, let down = breadth.down, up + flat + down > 0 {
                        breadthRatioBar(up: up, flat: flat, down: down)
                    }
                    breadthDistribution(breadth)
                    HStack(spacing: FWSpacing.sm) {
                        MetricView(label: "涨停", value: countLabel(breadth.limitUp))
                        MetricView(label: "跌停", value: countLabel(breadth.limitDown))
                        MetricView(label: "成交额", value: Quantity.format(breadth.turnoverAmount))
                        MetricView(label: "涨跌中位数", value: Money.percent(breadth.medianPct), tone: FWColors.change(breadth.medianPct))
                    }
                    Text("\(model.market.title) · \(countLabel(breadth.total)) 只 · \(stripSourceLabel(marketStore.observatory?.source))")
                        .fwText(.caption).foregroundStyle(FWColors.quiet)
                    if marketStore.observatory?.stale == true {
                        Text("缓存快照 · 数据源暂不可用").fwText(.detail).foregroundStyle(FWColors.warningText)
                    }
                } else if marketStore.observatoryLoading {
                    ProgressView().controlSize(.small)
                } else {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        let warningText = marketStore.observatory?.warnings?.joined(separator: "；") ?? ""
                        Text(marketStore.observatoryError ?? (warningText.isEmpty ? "全市场宽度数据暂不可用" : warningText))
                            .fwText(.detail).foregroundStyle(FWColors.quiet)
                        Button("重试") { Task { await marketStore.loadObservatory(market: model.market.rawValue) } }
                            .buttonStyle(.fwSecondary)
                            .controlSize(.small)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func countLabel(_ value: Int?) -> String {
        value.map(String.init) ?? "—"
    }

    private func breadthDistribution(_ breadth: ObservatoryBreadth) -> some View {
        let peak = max(1, breadth.buckets.compactMap(\.count).max() ?? 1)
        return HStack(alignment: .bottom, spacing: FWSpacing.sm) {
            ForEach(breadth.buckets, id: \.self) { bucket in
                let tone = switch bucket.key {
                case "gte5", "up": FWColors.up
                case "lte5", "down": FWColors.down
                default: FWColors.quiet
                }
                VStack(spacing: FWSpacing.xs) {
                    Text(countLabel(bucket.count)).fwText(.detail).monospacedDigit()
                    RoundedRectangle(cornerRadius: 2).fill(tone)
                        .frame(height: 40 * CGFloat(max(0, bucket.count ?? 0)) / CGFloat(peak))
                    Text(bucket.label ?? bucket.key ?? "—").fwText(.caption)
                        .foregroundStyle(FWColors.quiet)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
    }

    func breadthRatioBar(up: Int, flat: Int, down: Int) -> some View {
        GeometryReader { geometry in
            let total = max(1, up + flat + down)
            HStack(spacing: 0) {
                Rectangle().fill(FWColors.up).frame(width: geometry.size.width * Double(up) / Double(total))
                Rectangle().fill(FWColors.muted.opacity(0.4)).frame(width: geometry.size.width * Double(flat) / Double(total))
                Rectangle().fill(FWColors.down).frame(width: geometry.size.width * Double(down) / Double(total))
            }
            .clipShape(RoundedRectangle(cornerRadius: FWRadius.pill))
        }
        .frame(height: 8)
    }

    var watchlistPerformancePanel: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                HStack {
                    SectionHeader(title: "自选表现")
                    Spacer()
                    Button("刷新自选行情") {
                        Task { await marketStore.loadWatchlistEnrich(symbols: model.account.stocks.map(\.symbol)) }
                    }
                    .buttonStyle(.fwSecondary)
                    .controlSize(.small)
                    .disabled(marketStore.watchlistLoading)
                }
                HStack(spacing: FWSpacing.sm) {
                    MetricView(label: "已报价", value: "\(quotedWatchlist.count)/\(model.account.stocks.count)")
                    MetricView(label: "平均涨跌", value: Money.percent(watchlistAverage), tone: FWColors.change(watchlistAverage))
                    MetricView(label: "涨 / 平 / 跌", value: "\(watchlistUp) / \(watchlistFlat) / \(watchlistDown)")
                }
                if watchlistUp + watchlistFlat + watchlistDown > 0 {
                    breadthRatioBar(up: watchlistUp, flat: watchlistFlat, down: watchlistDown)
                }
                if let median = marketStore.observatory?.breadth?.medianPct, let average = watchlistAverage {
                    Text("相对市场中位数  \(String(format: "%+.2f", average - median)) 个百分点")
                        .fwText(.detail).monospacedDigit()
                        .foregroundStyle(FWColors.change(average - median))
                } else {
                    Text("等待可比行情").fwText(.detail).foregroundStyle(FWColors.quiet)
                }
                if let leader = topWatchlist(by: 1).first, let laggard = topWatchlist(by: -1).first {
                    VStack(spacing: 0) {
                        FWDivider()
                        watchlistLeaderRow(leader, title: "涨幅最高")
                        FWDivider()
                        watchlistLeaderRow(laggard, title: "涨幅最低")
                    }
                    let quotes = quotedWatchlist.compactMap { marketStore.watchlistQuotes[$0.symbol] }
                    if let first = quotes.first, !first.source.isEmpty, !first.asOf.isEmpty,
                       quotes.allSatisfy({ $0.source == first.source && $0.asOf == first.asOf }) {
                        Text("\(stripSourceLabel(first.source)) · \(first.asOf)")
                            .fwText(.caption).foregroundStyle(FWColors.quiet)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func watchlistPrice(_ stock: WatchStock) -> String {
        guard let quote = marketStore.watchlistQuotes[stock.symbol], let price = quote.price else { return "—" }
        let value = price.formatted(.number.grouping(.never).precision(.fractionLength(2...3)))
        return "\(value) \(quote.quoteCurrency ?? quote.currency)"
    }

    func watchlistLeaderRow(_ stock: WatchStock, title: String) -> some View {
        Button {
            model.detailSymbol = stock.symbol
        } label: {
            HStack {
                Text(title).fwText(.body).foregroundStyle(FWColors.ink)
                Text(stock.name).fwText(.cardTitle).foregroundStyle(FWColors.ink).lineLimit(1)
                Text(stock.symbol.uppercased()).fwText(.caption).foregroundStyle(FWColors.quiet)
                Spacer(minLength: 0)
                Text(watchlistPrice(stock))
                    .fwText(.body).monospacedDigit()
                Text(Money.percent(marketStore.watchlistQuotes[stock.symbol]?.changePct))
                    .fwText(.cardTitle).monospacedDigit()
                    .foregroundStyle(FWColors.change(marketStore.watchlistQuotes[stock.symbol]?.changePct))
                    .frame(width: 76, alignment: .trailing)
            }
            .frame(minHeight: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help([marketStore.watchlistQuotes[stock.symbol]?.source, marketStore.watchlistQuotes[stock.symbol]?.asOf]
            .compactMap { $0 }.joined(separator: " · "))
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
    var watchlistFlat: Int { quotedWatchlist.filter { marketStore.watchlistQuotes[$0.symbol]?.changePct == 0 }.count }

    func topWatchlist(by direction: Int) -> [WatchStock] {
        quotedWatchlist.filter { marketStore.watchlistQuotes[$0.symbol]?.changePct != nil }.sorted { lhs, rhs in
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
                .frame(width: 204)
                Spacer(minLength: 0)
                fwInput("名称或代码过滤", text: $watchlistQuery)
                    .textFieldStyle(FWTextFieldStyle())
                    .frame(width: 200)
                if marketStore.watchlistLoading {
                    ProgressView().controlSize(.small)
                }
                if !marketStore.watchlistMissing.isEmpty {
                    Text("\(marketStore.watchlistMissing.count) 只自选暂无行情").fwText(.detail).foregroundStyle(FWColors.warningText)
                }
            }
            if let error = marketStore.observatoryError, marketStore.watchlistQuotes.isEmpty {
                ErrorBanner(text: error) { Task { await marketStore.loadWatchlistEnrich(symbols: model.account.stocks.map(\.symbol)) } }
            } else if filteredWatchlist.isEmpty {
                Text("没有匹配的自选证券").fwText(.detail).foregroundStyle(FWColors.quiet)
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
                    Text(group.title).fwText(.cardTitle).foregroundStyle(FWColors.ink)
                    Text("\(group.quotedCount)/\(group.members.count) 有行情").fwText(.caption).foregroundStyle(FWColors.quiet)
                    Spacer()
                    if let avg = group.averageChangePct {
                        Text("自选均涨 \(Money.percent(avg))")
                            .fwText(.label)
                            .foregroundStyle(avg >= 0 ? FWColors.upText : FWColors.downText)
                    }
                    if let industry = group.industryChangePct {
                        Text("行业 \(Money.percent(industry))")
                            .fwText(.label)
                            .foregroundStyle(industry >= 0 ? FWColors.upText : FWColors.downText)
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
        [.entity("name", "证券", width: .flex(min: 172), sortType: .text, sortValue: { .text($0.name) }, { $0.name }, { $0.symbol.uppercased() })]
            + [
                FWTableColumn.number("price", "最新价", width: .flex(min: 118), sortType: .number,
                                     sortValue: { .numeric(marketStore.watchlistQuotes[$0.symbol]?.price) },
                                     { row in watchlistPrice(row) }),
                FWTableColumn.signed("changePct", "涨跌幅", width: .flex(min: 90), sortType: .number,
                                     { row in Money.percent(marketStore.watchlistQuotes[row.symbol]?.changePct) },
                                     sign: { row in marketStore.watchlistQuotes[row.symbol]?.changePct }),
                FWTableColumn.number("turnoverPct", "换手率", width: .flex(min: 80), sortType: .number,
                                     sortValue: { .numeric(marketStore.watchlistQuotes[$0.symbol]?.turnoverPct) },
                                     { row in marketStore.watchlistQuotes[row.symbol]?.turnoverPct.map { String(format: "%.2f%%", $0) } ?? "—" }),
                FWTableColumn.number("turnoverAmount", "成交额", width: .flex(min: 90), sortType: .number,
                                     sortValue: { .numeric(marketStore.watchlistQuotes[$0.symbol]?.turnoverAmount) },
                                     { row in Quantity.format(marketStore.watchlistQuotes[row.symbol]?.turnoverAmount) }),
                FWTableColumn.number("pe", "市盈率", width: .flex(min: 80), sortType: .number,
                                     sortValue: { .numeric(marketStore.watchlistQuotes[$0.symbol]?.pe) },
                                     { row in marketStore.watchlistQuotes[row.symbol]?.pe.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn(id: "actions", title: "操作", width: .fixed(76), alignment: .trailing) { row in
                    AnyView(Button("移除") {
                        Task { await model.removeWatch(symbol: row.symbol) }
                    }
                    .buttonStyle(.fwSecondary)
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
                    .fwText(.detail).foregroundStyle(FWColors.quiet)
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
        [.entity("name", "板块", width: .flex(min: 140), sortType: .text, sortValue: { $0.name.map(FWTableSortValue.text) ?? .none },
                 { $0.name ?? "—" },
                 { item in "\(Int(item.upCount ?? 0))/\(Int(item.memberCount ?? 0)) 上涨" })]
            + [
                FWTableColumn.signed("changePct", "今日涨跌幅", width: .flex(min: 90), sortType: .number,
                                     { item in Money.percent(item.changePct) }, sign: { $0.changePct }),
                FWTableColumn.signed("pct5d", "5日涨跌", width: .flex(min: 80), sortType: .number,
                                     { item in item.pct5d.map { Money.percent($0) } ?? "—" }, sign: { $0.pct5d }),
                FWTableColumn.number("turnoverAmount", "成交额", width: .flex(min: 90), sortType: .number, sortValue: { .numeric($0.turnoverAmount) },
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
                    .buttonStyle(.fwSecondary)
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
        [.entity("name", "证券", width: .flex(min: 150), sortType: .text, sortValue: { .text($0.name ?? $0.symbol) }, { $0.name ?? $0.symbol }, { $0.symbol.uppercased() })]
            + [
                FWTableColumn.number("price", "最新价", width: .flex(min: 80), sortType: .number, sortValue: { .numeric($0.price) },
                                     { row in row.price.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.signed("changePct", "涨跌幅", width: .flex(min: 80), sortType: .number,
                                     { row in Money.percent(row.changePct) }, sign: { $0.changePct }),
                FWTableColumn.number("turnoverPct", "换手率", width: .flex(min: 80), sortType: .number, sortValue: { .numeric($0.turnoverPct) },
                                     { row in row.turnoverPct.map { String(format: "%.2f%%", $0) } ?? "—" }),
                FWTableColumn.number("turnoverAmount", "成交额", width: .flex(min: 90), sortType: .number, sortValue: { .numeric($0.turnoverAmount) },
                                     { row in Quantity.format(row.turnoverAmount) }),
                FWTableColumn.number("relativeVolume", "量比", width: .flex(min: 70), sortType: .number, sortValue: { .numeric($0.relativeVolume) },
                                     { row in row.relativeVolume.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.number("pe", "市盈率", width: .flex(min: 70), sortType: .number, sortValue: { .numeric($0.pe) },
                                     { row in row.pe.map { String(format: "%.2f", $0) } ?? "—" }),
            ]
    }
}

struct IndexStripCell: View {
    let code: String
    let quote: Quote?
    let sharedStamp: Bool

    var rangeProgress: Double? {
        guard let quote, let low = quote.low, let high = quote.high, let price = quote.price,
              low.isFinite, high.isFinite, price.isFinite, high > low else { return nil }
        return min(1, max(0, (price - low) / (high - low)))
    }

    var body: some View {
        let tone = FWColors.change(quote?.changePct)
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(quote?.name ?? code.uppercased())
                    .fwText(.cardTitle).foregroundStyle(FWColors.ink).layoutPriority(1)
                Spacer(minLength: 0)
                if quote != nil {
                    Text(code.uppercased()).fwText(.caption).foregroundStyle(FWColors.quiet)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(quote?.price.map { String(format: "%.2f", $0) } ?? "—")
                    .fwText(.pageTitle).monospacedDigit().foregroundStyle(FWColors.ink)
                Spacer(minLength: 0)
                Text(Money.percent(quote?.changePct)).fwText(.label).monospacedDigit()
                    .foregroundStyle(tone)
            }
            GeometryReader { geometry in
                Capsule().fill(FWColors.track)
                if let progress = rangeProgress {
                    Capsule().fill(tone).frame(width: geometry.size.width * progress)
                }
            }
            .frame(height: 3)
            .help("现价在当日最低价和最高价之间的位置")
            if let quote, !sharedStamp {
                Text((quote.stale ? "快照 · " : "") + stripSourceLabel(quote.source))
                    .fwText(.caption).foregroundStyle(quote.stale ? FWColors.warningText : FWColors.quiet)
                Text(quote.asOf.isEmpty ? "时间未知" : quote.asOf)
                    .fwText(.caption).monospacedDigit().foregroundStyle(FWColors.quiet)
            } else if quote == nil {
                Text("等待报价").fwText(.detail).foregroundStyle(FWColors.quiet)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help([code.uppercased(), quote?.name, quote?.asOf, quote?.source].compactMap { $0 }.joined(separator: " · "))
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
                    .buttonStyle(.fwSecondary)
                    .controlSize(.small)
                if assetClass == "futures" {
                    Text("涨跌幅口径：较昨结算").fwText(.detail).foregroundStyle(FWColors.quiet)
                }
                Text("共 \(marketStore.assetListTotal) 条 · 第 \(offset / pageSize + 1) 页")
                    .fwText(.caption).foregroundStyle(FWColors.quiet)
            }
            if let note = marketStore.assetListNote, !note.isEmpty {
                Text(note).fwText(.detail).foregroundStyle(FWColors.warningText)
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
                    .buttonStyle(.fwSecondary)
                    .disabled(offset == 0 || marketStore.assetListLoading)
                Spacer()
                Button("下一页") { offset += pageSize; Task { await load() } }
                    .buttonStyle(.fwSecondary)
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
            .entity("name", assetClass == "futures" ? "合约" : "证券", width: .flex(min: 160), sortType: .text, sortValue: { .text($0.name ?? $0.symbol) }, { $0.name ?? $0.symbol }, { AssetFormat.displayCode($0.symbol) }),
            FWTableColumn.number("price", "最新价", width: .flex(min: 90), sortType: .number, sortValue: { .numeric($0.price) },
                                 { row in row.price.map { String(format: self.assetClass == "etf" ? "%.3f" : "%.2f", $0) } ?? "—" }),
            FWTableColumn.signed("changePct", "涨跌幅", width: .flex(min: 90), sortType: .number,
                                 { row in Money.percent(row.changePct) }, sign: { $0.changePct }),
        ]
        if assetClass == "futures" {
            return base + [
                FWTableColumn.number("volume", "成交量(手)", width: .flex(min: 100), sortType: .number, sortValue: { .numeric($0.volume) },
                                     { row in row.volume.map { Int64($0).formatted() } ?? "—" }),
                FWTableColumn.number("openInterest", "持仓量", width: .flex(min: 100), sortType: .number, sortValue: { .numeric($0.openInterest) },
                                     { row in row.openInterest.map { Int64($0).formatted() } ?? "—" }),
                FWTableColumn.number("prevSettle", "昨结算", width: .flex(min: 90), sortType: .number, sortValue: { .numeric($0.prevSettle ?? $0.previousClose) },
                                     { row in (row.prevSettle ?? row.previousClose).map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.number("turnoverAmount", "成交额", width: .flex(min: 90), sortType: .number, sortValue: { .numeric($0.turnoverAmount) },
                                     { row in Quantity.format(row.turnoverAmount) }),
            ]
        }
        return base + [
            FWTableColumn.text("categoryLabel", "分类", width: .flex(min: 100), sortType: .text,
                               sortValue: { $0.categoryLabel.map(FWTableSortValue.text) ?? .none }, { $0.categoryLabel ?? "—" }),
            FWTableColumn.number("turnoverAmount", "成交额", width: .flex(min: 90), sortType: .number, sortValue: { .numeric($0.turnoverAmount) },
                                 { row in Quantity.format(row.turnoverAmount) }),
            FWTableColumn.number("turnoverPct", "换手率", width: .flex(min: 80), sortType: .number, sortValue: { .numeric($0.turnoverPct) },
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
                .buttonStyle(.fwSecondary)
                .controlSize(.small)
        } else {
            Button("加自选") {
                Task { await model.addWatch(symbol: row.symbol, name: row.name ?? row.symbol, sector: tabLabel) }
            }
            .buttonStyle(.fwSecondary)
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
                fwInput("输入币种代码查询（如 BTC、ETH）", text: $query)
                    .textFieldStyle(FWTextFieldStyle())
                    .frame(width: 280)
                    .onSubmit(openQuery)
                Button("查询") { openQuery() }
                    .buttonStyle(.fwPrimary)
                Button("刷新") { Task { await marketStore.loadAssetList(assetClass: "crypto", category: "all", sort: "change_pct", offset: 0, limit: 50) } }
                    .buttonStyle(.fwSecondary)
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
            Text("不同数据源计价币可能为 USDT 或 USD，请以「计价币」列为准。").fwText(.detail).foregroundStyle(FWColors.quiet)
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
        [.entity("name", "币种", width: .flex(min: 140), sortType: .text, sortValue: { .text($0.name ?? $0.symbol) },
                 { $0.name ?? $0.symbol },
                 { row in AssetFormat.displayCode(row.symbol.replacingOccurrences(of: "CRYPTO:", with: "")) })]
            + [
                FWTableColumn.number("price", "最新价", width: .flex(min: 100), sortType: .number, sortValue: { .numeric($0.price) },
                                     { row in AssetFormat.price(row.price) }),
                FWTableColumn.signed("changePct", "24h涨跌", width: .flex(min: 90), sortType: .number,
                                     { row in Money.percent(row.changePct) }, sign: { $0.changePct }),
                FWTableColumn.number("high", "24h最高", width: .flex(min: 90), sortType: .number, sortValue: { .numeric($0.high) },
                                     { row in row.high.map { AssetFormat.price($0) } ?? "—" }),
                FWTableColumn.number("low", "24h最低", width: .flex(min: 90), sortType: .number, sortValue: { .numeric($0.low) },
                                     { row in row.low.map { AssetFormat.price($0) } ?? "—" }),
                FWTableColumn.number("turnoverAmount", "24h成交额", width: .flex(min: 100), sortType: .number, sortValue: { .numeric($0.turnoverAmount) },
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
            FWSection {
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
        [.entity("name", "商品", width: .flex(min: 140), sortType: .text, sortValue: { .text($0.name ?? $0.symbol) },
                 { $0.name ?? $0.symbol },
                 { row in AssetFormat.displayCode(row.instrument ?? row.symbol) })]
            + [
                FWTableColumn.number("price", "最新价", width: .flex(min: 90), sortType: .number, sortValue: { .numeric($0.price) },
                                     { row in row.price.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.signed("changePct", "涨跌幅", width: .flex(min: 90), sortType: .number,
                                     { row in Money.percent(row.changePct) }, sign: { $0.changePct }),
                FWTableColumn.number("high", "最高", width: .flex(min: 80), sortType: .number, sortValue: { .numeric($0.high) },
                                     { row in row.high.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.number("low", "最低", width: .flex(min: 80), sortType: .number, sortValue: { .numeric($0.low) },
                                     { row in row.low.map { String(format: "%.2f", $0) } ?? "—" }),
                FWTableColumn.number("previousClose", "昨收", width: .flex(min: 80), sortType: .number, sortValue: { .numeric($0.previousClose) },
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
                    .buttonStyle(.fwPrimary)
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
                    Text("内外盘联动差：\(String(format: "%.2f", spread)) 个百分点").fwText(.detail).foregroundStyle(FWColors.quiet)
                }
                if let note = detail.linkNote, !note.isEmpty {
                    Text(note).fwText(.detail).foregroundStyle(FWColors.quiet)
                }
            } else if selectedSymbol != nil {
                Text("该商品暂无联动数据。").fwText(.detail).foregroundStyle(FWColors.quiet)
            }
        }
    }

    var linkageColumns: [FWTableColumn<AssetLinkageLegDTO>] {
        let labelColumn: FWTableColumn<AssetLinkageLegDTO> = FWTableColumn.text("label", "区块", width: .flex(min: 140)) { leg in leg.label ?? leg.leg ?? "—" }
        let priceColumn: FWTableColumn<AssetLinkageLegDTO> = FWTableColumn.number("price", "最新价", width: .flex(min: 90), sortType: .number, sortValue: { .numeric($0.price) },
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
