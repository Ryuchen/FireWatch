import SwiftUI

private enum DSPageTab: String, CaseIterable, Identifiable {
    case providers, health, arbitration, coverage, calendar
    var id: String { rawValue }
    var title: String {
        switch self {
        case .providers: "服务商目录"
        case .health: "通道健康"
        case .arbitration: "实时仲裁"
        case .coverage: "仓库覆盖"
        case .calendar: "交易日历"
        }
    }
    var icon: String {
        switch self {
        case .providers: "lucide-layers"
        case .health: "lucide-heart-pulse"
        case .arbitration: "lucide-network"
        case .coverage: "lucide-database"
        case .calendar: "lucide-calendar-days"
        }
    }
}

struct DataSourcesView: View {
    @ObservedObject var model: AppModel
    @State private var warehouse: JSONValue?
    @State private var feeds: JSONValue?
    @State private var calendars: [String: JSONValue] = [:]
    @State private var loading = true
    @State private var error: String?
    @State private var tab: DSPageTab = .providers

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                HStack(alignment: .center) {
                    PageHeader(title: "数据源", subtitle: "行情通道能力、健康状态、实时仲裁与本地仓库覆盖")
                    Spacer()
                    HStack(spacing: FWSpacing.md) {
                        if loading { ProgressView().scaleEffect(0.7) }
                        Button { Task { await load() } } label: {
                            HStack(spacing: FWSpacing.xs) {
                                FWIcon("lucide-refresh-cw", size: 13)
                                Text(loading ? "刷新中…" : "刷新")
                            }
                        }
                        .buttonStyle(FWSecondaryButtonStyle())
                        .disabled(loading)
                    }
                }

                if let error { ErrorBanner(text: error) { Task { await load() } } }
                summaryStrip

                FWSegmentedControl(
                    options: DSPageTab.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                    selection: $tab
                )
                .frame(maxWidth: 680, alignment: .leading)

                if loading && warehouse == nil && feeds == nil {
                    GlassPanel { LoadingBlock(rows: 6) }
                } else {
                    tabContent
                }
            }
            .padding(.bottom, FWSpacing.xxl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task { await load() }
    }

    private var summaryStrip: some View {
        let healthRows = mergedHealthRows()
        let healthyCount = healthRows.filter { $0.ok }.count
        let agreements = feeds?["agreements"]?.arrayValue ?? []
        let agreeCount = agreements.filter { $0["state"]?.stringValue == "agree" }.count
        let divergedCount = (feeds?["diverged"]?.arrayValue ?? []).filter { $0.stringValue?.isEmpty == false }.count
        let symbolCount = warehouse?["symbols"]?.intValue ?? coverageBySymbol(warehouse?["coverage"]).count
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 4), spacing: FWSpacing.md) {
            DSSummaryCard(icon: "lucide-layers", title: "已接入服务商", value: "\(model.providers.count)", note: "公开能力与免费源一览")
            DSSummaryCard(icon: "lucide-heart-pulse", title: "通道健康", value: "\(healthyCount)/\(healthRows.count)", note: "正常通道 / 统计通道", tone: healthyCount > 0 ? FWColors.down : FWColors.warning)
            DSSummaryCard(icon: "lucide-network", title: "实时仲裁", value: "\(agreeCount) 一致", note: divergedCount > 0 ? "不一致 \(divergedCount) 个" : "暂无分歧标的", tone: divergedCount > 0 ? FWColors.up : FWColors.accent)
            DSSummaryCard(icon: "lucide-database", title: "本地仓库证券", value: "\(symbolCount)", note: "已收录 K 线覆盖", tone: FWColors.accent)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .providers:
            ProviderGridSection(providers: model.providers)
        case .health:
            ProviderHealthSection(warehouse: warehouse, feeds: feeds, rows: mergedHealthRows())
        case .arbitration:
            ArbitrationSection(feeds: feeds)
        case .coverage:
            CoverageSection(warehouse: warehouse)
        case .calendar:
            CalendarSection(calendars: calendars)
        }
    }

    private func mergedHealthRows() -> [DSHealthRow] {
        let health = warehouse?["health"]?.arrayValue ?? []
        let detail = feeds?["detail"]?.objectValue ?? [:]
        var seen = Set<String>()
        var result: [DSHealthRow] = []
        for item in health {
            guard let provider = item["provider"]?.stringValue else { continue }
            seen.insert(provider)
            result.append(DSHealthRow(item: item, missing: false))
        }
        for key in detail.keys.sorted() where !seen.contains(key) {
            result.append(DSHealthRow(provider: key, ok: false, errors: 0, lastOk: nil, lastError: nil, missing: false))
        }
        for provider in providerNames where !seen.contains(provider) {
            result.append(DSHealthRow(provider: provider, ok: false, errors: 0, lastOk: nil, lastError: nil, missing: true))
        }
        return result
    }

    func load() async {
        loading = true; error = nil
        do {
            async let warehouseReq = model.api.request("/api/market/warehouse")
            async let feedsReq = model.api.request("/api/market/feeds")
            async let providersReq = model.api.request("/api/market/providers")
            warehouse = try await warehouseReq
            feeds = try await feedsReq
            let providersValue = try await providersReq
            model.providers = providersValue["providers"]?.arrayValue?.compactMap(Provider.init(value:)) ?? []
            await loadCalendars()
        } catch { self.error = error.fireWatchMessage }
        loading = false
    }

    func loadCalendars() async {
        let window = coverageWindow(warehouse?["coverage"])
        guard window.start <= window.end else { return }
        let markets = ["CN", "HK", "US"]
        await withTaskGroup(of: (String, JSONValue?).self) { group in
            for market in markets {
                group.addTask {
                    do {
                        let value = try await self.model.api.request(
                            "/api/market/calendar/\(market)?start=\(window.start)&end=\(window.end)")
                        return (market, value)
                    } catch { return (market, nil) }
                }
            }
            for await (market, value) in group {
                if let value { calendars[market] = value }
            }
        }
    }
}

