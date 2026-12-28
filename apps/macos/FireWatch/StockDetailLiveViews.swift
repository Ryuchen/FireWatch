import SwiftUI
import Charts

// MARK: - Intraday model & pure helpers

struct IntradayPoint: Identifiable, Equatable {
    let time: String
    let dateLabel: String
    let shortTime: String
    let price: Double
    let avgPrice: Double?
    let volume: Double?

    var id: String { time }
}

enum IntradayParsing {
    static func parseIntradayPoints(from rows: [JSONValue]) -> [IntradayPoint] {
        var points: [IntradayPoint] = []
        for row in rows {
            guard let time = row["time"]?.stringValue, time.count >= 16 else { continue }
            guard let close = row["close"]?.doubleValue, close.isFinite else { continue }
            let dateLabel = String(time.prefix(10))
            let shortTime = String(time.dropFirst(11).prefix(5))
            let avg = row["avg_price"]?.doubleValue
            let volume = row["volume"]?.doubleValue
            points.append(IntradayPoint(time: time, dateLabel: dateLabel, shortTime: shortTime, price: close, avgPrice: avg, volume: volume))
        }
        return points
    }

    static func intradayYDomain(prevClose: Double?, points: [IntradayPoint]) -> ClosedRange<Double> {
        guard let prevClose, prevClose > 0, !points.isEmpty else {
            let prices = points.map(\.price)
            let minPrice = prices.min() ?? 0
            let maxPrice = prices.max() ?? 1
            let padding = Swift.max((maxPrice - minPrice) * 0.05, 0.01)
            return (minPrice - padding)...(maxPrice + padding)
        }
        var maxDev = 0.0
        for point in points {
            maxDev = max(maxDev, abs(point.price - prevClose))
            if let avg = point.avgPrice { maxDev = max(maxDev, abs(avg - prevClose)) }
        }
        let spread = max(prevClose * 0.003, maxDev * 1.08)
        return (prevClose - spread)...(prevClose + spread)
    }

    static func chartTickIndices(count: Int, desired: Int = 5) -> [Int] {
        guard count > 0, desired > 1 else { return count == 1 ? [0] : [] }
        if count <= desired { return Array(0..<count) }
        let raw = (0..<desired).map { Int(round(Double($0) * Double(count - 1) / Double(desired - 1))) }
        return Array(Set(raw)).sorted()
    }

    static func volumeAxisLabel(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        let a = abs(value)
        if a >= 100_000_000 { return String(format: "%.1f亿", value / 100_000_000) }
        if a >= 10_000 { return String(format: "%.0f万", value / 10_000) }
        return String(format: "%.0f", value)
    }

    static func tickTimeLabel(points: [IntradayPoint], index: Int, multiDay: Bool) -> String {
        guard points.indices.contains(index) else { return "" }
        let p = points[index]
        return multiDay ? String(p.dateLabel.suffix(5)) + " " + p.shortTime : p.shortTime
    }
}

func friendlySeriesSourceLabel(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty else { return nil }
    if raw.contains("gtimg.cn") { return "腾讯财经" }
    if raw.contains("sina") { return "新浪财经" }
    if raw.contains("eastmoney") { return "东方财富" }
    if raw.hasPrefix("http") { return URL(string: raw)?.host() ?? "行情源" }
    return raw
}

// MARK: - Intraday chart

struct IntradayChart: View {
    let points: [IntradayPoint]
    let prevClose: Double?
    let loading: Bool
    let error: String?
    let onRetry: () -> Void

    private var multiDay: Bool { Set(points.map(\.dateLabel)).count > 1 }

