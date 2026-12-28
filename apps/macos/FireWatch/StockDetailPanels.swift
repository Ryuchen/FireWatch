import SwiftUI
import Charts

struct FinancialsSection: View {
    let items: [FinancialItemDTO]

    private var latest: FinancialItemDTO? { items.first }

    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "财务数据", subtitle: sourceSubtitle)
                if let latest {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 3), spacing: FWSpacing.md) {
                        MetricView(label: "营业收入", value: Quantity.format(latest.revenue?.value))
                        MetricView(label: "营收同比", value: Money.percent(latest.revenueYoy?.value))
                        MetricView(label: "归母净利润", value: Quantity.format(latest.profit?.value))
                        MetricView(label: "净利润同比", value: Money.percent(latest.profitYoy?.value))
                        MetricView(label: "扣非归母净利润", value: Quantity.format(latest.adjustedProfit?.value))
                        MetricView(label: "基本每股收益", value: latest.eps?.value.map { String(format: "%.2f", $0) } ?? "—")
                        MetricView(label: "净资产收益率", value: latest.roe?.value.map { String(format: "%.2f%%", $0) } ?? "—")
                        MetricView(label: "毛利率", value: latest.grossMargin?.value.map { String(format: "%.2f%%", $0) } ?? "—")
                        MetricView(label: "资产负债率", value: latest.debtRatio?.value.map { String(format: "%.2f%%", $0) } ?? "—")
                        MetricView(label: "每股经营现金流", value: latest.cashPerShare?.value.map { String(format: "%.2f", $0) } ?? "—")
                    }
                    if items.count > 1 {
                        Text("各报告期指标").fwText(.cardTitle)
                        FinancialsTable(rows: items)
                    }
                } else {
                    Text("暂无财务数据。").foregroundStyle(FWColors.quiet)
                }
            }
        }
    }

    var sourceSubtitle: String? {
        let parts = [latest?.kind, latest?.published].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct FinancialsTable: View {
    let rows: [FinancialItemDTO]

    var body: some View {
        FWDataTable<FinancialItemDTO>(
            columns: columns,
            rows: Array(rows.prefix(12)),
            emptyText: "暂无财务数据"
        )
    }

    private var columns: [FWTableColumn<FinancialItemDTO>] {
        [
            FWTableColumn.text("date", "报告期末", width: .fixed(120)) { $0.date },
            FWTableColumn.text("kind", "报告", width: .fixed(112)) { $0.kind ?? "—" },
            FWTableColumn.text("published", "披露日期", width: .fixed(120)) { $0.published ?? "—" },
            FWTableColumn.number("revenue", "营业收入", width: .flex(min: 120)) { Quantity.format($0.revenue?.value) },
            FWTableColumn.number("profit", "净利润", width: .flex(min: 120)) { Quantity.format($0.profit?.value) }
        ]
    }
}

struct FlowSection: View {
    let items: [FlowItemDTO]

    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "资金流向", subtitle: subtitle)
                if let latest = items.first {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 3), spacing: FWSpacing.md) {
                        MetricView(label: "主力净额", value: signedAmount(latest.main?.value), tone: tone(latest.main?.value))
                        MetricView(label: "超大单净额", value: signedAmount(latest.extraLarge?.value), tone: tone(latest.extraLarge?.value))
                        MetricView(label: "大单净额", value: signedAmount(latest.large?.value), tone: tone(latest.large?.value))
                        MetricView(label: "中单净额", value: signedAmount(latest.medium?.value), tone: tone(latest.medium?.value))
                        MetricView(label: "小单净额", value: signedAmount(latest.small?.value), tone: tone(latest.small?.value))
                    }
                    FlowBarChart(items: Array(items.prefix(30).reversed()))
                    FlowDetailTable(items: items)
                } else {
                    Text("暂无资金流向数据。").foregroundStyle(FWColors.quiet)
                }
            }
        }
    }

    var subtitle: String? {
        guard let latest = items.first else { return nil }
        return "\(latest.date) · CNY · 主力净额为超大单与大单净额之和"
    }

    func signedAmount(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let sign = value > 0 ? "+" : ""
        return "\(sign)\(Quantity.format(value))"
    }

    func tone(_ value: Double?) -> Color? {
        guard let value, value.isFinite else { return nil }
        return value > 0 ? FWColors.upText : value < 0 ? FWColors.downText : nil
    }
}

struct FlowBarChart: View {
    let items: [FlowItemDTO]
    var body: some View {
        let max = max(1, items.compactMap { abs($0.main?.value ?? 0) }.max() ?? 1)
        Chart {
            ForEach(items) { row in
                let value = row.main?.value ?? 0
                BarMark(x: .value("日期", row.date), y: .value("主力净额", value / max))
                    .foregroundStyle(value >= 0 ? FWColors.upText : FWColors.downText)
            }
        }
        .frame(height: 120)
        .chartYAxis(.hidden)
        .chartXAxis(.hidden)
    }
}