// MARK: - Summary & shared UI

private struct DSSummaryCard: View {
    let icon: String
    let title: String
    let value: String
    let note: String
    var tone: Color = FWColors.accent

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            HStack {
                Text(title).font(FWTypography.caption).foregroundStyle(FWColors.muted)
                Spacer()
                FWIcon(icon, size: 15).foregroundStyle(tone)
            }
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(FWColors.ink)
            Text(note).font(FWTypography.caption).foregroundStyle(FWColors.quiet)
        }
        .padding(FWLayout.cardPadding)
        .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.card).stroke(FWColors.border, lineWidth: 1))
    }
}

private struct DSBadge: View {
    let text: String
    var color: Color = FWColors.accent
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: FWRadius.pill))
        .foregroundStyle(color)
    }
}

private struct DSTableHeader: View {
    let columns: [(String, CGFloat)]
    var body: some View {
        HStack(spacing: FWSpacing.md) {
            ForEach(columns.indices, id: \.self) { i in
                Text(columns[i].0)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(FWColors.muted)
                    .frame(width: columns[i].1, alignment: .leading)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, FWSpacing.md)
        .padding(.vertical, FWSpacing.sm)
    }
}

private struct DSTableDivider: View {
    var body: some View { Rectangle().fill(FWColors.border).frame(height: 1) }
}

// MARK: - Providers

private struct ProviderGridSection: View {
    let providers: [Provider]

