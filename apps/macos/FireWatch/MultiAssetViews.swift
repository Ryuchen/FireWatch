import SwiftUI

struct MultiAssetDetailView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var marketStore: MarketStore
    let route: AssetRoute
    @State private var period = "day"
    @State private var priceStudy: PriceStudy = .ma

    private var periods: [String] {
        switch route.assetClass {
        case "etf", "commodity": return ["day", "week", "month"]
        case "futures": return ["day", "m15", "m30", "m60"]
        case "crypto": return ["day", "15m", "1h", "4h"]
        default: return ["day"]
        }
    }

    private func periodLabel(_ p: String) -> String {
        switch p {
        case "day": return "日线"
        case "week": return "周线"
        case "month": return "月线"
        case "m15", "15m": return "15分钟"
        case "m30", "30m": return "30分钟"
        case "m60", "60m": return "60分钟"
        case "1h": return "1小时"
        case "4h": return "4小时"
        default: return p
        }
    }

    private var assetClassLabel: String {
        switch route.assetClass {
        case "etf": return "ETF"
        case "futures": return "期货"
        case "crypto": return "加密货币"
        case "commodity": return "大宗商品"
        default: return route.assetClass
        }
    }

    var body: some View {
        FWPage(
            title: marketStore.assetDetail?.name ?? route.symbol,
            subtitle: "\(AssetFormat.displayCode(route.symbol)) · \(assetClassLabel)详情",
            trailing: {
                if let asset = marketStore.assetDetail, asset.symbol == route.symbol {
                    let price = asset.quote?["price"]?.doubleValue.map { String($0) } ?? "—"
                    let text = "\(assetClassLabel) · \(route.symbol) · \(asset.name ?? "") · \(price) \(asset.currency ?? "币种未知") · 仅作市场背景"
                    DecisionCapture(symbol: "", origin: "多资产观测",
                        item: DecisionEvidence(kind: .gap, text: text, source: .background, key: route.symbol,
                            origin: asset.source ?? "来源未知", occurred: asset.asOf, known: Date().ISO8601Format()), title: "引用为背景")
                }
                Button {
                    model.assetRoute = nil
                } label: {
                    HStack(spacing: FWSpacing.xs) {
                        FWIcon("lucide-chevron-down", size: 12).rotationEffect(.degrees(90))
                        Text("返回观测台")
                    }
                }
                .buttonStyle(.fwSecondary)
            },
            content: {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    if let error = marketStore.assetDetailError {
                        ErrorBanner(text: error) { Task { await load() } }
                    }
                    quoteSummaryPanel
                    chartPanel
                    switch route.assetClass {
                    case "etf": etfPanels
                    case "futures": futuresPanels
                    case "crypto": cryptoPanels
                    case "commodity": commodityPanels
                    default: EmptyView()
                    }
                }
            }
        )
        .task(id: "\(route.symbol)-\(route.assetClass)") {
            if period != "day" { period = "day" }
            await load()
        }
        .onChange(of: period) { _, newPeriod in
            guard newPeriod != "day" else { return }
            Task { await marketStore.loadAssetBars(symbol: route.symbol, assetClass: route.assetClass, period: newPeriod) }
        }
    }

    func load() async {
        await marketStore.loadAssetDetail(symbol: route.symbol, assetClass: route.assetClass)
    }

    var quoteSummaryPanel: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "行情摘要", subtitle: marketStore.assetDetail?.asOf ?? "")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 4), spacing: FWSpacing.md) {
                    MetricView(label: "最新价", value: marketStore.assetDetail?.quote?["price"]?.doubleValue.map { AssetFormat.price($0) } ?? "—")
                    MetricView(label: "涨跌幅", value: Money.percent(marketStore.assetDetail?.quote?["change_pct"]?.doubleValue), tone: (marketStore.assetDetail?.quote?["change_pct"]?.doubleValue ?? 0) >= 0 ? FWColors.upText : FWColors.downText)
                    MetricView(label: "今开", value: marketStore.assetDetail?.quote?["open"]?.doubleValue.map { String(format: "%.2f", $0) } ?? "—")
                    MetricView(label: "最高", value: marketStore.assetDetail?.quote?["high"]?.doubleValue.map { String(format: "%.2f", $0) } ?? "—")
                    MetricView(label: "最低", value: marketStore.assetDetail?.quote?["low"]?.doubleValue.map { String(format: "%.2f", $0) } ?? "—")
                    MetricView(label: "昨收/昨结", value: marketStore.assetDetail?.quote?["previous_close"]?.doubleValue.map { String(format: "%.2f", $0) } ?? marketStore.assetDetail?.quote?["prev_settle"]?.doubleValue.map { String(format: "%.2f", $0) } ?? "—")
                    MetricView(label: "成交额", value: Quantity.format(marketStore.assetDetail?.quote?["turnover_amount"]?.doubleValue))
                    MetricView(label: "换手率", value: marketStore.assetDetail?.quote?["turnover_pct"]?.doubleValue.map { String(format: "%.2f%%", $0) } ?? "—")
                }
            }
        }
    }

    var chartPanel: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                HStack(spacing: FWSpacing.lg) {
                    Text("周期").fwText(.label).foregroundStyle(FWColors.muted)
                    FWSegmentedControl(
                        options: periods.map { FWSegmentedOption(value: $0, label: periodLabel($0)) },
                        selection: $period
                    )
                    .frame(maxWidth: 420, alignment: .leading)
                    Text("主图").fwText(.label).foregroundStyle(FWColors.muted)
                    FWSegmentedControl(
                        options: PriceStudy.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                        selection: $priceStudy
                    )
                    .frame(width: 300)
                    Spacer()
                }
                if marketStore.assetDetailLoading {
                    LoadingBlock(rows: 6).frame(maxWidth: .infinity, minHeight: 320)
                } else if marketStore.assetBars.isEmpty {
                    Text("暂无该周期行情数据。").foregroundStyle(FWColors.quiet).frame(maxWidth: .infinity, minHeight: 320)
                } else {
                    let displayed = Array(marketStore.assetBars.suffix(120))
                    CandlestickChart(bars: displayed, priceStudy: Indicators.priceStudy(bars: displayed, kind: priceStudy), lowerStudy: StudyResult(lines: [], bars: nil, bounds: nil, levels: []))
                        .frame(minHeight: 320)
                }
            }
        }
    }

    @ViewBuilder
    var etfPanels: some View {
        if let detail = marketStore.assetDetail {
            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "基金档案")
                    HStack(spacing: FWSpacing.sm) {
                        if let categoryLabel = detail.categoryLabel, !categoryLabel.isEmpty {
                            Badge(text: categoryLabel)
                        }
                        if let category = detail.category, !category.isEmpty {
                            Text("分类 \(category)").fwText(.detail).foregroundStyle(FWColors.quiet)
                        }
                        if let source = detail.source, !source.isEmpty {
                            Text("数据源 \(source)").fwText(.detail).foregroundStyle(FWColors.quiet)
                        }
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 4), spacing: FWSpacing.md) {
                        MetricView(label: "规模", value: detail.quote?["fund_size"]?.doubleValue.map { Quantity.format($0) } ?? "—")
                        MetricView(label: "跟踪指数", value: detail.quote?["tracking_index"]?.stringValue ?? "—")
                        MetricView(label: "溢价率", value: detail.quote?["premium_pct"]?.doubleValue.map { String(format: "%.2f%%", $0) } ?? "—")
                        MetricView(label: "管理费", value: detail.quote?["management_fee"]?.stringValue ?? "—")
                    }
                }
            }
            orderBookPanel
        }
    }

    @ViewBuilder
    var orderBookPanel: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "盘口档位")
                if let quote = marketStore.assetDetail?.quote,
                   let bid = quote["bid"]?.arrayValue?.compactMap(OrderBookLevel.init(value:)), !bid.isEmpty,
                   let ask = quote["ask"]?.arrayValue?.compactMap(OrderBookLevel.init(value:)), !ask.isEmpty {
                    OrderBookView(bid: bid, ask: ask, mainland: false)
                } else {
                    Text("该 ETF 暂无盘口档位数据。").fwText(.detail).foregroundStyle(FWColors.quiet)
                }
            }
        }
    }

    @ViewBuilder
    var futuresPanels: some View {
        if let detail = marketStore.assetDetail {
            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "合约信息", subtitle: AssetFormat.changeBasisLabel(detail.contract?.changeBasis))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 4), spacing: FWSpacing.md) {
                        MetricView(label: "合约", value: detail.contract?.instrument ?? "—")
                        MetricView(label: "交易所", value: detail.contract?.exchange ?? "—")
                        MetricView(label: "计价单位", value: detail.contract?.unitLabel ?? "—")
                        MetricView(label: "合约乘数", value: detail.contract?.multiplier.map { String(format: "%.2f", $0) } ?? "—")
                        MetricView(label: "昨结算", value: detail.contract?.prevSettle.map { String(format: "%.2f", $0) } ?? "—")
                        MetricView(label: "持仓量", value: detail.contract?.openInterest.map { Quantity.format($0) } ?? "—")
                        MetricView(label: "保证金", value: detail.contract?.margin.map { String(format: "%.2f%%", $0) } ?? "—")
                    }
                }
            }
            relatedPanel
        }
    }

    @ViewBuilder
    var relatedPanel: some View {
        if let related = marketStore.assetDetail?.related, !related.isEmpty {
            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "关联标的", subtitle: "点击跳转对应资产详情")
                    FWFlowLayout(spacing: FWSpacing.sm) {
                        ForEach(related) { item in
                            Button {
                                if item.assetClass == "equity" || item.assetClass == "index" {
                                    model.assetRoute = nil
                                    model.detailSymbol = item.symbol
                                } else {
                                    model.assetRoute = AssetRoute(symbol: item.symbol, assetClass: item.assetClass ?? "equity")
                                }
                            } label: {
                                HStack(spacing: FWSpacing.xs) {
                                    FWIcon("lucide-arrow-up-right", size: 10)
                                    Text(item.label ?? item.symbol).fwText(.label)
                                }
                                .padding(.horizontal, FWSpacing.sm)
                                .padding(.vertical, FWSpacing.xs)
                                .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.pill))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    var cryptoPanels: some View {
        if let detail = marketStore.assetDetail {
            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "多源行情对照", subtitle: "各数据源报价与中位数偏差")
                    FWDataTable(
                        columns: sourceColumns,
                        rows: detail.sourcesComparison ?? [],
                        emptyText: "暂无多源对照数据"
                    )
                    if let median = detail.quote?["median_price"]?.doubleValue {
                        Text("多源中位数 \(AssetFormat.price(median))，偏离超过阈值时请核对来源。").fwText(.detail).foregroundStyle(FWColors.quiet)
                    }
                }
            }
        }
    }

    var sourceColumns: [FWTableColumn<AssetSourceComparisonDTO>] {
        [.text("name", "数据源", width: .flex(min: 120)) { $0.name ?? $0.adapter ?? "—" }]
            + [
                FWTableColumn.number("price", "报价", width: .flex(min: 100), sortType: .number,
                                     { row in row.price.map { AssetFormat.price($0) } ?? "—" }),
                FWTableColumn.signed("changePct", "涨跌幅", width: .flex(min: 90), sortType: .number,
                                     { row in row.changePct.map { Money.percent($0) } ?? "—" }, sign: { $0.changePct }),
                FWTableColumn.text("quoteCurrency", "计价币", width: .fixed(80)) { $0.quoteCurrency ?? $0.currency ?? "—" },
                FWTableColumn.text("status", "状态", width: .fixed(140)) { row in
                    if row.available == true { return "正常" }
                    return row.reason ?? "该源暂不可用"
                },
            ]
    }

    @ViewBuilder
    var commodityPanels: some View {
        if let detail = marketStore.assetDetail {
            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "内外盘联动对照", subtitle: "国际基准 / 国内主力期货 / 相关主题 ETF")
                    FWDataTable(
                        columns: linkageColumns,
                        rows: detail.linkage ?? [],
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
                }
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