struct FlowDetailTable: View {
    let items: [FlowItemDTO]

    var body: some View {
        FWDataTable<FlowItemDTO>(
            columns: columns,
            rows: Array(items.prefix(20)),
            emptyText: "暂无资金流向明细"
        )
    }

    private var columns: [FWTableColumn<FlowItemDTO>] {
        [
            FWTableColumn.text("date", "交易日", width: .fixed(100)) { $0.date },
            FWTableColumn.number("mainRatio", "主力净占比", width: .fixed(100)) { Money.percent($0.ratios?.main?.value) },
            FWTableColumn.signed("main", "主力净额", width: .flex(min: 120)) { signedAmount($0.main?.value) } sign: { $0.main?.value },
            FWTableColumn.signed("extraLarge", "超大单净额", width: .flex(min: 120)) { signedAmount($0.extraLarge?.value) } sign: { $0.extraLarge?.value }
        ]
    }

    func signedAmount(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let sign = value > 0 ? "+" : ""
        return "\(sign)\(Quantity.format(value))"
    }
}

struct HoldersSection: View {
    let counts: [HolderCountDTO]
    let history: [InstitutionalHistoryDTO]
    let positions: [HolderPositionDTO]
    let floatPositions: [FloatHolderDTO]
    let events: [HolderEventDTO]

    var hasData: Bool {
        !counts.isEmpty || !history.isEmpty || !positions.isEmpty || !floatPositions.isEmpty || !events.isEmpty
    }

    private var holderColumns: [FWTableColumn<HolderPositionDTO>] {
        [
            FWTableColumn.text("name", "股东", width: .flex(min: 140)) { $0.name },
            FWTableColumn.number("shares", "持股数", width: .flex(min: 110)) { Quantity.format($0.shares?.value) },
            FWTableColumn.number("ratio", "持股占比", width: .flex(min: 100)) { Money.percent($0.ratio?.value) },
            FWTableColumn.signed("change", "较上期变动", width: .flex(min: 110)) { Money.percent($0.change?.value) } sign: { $0.change?.value }
        ]
    }

    private var floatHolderColumns: [FWTableColumn<FloatHolderDTO>] {
        [
            FWTableColumn.text("name", "股东", width: .flex(min: 140)) { $0.name },
            FWTableColumn.number("shares", "持股数", width: .flex(min: 110)) { Quantity.format($0.shares?.value) },
            FWTableColumn.number("ratio", "持股占比", width: .flex(min: 100)) { Money.percent($0.ratio?.value) },
            FWTableColumn.signed("change", "较上期变动", width: .flex(min: 110)) { Money.percent($0.change?.value) } sign: { $0.change?.value }
        ]
    }

    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "股东持仓")
                if hasData {
                    if !counts.isEmpty {
                        SectionHeader(title: "股东户数", subtitle: "报告期末 \(counts.first?.date ?? "—")")
                        FWDataTable<HolderCountDTO>(
                            columns: [
                                FWTableColumn.text("date", "统计日期", width: .fixed(100)) { $0.date },
                                FWTableColumn.number("count", "股东户数", width: .flex(min: 100)) { "\( $0.count?.value ?? 0)" },
                                FWTableColumn.signed("changePct", "较上期", width: .flex(min: 100)) { Money.percent($0.changePct?.value) } sign: { $0.changePct?.value },
                                FWTableColumn.number("averageShares", "户均流通股", width: .flex(min: 120)) { Quantity.format($0.averageShares?.value) }
                            ],
                            rows: counts,
                            emptyText: "暂无股东户数数据"
                        )
                    }
                    if !history.isEmpty {
                        SectionHeader(title: "机构持股趋势")
                        FWDataTable<InstitutionalHistoryDTO>(
                            columns: [
                                FWTableColumn.text("date", "报告期末", width: .fixed(100)) { $0.date },
                                FWTableColumn.number("count", "机构家数", width: .flex(min: 90)) { "\($0.count?.value ?? 0)" },
                                FWTableColumn.number("shares", "合计股数", width: .flex(min: 110)) { Quantity.format($0.shares?.value) },
                                FWTableColumn.number("ratio", "占比", width: .flex(min: 90)) { Money.percent($0.ratio?.value) },
                                FWTableColumn.number("added", "增持机构", width: .flex(min: 90)) { "\($0.added?.value ?? 0)" },
                                FWTableColumn.number("reduced", "减持机构", width: .flex(min: 90)) { "\($0.reduced?.value ?? 0)" }
                            ],
                            rows: history,
                            emptyText: "暂无机构持股趋势数据"
                        )
                    }
                    if !positions.isEmpty {
                        SectionHeader(title: "十大股东", subtitle: "报告期末 \(positions.first?.date ?? "—")")
                        FWDataTable<HolderPositionDTO>(
                            columns: holderColumns,
                            rows: positions,
                            emptyText: "暂无十大股东数据"
                        )
                    }
                    if !floatPositions.isEmpty {
                        SectionHeader(title: "十大流通股东", subtitle: "报告期末 \(floatPositions.first?.date ?? "—")")
                        FWDataTable<FloatHolderDTO>(
                            columns: floatHolderColumns,
                            rows: floatPositions,
                            emptyText: "暂无十大流通股东数据"
                        )
                    }
                    if !events.isEmpty {
                        SectionHeader(title: "近期权益变动")
                        FWDataTable<HolderEventDTO>(
                            columns: [
                                FWTableColumn.text("date", "变动日期", width: .fixed(100)) { $0.date },
                                FWTableColumn.text("name", "披露人", width: .flex(min: 120)) { $0.name ?? "—" },
                                FWTableColumn.signed("change", "变动股数", width: .flex(min: 110)) { Quantity.format($0.change?.value) } sign: { $0.change?.value },
                                FWTableColumn.number("shares", "变动后股数", width: .flex(min: 110)) { Quantity.format($0.shares?.value) },
                                FWTableColumn.number("ratio", "变动后占比", width: .flex(min: 100)) { Money.percent($0.ratio?.value) },
                                FWTableColumn.text("note", "方向", width: .flex(min: 90)) { $0.note ?? "—" }
                            ],
                            rows: events,
                            emptyText: "暂无权益变动记录"
                        )
                    }
                } else {
                    Text("暂无股东持仓数据。").foregroundStyle(FWColors.quiet)
                }
            }
        }
    }
}

