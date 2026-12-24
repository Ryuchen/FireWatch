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
}

// MARK: - Intraday chart

struct IntradayChart: View {
    let points: [IntradayPoint]
    let prevClose: Double?
    let loading: Bool
    let error: String?
    let onRetry: () -> Void

    var body: some View {
        if loading && points.isEmpty {
            LoadingBlock(rows: 6).frame(maxWidth: .infinity, minHeight: 340)
        } else if error != nil && points.isEmpty {
            VStack(spacing: FWSpacing.md) {
                ErrorBanner(text: error ?? "分时数据加载失败") { onRetry() }
                Button("重试") { onRetry() }.buttonStyle(FWSecondaryButtonStyle())
            }
            .frame(maxWidth: .infinity, minHeight: 340)
        } else if points.isEmpty {
            EmptyState(title: "当前时段暂无分时数据", detail: "请切换周期或稍后重试。", systemImage: "chart.line.uptrend.xyaxis")
                .frame(maxWidth: .infinity, minHeight: 340)
        } else {
            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                Text("价格 / 均价").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                Chart {
                    ForEach(points) { point in
                        LineMark(x: .value("时间", point.shortTime), y: .value("价格", point.price))
                            .foregroundStyle(FWColors.accent)
                            .lineStyle(StrokeStyle(lineWidth: 1.6))
                        if let avg = point.avgPrice {
                            LineMark(x: .value("时间", point.shortTime), y: .value("均价", avg))
                                .foregroundStyle(FWColors.warning)
                                .lineStyle(StrokeStyle(lineWidth: 1))
                        }
                    }
                    if let prevClose, prevClose > 0 {
                        RuleMark(y: .value("昨收", prevClose))
                            .foregroundStyle(.secondary.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .annotation(position: .top, alignment: .leading) {
                                Text(String(format: "昨收 %.2f", prevClose)).font(FWTypography.caption).foregroundStyle(.secondary)
                            }
                    }
                }
                .chartYScale(domain: IntradayParsing.intradayYDomain(prevClose: prevClose, points: points))
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) }
                .frame(minHeight: 340)

                Chart {
                    ForEach(points) { point in
                        BarMark(x: .value("时间", point.shortTime), y: .value("成交量", point.volume ?? 0), width: .fixed(3))
                            .foregroundStyle((prevClose ?? 0) > 0 && point.price >= (prevClose ?? 0) ? FWColors.up.opacity(0.7) : FWColors.down.opacity(0.7))
                    }
                }
                .chartXAxis(.hidden)
                .frame(height: 100)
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
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "新闻")
                if loading {
                    LoadingBlock(rows: 5)
                } else if let error {
                    ErrorBanner(text: error) { onRetry() }
                } else if items.isEmpty {
                    Text("暂无新闻。").foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        ForEach(items.prefix(20)) { item in
                            HStack(alignment: .top, spacing: FWSpacing.md) {
                                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                    if let url = URL(string: item.url) {
                                        Link(item.title, destination: url)
                                    } else {
                                        Text(item.title).font(.callout)
                                    }
                                    HStack(spacing: FWSpacing.sm) {
                                        Text(item.date).font(.caption).foregroundStyle(.secondary)
                                        if let media = item.media { Text(media).font(.caption).foregroundStyle(.secondary) }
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
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: title)
                if loading {
                    LoadingBlock(rows: 4)
                } else if let error {
                    ErrorBanner(text: error) { onRetry() }
                } else if items.isEmpty {
                    Text("暂无\(title)数据。").foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        ForEach(items.prefix(20)) { item in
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

// MARK: - Research reports panel (A-share only)

struct ReportsPanel: View {
    let items: [IntelReportItemDTO]
    let loading: Bool
    let error: String?
    let onRetry: () -> Void

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "研报")
                if loading {
                    LoadingBlock(rows: 4)
                } else if let error {
                    ErrorBanner(text: error) { onRetry() }
                } else if items.isEmpty {
                    Text("暂无研报数据。").foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        ForEach(items.prefix(20)) { item in
                            HStack(alignment: .top, spacing: FWSpacing.lg) {
                                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                    if let url = item.url, let linkURL = URL(string: url) {
                                        Link(item.title, destination: linkURL).font(.callout)
                                    } else {
                                        Text(item.title).font(.callout)
                                    }
                                    Text([item.org, item.rating, item.researchers, item.date].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: FWSpacing.xs) {
                                    if let eps = item.epsThisYear?.double { Text("EPS 今年 \(String(format: "%.2f", eps))").font(.caption).foregroundStyle(.secondary) }
                                    if let eps = item.epsNextYear?.double { Text("EPS 明年 \(String(format: "%.2f", eps))").font(.caption).foregroundStyle(.secondary) }
                                    if let low = item.targetPriceLow?.double, let high = item.targetPriceHigh?.double {
                                        Text(String(format: "目标价 %.2f–%.2f", low, high)).font(.caption).foregroundStyle(.secondary)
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
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "分红送配")
                if loading {
                    LoadingBlock(rows: 4)
                } else if let error {
                    ErrorBanner(text: error) { onRetry() }
                } else if items.isEmpty {
                    Text("暂无分红送配记录。").foregroundStyle(.secondary)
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
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "主营构成")
                if loading {
                    LoadingBlock(rows: 4)
                } else if let error {
                    ErrorBanner(text: error) { onRetry() }
                } else if items.isEmpty {
                    Text("暂无主营构成数据。").foregroundStyle(.secondary)
                } else {
                    HStack(spacing: FWSpacing.lg) {
                        if !dates.isEmpty {
                            Text("报告期").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
                            FWDropdown(
                                selection: Binding(get: { selectedDate ?? dates.first ?? "" }, set: { onSelectDate($0) }),
                                options: dates.map { FWDropdownOption(value: $0, label: $0) },
                                minWidth: 120
                            )
                        }
                        Text("分类").font(FWTypography.captionMedium).foregroundStyle(FWColors.muted)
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