    var body: some View {
        if providers.isEmpty {
            GlassPanel { EmptyState(title: "暂无数据源", detail: "请确认后端服务已启动。", systemImage: "radio") }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: FWSpacing.lg)], alignment: .leading, spacing: FWSpacing.lg) {
                ForEach(providers) { provider in
                    ProviderCard(provider: provider)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
    }
}

private struct ProviderCard: View {
    let provider: Provider

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            HStack(alignment: .center, spacing: FWSpacing.sm) {
                Text(provider.name).font(FWTypography.sectionTitle).foregroundStyle(FWColors.ink)
                Spacer(minLength: 0)
                if provider.official {
                    HStack(spacing: 4) {
                        FWIcon("lucide-shield-check", size: 12)
                        Text("官方")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(FWColors.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(FWColors.accentDim, in: RoundedRectangle(cornerRadius: FWRadius.pill))
                } else if provider.requiresKey {
                    Badge(text: "需密钥", tone: FWColors.warning)
                } else {
                    Badge(text: "免费", tone: FWColors.down)
                }
            }

            HStack(spacing: FWSpacing.md) {
                Text(provider.license.isEmpty ? "许可未标注" : provider.license)
                    .font(FWTypography.caption).foregroundStyle(FWColors.muted)
                if provider.rateLimit > 0 {
                    Text("限速 \(String(format: "%g", provider.rateLimit)) 次/秒")
                        .font(FWTypography.caption.monospacedDigit()).foregroundStyle(FWColors.muted)
                }
            }

            DSTableDivider()

            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                Text("支持能力").font(.system(size: 11, weight: .medium)).foregroundStyle(FWColors.quiet)
                ForEach(provider.capabilities.prefix(5)) { capability in
                    HStack(spacing: FWSpacing.sm) {
                        FWIcon(capabilityIcon(capability.name), size: 12).foregroundStyle(FWColors.quiet)
                        Text(capabilityLabel(capability.name))
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(FWColors.ink)
                        Spacer(minLength: 0)
                        Text(capability.markets.isEmpty ? "通用" : capability.markets.joined(separator: " "))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(FWColors.muted)
                    }
                    .padding(.vertical, 2)
                }
                if provider.capabilities.count > 5 {
                    Text("+\(provider.capabilities.count - 5) 项能力").font(FWTypography.caption).foregroundStyle(FWColors.quiet)
                }
            }

            Spacer(minLength: 0)

            DSTableDivider()
            HStack(spacing: FWSpacing.xs) {
                FWIcon("lucide-key-round", size: 11).foregroundStyle(provider.requiresKey ? FWColors.warning : FWColors.quiet)
                Text(provider.requiresKey ? "需配置 API 密钥后使用" : "免密钥直接接入")
                    .font(FWTypography.caption).foregroundStyle(provider.requiresKey ? FWColors.warning : FWColors.muted)
            }
        }
        .padding(FWLayout.cardPadding)
        .frame(maxWidth: .infinity, minHeight: 260, maxHeight: .infinity, alignment: .topLeading)
        .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.card).stroke(FWColors.border, lineWidth: 1))
    }

    private func capabilityIcon(_ name: String) -> String {
        switch name {
        case "quote": "lucide-trending-up"
        case "bars": "lucide-activity"
        case "intraday": "lucide-clock"
        case "fundamentals": "lucide-file-text"
        case "disclosures": "lucide-file-text"
        case "pool": "lucide-layers"
        case "constituents": "lucide-layers"
        default: "lucide-activity"
        }
    }

    private func capabilityLabel(_ name: String) -> String {
        switch name {
        case "quote": "实时报价"
        case "bars": "历史 K 线"
        case "intraday": "分时数据"
        case "fundamentals": "基本面"
        case "disclosures": "公告披露"
        case "pool": "涨跌池"
        case "constituents": "指数成分"
        default: name
        }
    }
}

// MARK: - Health

private struct DSHealthRow {
    let provider: String
    let ok: Bool
    let errors: Int
    let lastOk: String?
    let lastError: String?
    let missing: Bool

    init(item: JSONValue, missing: Bool) {
        provider = item["provider"]?.stringValue ?? "—"
        ok = item["ok"]?.boolValue ?? false
        errors = item["errors"]?.intValue ?? 0
        lastOk = item["last_ok"]?.stringValue
        lastError = item["last_error"]?.stringValue
        self.missing = missing
    }

    init(provider: String, ok: Bool, errors: Int, lastOk: String?, lastError: String?, missing: Bool) {
        self.provider = provider; self.ok = ok; self.errors = errors
        self.lastOk = lastOk; self.lastError = lastError; self.missing = missing
    }
}

