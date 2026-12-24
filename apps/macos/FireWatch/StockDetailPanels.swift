import SwiftUI
import Charts

struct FinancialsSection: View {
    let items: [FinancialItemDTO]

    private var latest: FinancialItemDTO? { items.first }

    var body: some View {
        GlassPanel {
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
                        MetricView(label: "净资产收益率", value: Money.percent(latest.roe?.value))
                        MetricView(label: "毛利率", value: Money.percent(latest.grossMargin?.value))
                        MetricView(label: "资产负债率", value: Money.percent(latest.debtRatio?.value))
                        MetricView(label: "每股经营现金流", value: latest.cashPerShare?.value.map { String(format: "%.2f", $0) } ?? "—")
                    }
                    if items.count > 1 {
                        Text("各报告期指标").font(.headline)
                        FinancialsTable(rows: items)
                    }
                } else {
                    Text("暂无财务数据。").foregroundStyle(.secondary)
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
        VStack(spacing: 0) {
            HStack(spacing: FWSpacing.md) {
                Text("报告期末").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                Text("报告").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                Text("披露日期").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                Text("营业收入").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("净利润").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
            Divider()
            ForEach(Array(rows.prefix(12))) { row in
                HStack(spacing: FWSpacing.md) {
                    Text(row.date).font(.callout).monospacedDigit().frame(width: 90, alignment: .leading)
                    Text(row.kind ?? "—").font(.callout).frame(width: 70, alignment: .leading)
                    Text(row.published ?? "—").font(.callout).monospacedDigit().frame(width: 90, alignment: .leading)
                    Text(Quantity.format(row.revenue?.value)).font(.callout).monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(Quantity.format(row.profit?.value)).font(.callout).monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
                Divider().opacity(0.5)
            }
        }
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: FWRadius.control))
    }
}

struct FlowSection: View {
    let items: [FlowItemDTO]