    var body: some View {
        if loading && points.isEmpty {
            LoadingBlock(rows: 6).frame(maxWidth: .infinity, minHeight: 340)
        } else if error != nil && points.isEmpty {
            ErrorBanner(text: error ?? "分时数据加载失败", retry: onRetry)
                .frame(maxWidth: .infinity, minHeight: 340)
        } else if points.isEmpty {
            EmptyState(title: "当前时段暂无分时数据", detail: "请切换周期或稍后重试。", systemImage: "chart.line.uptrend.xyaxis")
                .frame(maxWidth: .infinity, minHeight: 340)
        } else {
            let ticks = IntradayParsing.chartTickIndices(count: points.count, desired: 5)
            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                HStack(spacing: FWSpacing.lg) {
                    Text("价格").foregroundStyle(FWColors.research)
                    if points.contains(where: { $0.avgPrice != nil }) {
                        Text("均价").foregroundStyle(FWColors.warningText)
                    }
                    if let prevClose, prevClose > 0 {
                        Text("昨收 " + String(format: "%.2f", prevClose)).foregroundStyle(FWColors.quiet)
                    }
                }
                .fwText(.label).monospacedDigit()
                Chart {
                    ForEach(points.indices, id: \.self) { idx in
                        let point = points[idx]
                        LineMark(x: .value("序号", idx), y: .value("价格", point.price), series: .value("曲线", "价格"))
                            .foregroundStyle(FWColors.research)
                            .lineStyle(StrokeStyle(lineWidth: 1.6))
                        if let avg = point.avgPrice {
                            LineMark(x: .value("序号", idx), y: .value("均价", avg), series: .value("曲线", "均价"))
                                .foregroundStyle(FWColors.warningText)
                                .lineStyle(StrokeStyle(lineWidth: 1.1))
                        }
                    }
                    if let prevClose, prevClose > 0 {
                        RuleMark(y: .value("昨收", prevClose))
                            .foregroundStyle(FWColors.lighterBorder)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
                }
                .chartYScale(domain: IntradayParsing.intradayYDomain(prevClose: prevClose, points: points))
                .chartXAxis {
                    AxisMarks(values: ticks) { value in
                        AxisGridLine().foregroundStyle(FWColors.border.opacity(0.3))
                        AxisTick().foregroundStyle(FWColors.muted)
                        AxisValueLabel(IntradayParsing.tickTimeLabel(points: points, index: value.as(Int.self) ?? 0, multiDay: multiDay))
                            .font(FWTypography.caption.font).foregroundStyle(FWColors.quiet)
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
                .frame(minHeight: 300)

                Chart {
                    ForEach(points.indices, id: \.self) { idx in
                        let point = points[idx]
                        let ref = idx > 0 ? points[idx - 1].price : (prevClose ?? point.price)
                        BarMark(x: .value("序号", idx), y: .value("成交量", point.volume ?? 0), width: .fixed(2.5))
                            .foregroundStyle(point.price >= ref ? FWColors.up.opacity(0.75) : FWColors.down.opacity(0.75))
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine().foregroundStyle(FWColors.border.opacity(0.2))
                        AxisValueLabel {
                            if let d = value.as(Double.self) {
                                Text(IntradayParsing.volumeAxisLabel(d)).fwText(.caption).foregroundStyle(FWColors.quiet)
                            }
                        }
                    }
                }
                .frame(height: 92)
            }
        }
    }
}

// MARK: - News list panel

struct NewsListPanel: View {
    let items: [NewsItemDTO]
    let loading: Bool
    let error: String?
    let onRetry: () -> Void

    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "新闻")
                if loading {
                    LoadingBlock(rows: 5)
                } else if let error {
                    ErrorBanner(text: error) { onRetry() }
                } else if items.isEmpty {
                    Text("暂无新闻。").foregroundStyle(FWColors.quiet)
                } else {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        ForEach(items.prefix(20)) { item in
                            HStack(alignment: .top, spacing: FWSpacing.md) {
                                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                    if let url = URL(string: item.url) {
                                        Link(item.title, destination: url)
                                    } else {
                                        Text(item.title).fwText(.body)
                                    }
                                    HStack(spacing: FWSpacing.sm) {
                                        Text(item.date).fwText(.caption).foregroundStyle(FWColors.quiet)
                                        if let media = item.media { Text(media).fwText(.detail).foregroundStyle(FWColors.quiet) }
                                    }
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

// MARK: - Disclosures panel (latest + periodic reports)

struct DisclosuresPanel: View {
    let latest: [DisclosureItemDTO]
    let periodic: [DisclosureItemDTO]
    let loading: Bool
    let error: String?
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            disclosureGroup(title: "最新公告", items: latest)
            disclosureGroup(title: "定期财报", items: periodic)
        }
    }

    @ViewBuilder
    private func disclosureGroup(title: String, items: [DisclosureItemDTO]) -> some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: title)
                if loading {
                    LoadingBlock(rows: 4)
                } else if let error {
                    ErrorBanner(text: error) { onRetry() }
                } else if items.isEmpty {
                    Text("暂无\(title)数据。").foregroundStyle(FWColors.quiet)
                } else {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        ForEach(items.prefix(20)) { item in
                            HStack(alignment: .top, spacing: FWSpacing.md) {
                                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                    if let url = URL(string: item.url) {
                                        Link(item.title, destination: url)
                                    } else {
                                        Text(item.title).fwText(.body)
                                    }
                                    Text(item.date).fwText(.caption).foregroundStyle(FWColors.quiet)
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

// MARK: - Research reports panel (A-share only)

struct ReportsPanel: View {
    let items: [IntelReportItemDTO]
    let loading: Bool
    let error: String?
    let onRetry: () -> Void

    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "研报")
                if loading {
                    LoadingBlock(rows: 4)
                } else if let error {
                    ErrorBanner(text: error) { onRetry() }
                } else if items.isEmpty {
                    Text("暂无研报数据。").foregroundStyle(FWColors.quiet)
                } else {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        ForEach(items.prefix(20)) { item in
                            HStack(alignment: .top, spacing: FWSpacing.lg) {
                                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                    if let url = item.url, let linkURL = URL(string: url) {
                                        Link(item.title, destination: linkURL).fwText(.body)
                                    } else {
                                        Text(item.title).fwText(.body)
                                    }
                                    Text([item.org, item.rating, item.researchers, item.date].compactMap { $0 }.joined(separator: " · "))
                                        .fwText(.detail).foregroundStyle(FWColors.quiet)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: FWSpacing.xs) {
                                    if let eps = item.epsThisYear?.double { Text("EPS 今年 \(String(format: "%.2f", eps))").fwText(.detail).foregroundStyle(FWColors.quiet) }
                                    if let eps = item.epsNextYear?.double { Text("EPS 明年 \(String(format: "%.2f", eps))").fwText(.detail).foregroundStyle(FWColors.quiet) }
                                    if let low = item.targetPriceLow?.double, let high = item.targetPriceHigh?.double {
                                        Text(String(format: "目标价 %.2f–%.2f", low, high)).fwText(.detail).foregroundStyle(FWColors.quiet)
                                    }
                                }
                            }
                            Divider().opacity(0.5)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Dividends panel (A-share only)

struct DividendsPanel: View {
    let items: [IntelDividendItemDTO]
    let loading: Bool
    let error: String?
    let onRetry: () -> Void

    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "分红送配")
                if loading {
                    LoadingBlock(rows: 4)
                } else if let error {
                    ErrorBanner(text: error) { onRetry() }
                } else if items.isEmpty {
                    Text("暂无分红送配记录。").foregroundStyle(FWColors.quiet)
                } else {
                    FWDataTable(
                        columns: [
                            FWTableColumn.text("date", "报告期", width: .fixed(110)) { $0.date ?? "—" },
                            FWTableColumn.text("plan", "分红方案", width: .flex(min: 200)) { $0.plan ?? "—" },
                            FWTableColumn.text("recordDate", "股权登记日", width: .fixed(110)) { $0.recordDate ?? "—" },
                            FWTableColumn.text("exDate", "除权除息日", width: .fixed(110)) { $0.exDate ?? "—" },
                            FWTableColumn.text("progress", "进度", width: .fixed(90)) { $0.progress ?? "—" }
                        ],
                        rows: items,
                        emptyText: "暂无分红送配记录。"
                    )
                }
            }
        }
    }
}

// MARK: - Business composition panel (A-share only)

struct BusinessPanel: View {
    let items: [IntelBusinessItemDTO]
    let dates: [String]
    let selectedDate: String?
    let loading: Bool
    let error: String?
    let onRetry: () -> Void
    let onSelectDate: (String) -> Void

    @State private var categoryFilter: String = "全部"

    private var filteredItems: [IntelBusinessItemDTO] {
        if categoryFilter == "全部" { return items }
        return items.filter { $0.categoryLabel == categoryFilter }
    }

    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "主营构成")
                if loading {
                    LoadingBlock(rows: 4)
                } else if let error {
                    ErrorBanner(text: error) { onRetry() }
                } else if items.isEmpty {
                    Text("暂无主营构成数据。").foregroundStyle(FWColors.quiet)
                } else {
                    HStack(spacing: FWSpacing.lg) {
                        if !dates.isEmpty {
                            Text("报告期").fwText(.label).foregroundStyle(FWColors.muted)
                            FWDropdown(
                                selection: Binding(get: { selectedDate ?? dates.first ?? "" }, set: { onSelectDate($0) }),
                                options: dates.map { FWDropdownOption(value: $0, label: $0) },
                                minWidth: 120
                            )
                        }
                        Text("分类").fwText(.label).foregroundStyle(FWColors.muted)
                        FWSegmentedControl(
                            options: ["全部", "产品", "行业", "地区"].map { FWSegmentedOption(value: $0, label: $0) },
                            selection: $categoryFilter
                        )
                        .frame(width: 260)
                    }
                    FWDataTable(
                        columns: [
                            FWTableColumn.text("item", "项目", width: .flex(min: 140)) { $0.item ?? "—" },
                            FWTableColumn.text("categoryLabel", "分类", width: .fixed(90)) { $0.categoryLabel ?? "—" },
                            FWTableColumn.text("income", "主营收入", width: .fixed(110), alignment: .trailing) { Quantity.format($0.income?.double) },
                            FWTableColumn.text("incomeRatio", "收入占比", width: .fixed(90), alignment: .trailing) { $0.incomeRatioPct?.double.map { String(format: "%.2f%%", $0) } ?? "—" },
                            FWTableColumn.text("grossMargin", "毛利率", width: .fixed(90), alignment: .trailing) { $0.grossMarginPct?.double.map { String(format: "%.2f%%", $0) } ?? "—" }
                        ],
                        rows: filteredItems,
                        emptyText: "该分类暂无数据。"
                    )
                }
            }
        }
    }
}