struct NewsSection: View {
    let items: [NewsItemDTO]

    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "公司新闻")
                if items.isEmpty {
                    Text("暂无公司新闻。").foregroundStyle(FWColors.quiet)
                } else {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        ForEach(Array(items.prefix(12))) { item in
                            HStack(alignment: .top, spacing: FWSpacing.md) {
                                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                    if let url = URL(string: item.url) {
                                        Link(item.title, destination: url)
                                            .fwText(.body)
                                    } else {
                                        Text(item.title).fwText(.body)
                                    }
                                    let meta = [item.date.isEmpty ? nil : String(item.date.prefix(16)), item.media].compactMap { $0 }.joined(separator: " · ")
                                    if !meta.isEmpty { Text(meta).fwText(.detail).foregroundStyle(FWColors.quiet) }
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

// 遗留动态点：factors 字典 key 由指标目录决定，无法静态建模，保留 JSONValue 动态渲染。
struct FactorSnapshotView: View {
    let value: JSONValue?
    let keys = ["ma5", "ma10", "ma20", "ema12", "ema26", "macd_dif", "macd_dea", "macd_hist", "rsi14",
        "kdj_k", "kdj_d", "kdj_j", "roc5", "roc20", "boll_middle", "boll_upper", "boll_lower", "atr14", "adx14", "rvol20"]
    var body: some View {
        let factors = value?["factors"]
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            if let source = value?["source"]?.stringValue {
                Text("日线 · \(value?["adjustment"]?.stringValue ?? "qfq") · \(source)").fwText(.detail).foregroundStyle(FWColors.quiet)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.sm), count: 2), spacing: FWSpacing.md) {
                ForEach(keys, id: \.self) { key in
                    MetricView(label: key.uppercased(), value: factors?[key]?.displayText ?? "—")
                }
            }
            if factors == nil { Text("正在计算因子快照…").foregroundStyle(FWColors.quiet) }
            DisclosureGroup("全部因子") { RecordInspector(value: factors) }
        }
    }
}

struct FundamentalView: View {
    let rows: [FundamentalRowDTO]
    var body: some View {
        Group {
            if rows.isEmpty {
                Text("该市场暂无可比财务指标。").foregroundStyle(FWColors.quiet)
            } else {
                ForEach(Array(rows.prefix(4))) { report in
                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                        HStack {
                            Text(report.period)
                            Spacer()
                            Text("营收 \(report.revenue?.value.map { Quantity.format($0) } ?? "—")")
                            Text("净利润 \(report.netProfit?.value.map { Quantity.format($0) } ?? "—")")
                        }
                        Text("ROE \(report.roe?.value.map { String(format: "%.2f", $0) } ?? "—")% · EPS \(report.eps?.value.map { String(format: "%.2f", $0) } ?? "—") · 毛利率 \(report.grossMargin?.value.map { String(format: "%.2f", $0) } ?? "—")%")
                            .fwText(.detail).foregroundStyle(FWColors.quiet)
                    }
                    .fwText(.body)
                }
            }
        }
    }
}