    var body: some View {
        GlassPanel {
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
                    Text("暂无资金流向数据。").foregroundStyle(.secondary)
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
        return value > 0 ? FWColors.up : value < 0 ? FWColors.down : nil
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
                    .foregroundStyle(value >= 0 ? FWColors.up : FWColors.down)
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
        VStack(spacing: 0) {
            HStack(spacing: FWSpacing.md) {
                Text("交易日").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                Text("主力净占比").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                Text("主力净额").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("超大单净额").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
            Divider()
            ForEach(Array(items.prefix(20))) { row in
                HStack(spacing: FWSpacing.md) {
                    Text(row.date).font(.callout).monospacedDigit().frame(width: 90, alignment: .leading)
                    Text(Money.percent(row.ratios?.main?.value)).font(.callout).monospacedDigit().frame(width: 90, alignment: .leading)
                    Text(signedAmount(row.main?.value)).font(.callout).monospacedDigit()
                        .foregroundStyle(tone(row.main?.value) ?? .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(signedAmount(row.extraLarge?.value)).font(.callout).monospacedDigit()
                        .foregroundStyle(tone(row.extraLarge?.value) ?? .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
                Divider().opacity(0.5)
            }
        }
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: FWRadius.control))
    }

    func signedAmount(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let sign = value > 0 ? "+" : ""
        return "\(sign)\(Quantity.format(value))"
    }

    func tone(_ value: Double?) -> Color? {
        guard let value, value.isFinite else { return nil }
        return value > 0 ? FWColors.up : value < 0 ? FWColors.down : nil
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

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "股东持仓")
                if hasData {
                    if !counts.isEmpty {
                        SectionHeader(title: "股东户数", subtitle: "报告期末 \(counts.first?.date ?? "—")")
                        RecordTable(columns: [
                            RecordColumn(key: "date", title: "统计日期", width: 100),
                            RecordColumn(key: "count", title: "股东户数"),
                            RecordColumn(key: "change_pct", title: "较上期"),
                            RecordColumn(key: "average_shares", title: "户均流通股"),
                        ], rows: counts.map { .object([
                            "date": .text($0.date),
                            "count": .number(Double($0.count?.value ?? 0)),
                            "change_pct": .number($0.changePct?.value ?? 0),
                            "average_shares": .number($0.averageShares?.value ?? 0),
                        ]) })
                    }
                    if !history.isEmpty {
                        SectionHeader(title: "机构持股趋势")
                        RecordTable(columns: [
                            RecordColumn(key: "date", title: "报告期末", width: 100),
                            RecordColumn(key: "count", title: "机构家数"),
                            RecordColumn(key: "shares", title: "合计股数"),
                            RecordColumn(key: "ratio", title: "占比"),
                            RecordColumn(key: "added", title: "增持机构"),
                            RecordColumn(key: "reduced", title: "减持机构"),
                        ], rows: history.map { .object([
                            "date": .text($0.date),
                            "count": .number(Double($0.count?.value ?? 0)),
                            "shares": .number($0.shares?.value ?? 0),
                            "ratio": .number($0.ratio?.value ?? 0),
                            "added": .number(Double($0.added?.value ?? 0)),
                            "reduced": .number(Double($0.reduced?.value ?? 0)),
                        ]) })
                    }
                    if !positions.isEmpty {
                        SectionHeader(title: "十大股东", subtitle: "报告期末 \(positions.first?.date ?? "—")")
                        RecordTable(columns: [
                            RecordColumn(key: "name", title: "股东"),
                            RecordColumn(key: "shares", title: "持股数"),
                            RecordColumn(key: "ratio", title: "持股占比"),
                            RecordColumn(key: "change", title: "较上期变动"),
                        ], rows: positions.map { .object([
                            "name": .text($0.name),
                            "shares": .number($0.shares?.value ?? 0),
                            "ratio": .number($0.ratio?.value ?? 0),
                            "change": .number($0.change?.value ?? 0),
                        ]) })
                    }
                    if !floatPositions.isEmpty {
                        SectionHeader(title: "十大流通股东", subtitle: "报告期末 \(floatPositions.first?.date ?? "—")")
                        RecordTable(columns: [
                            RecordColumn(key: "name", title: "股东"),
                            RecordColumn(key: "shares", title: "持股数"),
                            RecordColumn(key: "ratio", title: "持股占比"),
                            RecordColumn(key: "change", title: "较上期变动"),
                        ], rows: floatPositions.map { .object([
                            "name": .text($0.name),
                            "shares": .number($0.shares?.value ?? 0),
                            "ratio": .number($0.ratio?.value ?? 0),
                            "change": .number($0.change?.value ?? 0),
                        ]) })
                    }
                    if !events.isEmpty {
                        SectionHeader(title: "近期权益变动")
                        RecordTable(columns: [
                            RecordColumn(key: "date", title: "变动日期", width: 100),
                            RecordColumn(key: "name", title: "披露人"),
                            RecordColumn(key: "change", title: "变动股数"),
                            RecordColumn(key: "shares", title: "变动后股数"),
                            RecordColumn(key: "ratio", title: "变动后占比"),
                            RecordColumn(key: "note", title: "方向"),
                        ], rows: events.map { .object([
                            "date": .text($0.date),
                            "name": .text($0.name ?? "—"),
                            "change": .number($0.change?.value ?? 0),
                            "shares": .number($0.shares?.value ?? 0),
                            "ratio": .number($0.ratio?.value ?? 0),
                            "note": .text($0.note ?? "—"),
                        ]) })
                    }
                } else {
                    Text("暂无股东持仓数据。").foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct NewsSection: View {
    let items: [NewsItemDTO]

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "公司新闻")
                if items.isEmpty {
                    Text("暂无公司新闻。").foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        ForEach(Array(items.prefix(12))) { item in
                            HStack(alignment: .top, spacing: FWSpacing.md) {
                                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                    if let url = URL(string: item.url) {
                                        Link(item.title, destination: url)
                                            .font(.callout)
                                    } else {
                                        Text(item.title).font(.callout)
                                    }
                                    let meta = [item.date.isEmpty ? nil : String(item.date.prefix(16)), item.media].compactMap { $0 }.joined(separator: " · ")
                                    if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(.secondary) }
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

// 遗留动态点：factors 字典 key 由后端动态下发，无法静态建模，保留 JSONValue 动态渲染。
struct FactorSnapshotView: View {
    let value: JSONValue?
    let keys = ["ma5", "ma10", "ma20", "ema12", "ema26", "macd_dif", "macd_dea", "macd_hist", "rsi14",
        "kdj_k", "kdj_d", "kdj_j", "roc5", "roc20", "boll_middle", "boll_upper", "boll_lower", "atr14", "adx14", "rvol20"]
    var body: some View {
        let factors = value?["factors"]
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            if let source = value?["source"]?.stringValue {
                Text("日线 · \(value?["adjustment"]?.stringValue ?? "qfq") · \(source)").font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.sm), count: 2), spacing: FWSpacing.md) {
                ForEach(keys, id: \.self) { key in
                    MetricView(label: key.uppercased(), value: factors?[key]?.displayText ?? "—")
                }
            }
            if factors == nil { Text("正在计算因子快照…").foregroundStyle(.secondary) }
            DisclosureGroup("全部因子") { RecordInspector(value: factors) }
        }
    }
}

struct FundamentalView: View {
    let rows: [FundamentalRowDTO]
    var body: some View {
        Group {
            if rows.isEmpty {
                Text("该市场暂无可比财务指标。").foregroundStyle(.secondary)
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
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
        }
    }
}