private struct ProviderHealthSection: View {
    let warehouse: JSONValue?
    let feeds: JSONValue?
    let rows: [DSHealthRow]

    private let columns: [(String, CGFloat)] = [("通道", 130.0), ("状态", 90.0), ("失败次数", 80.0), ("最近成功", 160.0)]

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "通道健康", subtitle: "本机仓库记录与实时仲裁延迟")
                if rows.isEmpty {
                    EmptyState(title: "暂无健康记录", detail: "刷新后从本机仓库读取通道状态。", systemImage: "radio")
                } else {
                    DSTableHeader(columns: columns)
                    ForEach(rows.indices, id: \.self) { idx in
                        let row = rows[idx]
                        let detail = feeds?["detail"]?.objectValue ?? [:]
                        let delays = providerDelays(detail, provider: row.provider)
                        VStack(spacing: 0) {
                            DSTableDivider()
                            HStack(spacing: FWSpacing.md) {
                                Text(providerLabel(row.provider)).font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink).frame(width: 130, alignment: .leading)
                                Group {
                                    if row.missing { DSBadge(text: "待核验", color: FWColors.muted) }
                                    else if row.ok { DSBadge(text: "正常", color: FWColors.down) }
                                    else { DSBadge(text: "异常", color: FWColors.up) }
                                }
                                .frame(width: 90, alignment: .leading)
                                Text("\(row.errors)").font(FWTypography.body.monospacedDigit()).foregroundStyle(row.errors > 0 ? FWColors.up : FWColors.muted).frame(width: 80, alignment: .leading)
                                Text(compactTime(row.lastOk)).font(FWTypography.caption.monospacedDigit()).foregroundStyle(FWColors.muted).frame(width: 160, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    if !delays.isEmpty { Text(delays).font(FWTypography.caption).foregroundStyle(FWColors.accent) }
                                    if let lastError = row.lastError, !row.ok {
                                        Text("最近错误：\(lastError)").font(FWTypography.caption).foregroundStyle(FWColors.up).lineLimit(2)
                                    } else if row.missing {
                                        Text("后端本轮没有该通道的健康记录").font(FWTypography.caption).foregroundStyle(FWColors.quiet)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, FWSpacing.md)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Arbitration

private struct ArbitrationSection: View {
    let feeds: JSONValue?

    private let columns: [(String, CGFloat)] = [("证券代码", 120.0), ("通道对", 220.0), ("状态", 110.0)]

    var rows: [JSONValue] {
        let agreements = feeds?["agreements"]?.arrayValue ?? []
        let detail = feeds?["detail"]?.objectValue ?? [:]
        var merged: [String: JSONValue] = [:]
        for item in agreements {
            if let symbol = item["symbol"]?.stringValue { merged[symbol] = item }
        }
        for (symbol, item) in detail { merged[symbol] = item }
        return merged.values.sorted { ($0["symbol"]?.stringValue ?? "") < ($1["symbol"]?.stringValue ?? "") }
    }

    var caption: String {
        let diverged = (feeds?["diverged"]?.arrayValue ?? []).filter { $0.stringValue?.isEmpty == false }.count
        return "本轮比对 \(rows.count) 个标的 · 分歧阈值 0.50% · 不一致 \(diverged) 个"
    }

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "实时通道仲裁", subtitle: caption)
                if rows.isEmpty {
                    EmptyState(title: "还没有比对记录", detail: "行情服务开始轮询后，这里会展示主备源差异。", systemImage: "activity")
                } else {
                    DSTableHeader(columns: columns)
                    ForEach(rows.indices, id: \.self) { idx in
                        let item = rows[idx]
                        let (label, color) = stateBadge(item)
                        VStack(spacing: 0) {
                            DSTableDivider()
                            HStack(spacing: FWSpacing.md) {
                                Text(item["symbol"]?.stringValue ?? "—").font(FWTypography.bodySemibold.monospacedDigit()).frame(width: 120, alignment: .leading)
                                Text(pairText(item)).font(FWTypography.body).foregroundStyle(FWColors.ink).frame(width: 220, alignment: .leading)
                                DSBadge(text: label, color: color).frame(width: 110, alignment: .leading)
                                Text(diffText(item)).font(FWTypography.body.monospacedDigit()).foregroundStyle(FWColors.muted)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, FWSpacing.md)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
    }

    private func pairText(_ item: JSONValue) -> String {
        let primary = providerLabel(item["primary"]?.stringValue ?? "—")
        if let secondary = item["secondary"]?.stringValue { return "\(primary) ↔ \(providerLabel(secondary))" }
        return primary
    }

    private func stateBadge(_ item: JSONValue) -> (String, Color) {
        switch item["state"]?.stringValue ?? "unknown" {
        case "agree": return ("一致", FWColors.down)
        case "diverge": return ("不一致", FWColors.up)
        case "single_channel": return ("单通道", FWColors.muted)
        case "unavailable": return ("备源不可用", FWColors.warning)
        default: return ("待核验", FWColors.muted)
        }
    }

    private func diffText(_ item: JSONValue) -> String {
        let state = item["state"]?.stringValue ?? ""
        if item["secondary"]?.stringValue != nil && state != "unavailable" {
            let diff = item["diff_pct"]?.doubleValue ?? 0
            return String(format: "差异 %.2f%%", diff)
        }
        return "—"
    }
}

// MARK: - Coverage

private struct CoverageSection: View {
    let warehouse: JSONValue?

    private let columns: [(String, CGFloat)] = [("证券代码", 100.0), ("状态", 90.0), ("前复权区间", 200.0), ("不复权区间", 200.0)]

    var entries: [JSONValue] { coverageBySymbol(warehouse?["coverage"]) }

    var caption: String {
        let count = warehouse?["symbols"]?.intValue ?? entries.count
        let window = coverageWindow(warehouse?["coverage"])
        return "已收录 \(count) 个证券 · 声明区间 \(window.start) → \(window.end)"
    }

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "本机仓库覆盖", subtitle: caption)
                if entries.isEmpty {
                    EmptyState(title: "仓库里没有 K 线记录", detail: "行情服务回填后，这里会展示每只证券的 raw/qfq 区间与最近同步时间。", systemImage: "inbox")
                } else {
                    DSTableHeader(columns: columns)
                    ForEach(entries.indices, id: \.self) { idx in
                        let entry = entries[idx]
                        let incomplete = coverageIncomplete(entry)
                        VStack(spacing: 0) {
                            DSTableDivider()
                            HStack(spacing: FWSpacing.md) {
                                Text(entry["symbol"]?.stringValue ?? "—").font(FWTypography.bodySemibold.monospacedDigit()).frame(width: 100, alignment: .leading)
                                DSBadge(text: incomplete ? "不完整" : "完整", color: incomplete ? FWColors.warning : FWColors.down).frame(width: 90, alignment: .leading)
                                Text(spanText(entry["qfq"])).font(FWTypography.caption.monospacedDigit()).frame(width: 200, alignment: .leading)
                                Text(spanText(entry["raw"])).font(FWTypography.caption.monospacedDigit()).frame(width: 200, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(providerLabel(entry["provider"]?.stringValue ?? "—")).font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                    Text("同步 \(compactTime(entry["synced_at"]?.stringValue))").font(.system(size: 10)).foregroundStyle(FWColors.quiet).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, FWSpacing.md)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
    }

    private func spanText(_ basis: JSONValue?) -> String {
        guard let basis else { return "缺失" }
        let first = String((basis["first"]?.stringValue ?? "—").prefix(10))
        let last = String((basis["last"]?.stringValue ?? "—").prefix(10))
        let rows = basis["rows"]?.intValue ?? 0
        return "\(first) → \(last) · \(rows)"
    }
}

// MARK: - Calendar

private struct CalendarSection: View {
    let calendars: [String: JSONValue]

    private let marketNames = ["CN": "A 股", "HK": "港股", "US": "美股"]

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "交易日历", subtitle: "本地 bar 存在即视为交易日")
                if calendars.isEmpty {
                    EmptyState(title: "暂无日历记录", detail: "刷新后读取 CN / HK / US 的交易日历与缺口。", systemImage: "calendar-days")
                } else {
                    ForEach(calendars.keys.sorted(), id: \.self) { market in
                        calendarCard(market: market, payload: calendars[market])
                    }
                }
            }
        }
    }

    private func calendarCard(market: String, payload: JSONValue?) -> some View {
        let info = calendarLine(payload, marketName: marketNames[market] ?? market)
        let hasGap = !info.holes.isEmpty
        return VStack(alignment: .leading, spacing: FWSpacing.sm) {
            HStack {
                Text(info.name).font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink)
                Spacer()
                if hasGap { DSBadge(text: info.wholeRange ? "历史未回填" : "存在缺口", color: FWColors.warning) }
                else { DSBadge(text: "无连续缺口", color: FWColors.down) }
            }
            Text(info.head.replacingOccurrences(of: "\(info.name) · ", with: "")).font(FWTypography.caption).foregroundStyle(FWColors.muted)
            if hasGap {
                Text(info.wholeRange ? "整段区间没有本地 bar：该市场历史未回填" : "缺口：\(info.holes.joined(separator: "；"))")
                    .font(FWTypography.caption).foregroundStyle(FWColors.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(FWSpacing.md)
        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.border, lineWidth: 1))
    }
}

func compactTime(_ raw: String?) -> String {
    guard let raw, !raw.isEmpty else { return "无记录" }
    return String(raw.prefix(16)).replacingOccurrences(of: "T", with: " ")
}

func providerLabel(_ provider: String) -> String {
    ["tencent": "腾讯财经", "sina": "新浪", "eastmoney": "东方财富", "yahoo": "Yahoo Finance",
     "edgar": "SEC EDGAR", "cninfo": "巨潮资讯", "warehouse": "本机仓库",
     "hkex": "披露易 HKEXnews", "csindex": "中证指数", "nasdaq": "Nasdaq"][provider] ?? provider
}

let providerNames = ["tencent", "sina", "eastmoney", "yahoo", "edgar", "cninfo", "warehouse", "hkex", "csindex", "nasdaq"]

func providerDelays(_ detail: [String: JSONValue], provider: String) -> String {
    var seen: [Double] = []
    for item in detail.values {
        guard let owner = item["secondary"]?.stringValue ?? item["primary"]?.stringValue, owner == provider,
              let delay = item["delay_seconds"]?.doubleValue, delay.isFinite else { continue }
        if !seen.contains(delay) { seen.append(delay) }
    }
    guard !seen.isEmpty else { return "" }
    return "声明延迟 " + seen.sorted().map { String(format: "%g 秒", $0) }.joined(separator: "、")
}

func coverageBySymbol(_ coverage: JSONValue?) -> [JSONValue] {
    guard let rows = coverage?.arrayValue else { return [] }
    var grouped: [String: [String: JSONValue]] = [:]
    for row in rows {
        guard let symbol = row["symbol"]?.stringValue else { continue }
        var entry = grouped[symbol] ?? [:]
        if let basis = row["basis"]?.stringValue, basis == "raw" || basis == "qfq" {
            entry[basis] = row
        }
        if let provider = row["provider"]?.stringValue { entry["provider"] = .text(provider) }
        if let synced = row["synced_at"]?.stringValue {
            if entry["synced_at"]?.stringValue.map({ synced > $0 }) ?? true { entry["synced_at"] = .text(synced) }
        }
        grouped[symbol] = entry
    }
    return grouped.sorted { $0.key < $1.key }.map { symbol, entry in
        .object(["symbol": .text(symbol), "raw": entry["raw"] ?? .null, "qfq": entry["qfq"] ?? .null,
                 "provider": entry["provider"] ?? .null, "synced_at": entry["synced_at"] ?? .null])
    }
}

func coverageWindow(_ coverage: JSONValue?) -> (start: String, end: String) {
    guard let rows = coverage?.arrayValue else {
        let end = ISO8601DateFormatter().string(from: Date()).prefix(10).description
        let start = Calendar.current.date(byAdding: .day, value: -90, to: Date())
        return (start.map { ISO8601DateFormatter().string(from: $0).prefix(10).description } ?? end, end)
    }
    var firsts: [String] = []
    var lasts: [String] = []
    for row in rows {
        if let first = row["first"]?.stringValue, !first.isEmpty { firsts.append(String(first.prefix(10))) }
        if let last = row["last"]?.stringValue, !last.isEmpty { lasts.append(String(last.prefix(10))) }
    }
    if firsts.isEmpty || lasts.isEmpty {
        let end = ISO8601DateFormatter().string(from: Date()).prefix(10).description
        let start = Calendar.current.date(byAdding: .day, value: -90, to: Date())
        return (start.map { ISO8601DateFormatter().string(from: $0).prefix(10).description } ?? end, end)
    }
    return (firsts.sorted().first!, lasts.sorted().last!)
}

func coverageLine(_ entry: JSONValue) -> String {
    func basisSpan(_ basis: JSONValue?, _ label: String) -> String {
        guard let basis else { return "\(label)缺失" }
        let first = basis["first"]?.stringValue ?? "—"
        let last = basis["last"]?.stringValue ?? "—"
        let rows = basis["rows"]?.intValue ?? 0
        return "\(label) \(first.prefix(10)) → \(last.prefix(10)) · \(rows) 根"
    }
    let raw = entry["raw"]
    let qfq = entry["qfq"]
    let provider = entry["provider"]?.stringValue ?? "—"
    let synced = entry["synced_at"]?.stringValue ?? "无记录"
    return "\(basisSpan(qfq, "前复权")) · \(basisSpan(raw, "不复权")) · \(providerLabel(provider)) · 最近同步 \(synced)"
}

func coverageIncomplete(_ entry: JSONValue) -> Bool {
    entry["qfq"]?.objectValue == nil || entry["raw"]?.objectValue == nil
}

func calendarLine(_ payload: JSONValue?, marketName: String) -> (name: String, head: String, holes: [String], wholeRange: Bool) {
    guard let payload else { return (marketName, "日历端点不可用", [], true) }
    let reference = payload["reference"]?.stringValue ?? "未命名"
    let start = payload["start"]?.stringValue ?? ""
    let end = payload["end"]?.stringValue ?? ""
    let openDays = payload["open_days"]?.arrayValue?.count ?? 0
    let holes = (payload["holes"]?.arrayValue ?? []).compactMap(holeLine)
    let head = "\(marketName) · 基准 \(reference) · 区间 \(start) → \(end) · 交易日 \(openDays)"
    return (marketName, head, holes, openDays == 0 && !holes.isEmpty)
}

func holeLine(_ hole: JSONValue) -> String? {
    let from = (hole.arrayValue?.first?.stringValue ?? hole["from"]?.stringValue)?.prefix(10).description
    let to = (hole.arrayValue?.last?.stringValue ?? hole["to"]?.stringValue)?.prefix(10).description
    guard let from, let to else { return nil }
    let days = tradedDays(from: from, to: to)
    return "\(from) → \(to)\(days > 0 ? " · \(days) 个工作日无 bar" : "")"
}

func tradedDays(from: String, to: String) -> Int {
    let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd"
    guard let start = formatter.date(from: from), let end = formatter.date(from: to) else { return 0 }
    var days = 0
    var cursor = start
    while cursor <= end {
        let weekday = Calendar.current.component(.weekday, from: cursor)
        if weekday >= 2 && weekday <= 6 { days += 1 }
        cursor = Calendar.current.date(byAdding: .day, value: 1, to: cursor) ?? end.addingTimeInterval(1)
    }
    return days
}


