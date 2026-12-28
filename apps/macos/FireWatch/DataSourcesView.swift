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
}

struct DataSourcesView: View {
    @ObservedObject var model: AppModel
    @State private var warehouse: WarehouseDTO?
    @State private var feeds: FeedsDTO?
    @State private var calendars: [String: CalendarDTO] = [:]
    @State private var loading = true
    @State private var error: String?
    @State private var tab: DSPageTab = .providers

    var body: some View {
        FWPage(
            title: "数据源",
            subtitle: "行情通道能力、健康状态、实时仲裁与本地仓库覆盖",
            trailing: {
                HStack(spacing: 12) {
                    if loading { ProgressView().scaleEffect(0.7).frame(width: 16, height: 16) }
                    Button { Task { await load() } } label: {
                        HStack(spacing: 6) {
                            FWIcon("lucide-rotate-ccw", size: 14)
                            Text(loading ? "刷新中…" : "刷新")
                        }
                    }
                    .buttonStyle(.fwSecondary)
                    .disabled(loading)
                }
            },
            bar: {
                FWSegmentedControl(
                    options: DSPageTab.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                    selection: $tab
                )
                .frame(maxWidth: 504, alignment: .leading)
            },
            content: {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                summaryStrip
                if loading && warehouse == nil && feeds == nil {
                    FWSection { LoadingBlock(rows: 6) }
                } else {
                    tabContent
                }
            }
        )
        .task { await load() }
    }

    private var summaryStrip: some View {
        let healthRows = mergedHealthRows(warehouse: warehouse, providers: model.providers.map(\.id))
        let healthyCount = healthRows.filter { !$0.missing && $0.ok }.count
        let arb = arbitrationSummary(warehouse: warehouse, feeds: feeds)
        let symbolCount = warehouse?.symbols?.int ?? coverageBySymbol(warehouse?.coverage).count
        let initial = loading && warehouse == nil && feeds == nil
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 16), count: 4), spacing: 16) {
            FWSummary(icon: "lucide-layers", title: "已接入服务商",
                          value: initial ? "—" : "\(model.providers.count)", note: "公开能力与免费源一览")
            FWSummary(icon: "lucide-heart-pulse", title: "通道健康",
                          value: initial ? "—" : "\(healthyCount)/\(healthRows.count)", note: "正常通道 / 统计通道",
                          tone: healthyCount > 0 ? FWColors.downText : FWColors.warningText)
            FWSummary(icon: "lucide-network", title: "实时仲裁",
                          value: initial ? "—" : "\(arb.agreeCount) 一致",
                          note: arb.divergedCount > 0 ? "不一致 \(arb.divergedCount) 个" : "暂无分歧标的",
                          tone: arb.divergedCount > 0 ? FWColors.errorText : FWColors.accent)
            FWSummary(icon: "lucide-database", title: "本地仓库证券",
                          value: initial ? "—" : "\(symbolCount)", note: "已收录 K 线覆盖", tone: FWColors.accent)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .providers:
            ProviderGridSection(providers: model.providers)
        case .health:
            ProviderHealthSection(feeds: feeds, rows: mergedHealthRows(warehouse: warehouse, providers: model.providers.map(\.id)))
        case .arbitration:
            ArbitrationSection(summary: arbitrationSummary(warehouse: warehouse, feeds: feeds))
        case .coverage:
            CoverageSection(warehouse: warehouse)
        case .calendar:
            CalendarSection(calendars: calendars)
        }
    }

    func load() async {
        loading = true; error = nil
        do {
            async let warehouseReq: WarehouseDTO = model.api.requestCodable("/api/market/warehouse")
            async let feedsReq: FeedsDTO = model.api.requestCodable("/api/market/feeds")
            warehouse = try await warehouseReq
            feeds = try await feedsReq
            await model.loadProviders()
            await loadCalendars()
        } catch { self.error = error.fireWatchMessage }
        loading = false
    }

    func loadCalendars() async {
        let window = coverageWindow(warehouse?.coverage)
        guard window.start <= window.end else { return }
        let markets = ["CN", "HK", "US"]
        await withTaskGroup(of: (String, CalendarDTO?).self) { group in
            for market in markets {
                group.addTask {
                    do {
                        let value: CalendarDTO = try await self.model.api.requestCodable(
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

// MARK: - Pure data mapping

struct DSHealthRow {
    let provider: String
    let ok: Bool
    let errors: Int
    let lastOk: String?
    let lastError: String?
    let missing: Bool

    init(item: ProviderHealthDTO, missing: Bool) {
        provider = item.provider
        ok = item.ok ?? false
        errors = item.errors?.int ?? 0
        lastOk = item.lastOk
        lastError = item.lastError
        self.missing = missing
    }

    init(provider: String, ok: Bool, errors: Int, lastOk: String?, lastError: String?, missing: Bool) {
        self.provider = provider; self.ok = ok; self.errors = errors
        self.lastOk = lastOk; self.lastError = lastError; self.missing = missing
    }
}

func mergedHealthRows(warehouse: WarehouseDTO?, providers:[String] = []) -> [DSHealthRow] {
    let health = warehouse?.health ?? []
    var byProvider: [String: ProviderHealthDTO] = [:]
    var orderedNames = providers.isEmpty ? providerNames : providers
    for item in health {
        let name = item.provider
        if byProvider[name] == nil { byProvider[name] = item }
        if !orderedNames.contains(name) { orderedNames.append(name) }
    }
    return orderedNames.map { name in
        guard let item = byProvider[name] else {
            return DSHealthRow(provider: name, ok: false, errors: 0, lastOk: nil, lastError: nil, missing: true)
        }
        return DSHealthRow(item: item, missing: false)
    }
}

struct DSArbRow {
    let symbol: String
    let primary: String?
    let secondary: String?
    let diffPct: Double?
    let state: String
}

extension DSHealthRow: Identifiable {
    var id: String { provider }
}

extension DSArbRow: Identifiable {
    var id: String { "\(symbol)-\(state)" }
}

extension CoverageEntry: Identifiable {
    var id: String { symbol }
}

struct DSArbitrationSummary {
    let rows: [DSArbRow]
    let agreeCount: Int
    let divergedCount: Int
    let caption: String
}

func arbitrationSummary(warehouse: WarehouseDTO?, feeds: FeedsDTO?) -> DSArbitrationSummary {
    var merged: [String: DSArbRow] = [:]
    for item in warehouse?.agreements ?? [] {
        guard !item.symbol.isEmpty else { continue }
        merged[item.symbol] = DSArbRow(symbol: item.symbol, primary: item.primary,
                                  secondary: item.secondary,
                                  diffPct: item.diffPct?.value,
                                  state: item.state ?? "unknown")
    }
    for (symbol, item) in feeds?.detail ?? [:] where !symbol.isEmpty {
        merged[symbol] = DSArbRow(symbol: symbol, primary: item.primary,
                                  secondary: item.secondary,
                                  diffPct: item.diffPct?.value,
                                  state: item.state ?? "unknown")
    }
    let rows = merged.values.sorted { $0.symbol < $1.symbol }
    let divergedCount = (feeds?.diverged ?? []).filter { !$0.isEmpty }.count
    let agreeCount = rows.filter { $0.state == "agree" }.count
    let caption = feeds != nil
        ? "本轮比对 \(rows.count) 个标的 · 分歧阈值 0.50% · 不一致 \(divergedCount) 个"
        : "实时通道端点不可用 · 未读取本轮仲裁"
    return DSArbitrationSummary(rows: rows, agreeCount: agreeCount, divergedCount: divergedCount, caption: caption)
}

func dsArbStateMeta(_ row: DSArbRow) -> (label: String, color: Color) {
    if row.state == "unavailable" { return ("备源不可用", FWColors.warningText) }
    if row.state == "single_channel" || row.secondary == nil { return ("只有单通道", FWColors.muted) }
    switch row.state {
    case "agree": return ("一致", FWColors.downText)
    case "diverge": return ("不一致", FWColors.errorText)
    default: return ("待核验", FWColors.muted)
    }
}

func dsArbPairText(_ row: DSArbRow) -> String {
    let primary = providerLabel(row.primary ?? "未知通道")
    if let secondary = row.secondary, !secondary.isEmpty {
        return "\(primary) ↔ \(providerLabel(secondary))"
    }
    return primary
}

func dsArbDiffText(_ row: DSArbRow) -> String {
    if row.secondary != nil, !row.secondary!.isEmpty, row.state != "unavailable" {
        return String(format: "差异 %.2f%%", row.diffPct ?? 0)
    }
    return "—"
}

// MARK: - Shared UI pieces

private struct DSBadge: View {
    let text: String
    var color: Color = FWColors.accentText
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).fwText(.label).lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: FWRadius.pill, style: .continuous))
        .foregroundStyle(color)
    }
}

private struct DSTableDivider: View {
    var body: some View { Rectangle().fill(FWColors.border).frame(height: 1) }
}

private struct DSEmptyText: View {
    let text: String
    var body: some View {
        Text(text)
            .fwText(.detail)
            .foregroundStyle(FWColors.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(24)
    }
}

// MARK: - Providers

private struct ProviderGridSection: View {
    let providers: [Provider]

    var body: some View {
        if providers.isEmpty {
            DSEmptyText(text: "暂无服务商目录记录。")
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], alignment: .leading, spacing: 16) {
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

    private var metaText: String {
        let license = provider.license.isEmpty ? "许可未标注" : provider.license
        return provider.rateLimit > 0 ? "\(license) · 限速 \(String(format: "%g", provider.rateLimit)) 次/秒" : license
    }

    private var badgeInfo: (text: String, color: Color) {
        if provider.official { return ("官方", FWColors.accentText) }
        if provider.requiresKey { return ("需密钥", FWColors.warningText) }
        return ("免费", FWColors.downText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text(provider.name).fwText(.sectionTitle).foregroundStyle(FWColors.ink)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                DSBadge(text: badgeInfo.text, color: badgeInfo.color)
            }

            Text(metaText)
                .fwText(.detail).foregroundStyle(FWColors.quiet)
                .fixedSize(horizontal: false, vertical: true)

            DSTableDivider()

            VStack(alignment: .leading, spacing: 6) {
                Text("支持能力").fwText(.label).foregroundStyle(FWColors.muted)
                    .frame(height: 14, alignment: .leading)
                ForEach(provider.capabilities.prefix(5)) { capability in
                    HStack(spacing: 8) {
                        FWIcon(capabilityIcon(capability.name), size: 12).foregroundStyle(FWColors.quiet)
                            .frame(width: 12, height: 12)
                        Text(capabilityLabel(capability.name))
                            .fwText(.cardTitle).foregroundStyle(FWColors.ink).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(capability.markets.isEmpty ? "通用" : capability.markets.joined(separator: " "))
                            .fwText(.caption).monospacedDigit()
                            .foregroundStyle(FWColors.muted).lineLimit(1)
                    }
                    .frame(height: 20)
                }
                if provider.capabilities.count > 5 {
                    Text("+\(provider.capabilities.count - 5) 项能力")
                        .fwText(.caption).foregroundStyle(FWColors.quiet).lineLimit(1)
                }
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 10) {
                DSTableDivider()
                HStack(spacing: 4) {
                    FWIcon("lucide-key-round", size: 12).foregroundStyle(FWColors.quiet)
                        .frame(width: 12, height: 12)
                    Text(provider.requiresKey ? "需配置 API 密钥后使用" : "免密钥直接接入")
                        .fwText(.detail)
                        .foregroundStyle(provider.requiresKey ? FWColors.warningText : FWColors.muted)
                        .lineLimit(1)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 260, maxHeight: .infinity, alignment: .topLeading)
        .background(FWColors.canvas, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous).stroke(FWColors.border, lineWidth: 1))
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

private struct ProviderHealthSection: View {
    let feeds: FeedsDTO?
    let rows: [DSHealthRow]

    var body: some View {
        FWSection {
            SectionHeader(title: "通道健康", subtitle: "本机仓库记录与实时仲裁延迟")
            FWDataTable<DSHealthRow>(
                columns: healthColumns,
                rows: rows,
                emptyText: "暂无健康记录 · 点上方「刷新」重新核验。"
            )
        }
    }

    private var healthColumns: [FWTableColumn<DSHealthRow>] {
        [
            FWTableColumn.text("provider", "通道", width: .fixed(130)) { row in providerLabel(row.provider) },
            FWTableColumn(id: "state", title: "状态", width: .fixed(90), alignment: .leading) { row in
                AnyView(Group {
                    if row.missing { DSBadge(text: "待核验", color: FWColors.muted) }
                    else if row.ok { DSBadge(text: "正常", color: FWColors.downText) }
                    else { DSBadge(text: "异常", color: FWColors.errorText) }
                })
            },
            FWTableColumn.number("errors", "失败次数", width: .fixed(80)) { row in "\(row.errors)" },
            FWTableColumn.text("lastOk", "最近成功", width: .fixed(160)) { row in compactTime(row.lastOk) },
            FWTableColumn(id: "detail", title: "详情 / 声明延迟", width: .flex(min: 200), alignment: .leading) { row in
                let detail = feeds?.detail ?? [:]
                let delays = providerDelays(detail, provider: row.provider)
                return AnyView(VStack(alignment: .leading, spacing: 2) {
                    if !delays.isEmpty {
                        Text(delays).fwText(.detail).foregroundStyle(FWColors.accentText).fixedSize(horizontal: false, vertical: true)
                    }
                    if let lastError = row.lastError, !row.ok {
                        Text("最近错误：\(lastError)").fwText(.detail).foregroundStyle(FWColors.errorText)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    } else if row.missing {
                        Text("本轮没有该通道的健康记录").fwText(.detail).foregroundStyle(FWColors.quiet)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                })
            }
        ]
    }
}

// MARK: - Arbitration

private struct ArbitrationSection: View {
    let summary: DSArbitrationSummary

    var body: some View {
        FWSection {
            SectionHeader(title: "实时通道仲裁", subtitle: summary.caption)
            FWDataTable<DSArbRow>(
                columns: arbColumns,
                rows: summary.rows,
                emptyText: "还没有比对记录 · 行情服务开始轮询后会展示主备源差异。"
            )
        }
    }

    private var arbColumns: [FWTableColumn<DSArbRow>] {
        [
            FWTableColumn.text("symbol", "证券代码", width: .fixed(120)) { row in displayCodeUpper(row.symbol) },
            FWTableColumn.text("pair", "通道对", width: .fixed(220)) { row in dsArbPairText(row) },
            FWTableColumn(id: "state", title: "状态", width: .fixed(110), alignment: .leading) { row in
                let badge = dsArbStateMeta(row)
                return AnyView(DSBadge(text: badge.label, color: badge.color))
            },
            FWTableColumn.text("diff", "差异", width: .flex(min: 160)) { row in dsArbDiffText(row) }
        ]
    }
}

// MARK: - Coverage

private struct CoverageSection: View {
    let warehouse: WarehouseDTO?

    var entries: [CoverageEntry] { coverageBySymbol(warehouse?.coverage) }

    var caption: String {
        let count = warehouse?.symbols?.int ?? entries.count
        let window = coverageWindow(warehouse?.coverage)
        return "已收录 \(count) 个证券 · 声明区间 \(window.start) → \(window.end)"
    }

    var body: some View {
        FWSection {
            SectionHeader(title: "本机仓库覆盖", subtitle: caption)
            FWDataTable<CoverageEntry>(
                columns: coverageColumns,
                rows: entries,
                emptyText: "仓库里没有 K 线记录。"
            )
        }
    }

    private var coverageColumns: [FWTableColumn<CoverageEntry>] {
        [
            FWTableColumn.text("symbol", "证券代码", width: .fixed(100)) { row in displayCodeUpper(row.symbol) },
            FWTableColumn(id: "state", title: "状态", width: .fixed(84), alignment: .leading) { row in
                let incomplete = coverageIncomplete(row)
                return AnyView(DSBadge(text: incomplete ? "不完整" : "完整", color: incomplete ? FWColors.warningText : FWColors.downText))
            },
            FWTableColumn.text("qfq", "前复权区间", width: .fixed(190)) { row in row.exemptFromAdjustment ? "不适用" : spanText(row.qfq) },
            FWTableColumn.text("raw", "不复权区间", width: .fixed(190)) { row in spanText(row.raw) },
            FWTableColumn(id: "source", title: "来源 / 最近同步", width: .flex(min: 180), alignment: .leading) { row in
                AnyView(VStack(alignment: .leading, spacing: 2) {
                    Text(providerLabel(row.provider ?? "未知通道")).fwText(.detail).foregroundStyle(FWColors.muted).lineLimit(1)
                    Text("同步 \(compactTime(row.syncedAt))").fwText(.caption).foregroundStyle(FWColors.quiet).lineLimit(1)
                })
            }
        ]
    }

    private func spanText(_ basis: CoverageDTO?) -> String {
        guard let basis else { return "缺失" }
        let first = String((basis.first ?? "—").prefix(10))
        let last = String((basis.last ?? "—").prefix(10))
        let rows = basis.rows?.int ?? 0
        return "\(first) → \(last) · \(rows)"
    }
}

struct CoverageEntry {
    var exemptFromAdjustment:Bool { MarketSymbol.isIndex(symbol) && qfq == nil }
    var symbol: String
    var raw: CoverageDTO?
    var qfq: CoverageDTO?
    var provider: String?
    var syncedAt: String?
}

// MARK: - Calendar

private struct CalendarSection: View {
    let calendars: [String: CalendarDTO]

    private let orderedMarkets = ["CN", "HK", "US"]
    private let marketNames = ["CN": "A 股", "HK": "港股", "US": "美股"]

    var body: some View {
        FWSection {
            SectionHeader(title: "交易日历", subtitle: "本地 bar 存在即视为交易日")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(orderedMarkets, id: \.self) { market in
                    calendarCard(market: market, payload: calendars[market])
                }
            }
        }
    }

    private func calendarCard(market: String, payload: CalendarDTO?) -> some View {
        let name = marketNames[market] ?? market
        let info = calendarLine(payload, marketName: name)
        let hasGap = !info.holes.isEmpty
        let metaText = info.head.hasPrefix("\(info.name) · ") ? String(info.head.dropFirst(info.name.count + 3)) : info.head
        let detail = info.wholeRange ? "整段区间没有本地 bar：该市场历史未回填"
            : hasGap ? "缺口：\(info.holes.joined(separator: "；"))" : ""
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(name).fwText(.cardTitle).foregroundStyle(FWColors.ink)
                Spacer(minLength: 0)
                if payload == nil { DSBadge(text: "不可用", color: FWColors.muted) }
                else if hasGap { DSBadge(text: info.wholeRange ? "历史未回填" : "存在缺口", color: FWColors.warningText) }
                else { DSBadge(text: "无连续缺口", color: FWColors.downText) }
            }
            Text(payload == nil ? "日历端点不可用" : metaText)
                .fwText(.detail).foregroundStyle(FWColors.quiet)
                .fixedSize(horizontal: false, vertical: true)
            if payload != nil && !detail.isEmpty {
                Text(detail)
                    .fwText(.detail).foregroundStyle(FWColors.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous).stroke(FWColors.border, lineWidth: 1))
    }
}

func compactTime(_ raw: String?) -> String {
    guard let raw, !raw.isEmpty else { return "无记录" }
    return String(raw.prefix(16)).replacingOccurrences(of: "T", with: " ")
}

func providerLabel(_ provider: String) -> String {
    ["tencent": "腾讯财经", "sina": "新浪", "eastmoney": "东方财富", "yahoo": "Yahoo Finance",
     "sina_directory": "新浪行情目录", "sina_etf": "新浪基金", "sina_futures": "新浪期货", "sse": "上海证券交易所", "coingecko": "CoinGecko", "binance": "Binance",
     "edgar": "SEC EDGAR", "cninfo": "巨潮资讯", "warehouse": "本机仓库",
     "hkex": "披露易 HKEXnews", "csindex": "中证指数", "nasdaq": "Nasdaq"][provider] ?? provider
}

let providerNames = ["tencent", "sina", "eastmoney", "yahoo", "edgar", "cninfo", "warehouse", "hkex", "csindex", "nasdaq"]

func providerDelays(_ detail: [String: FeedDetailDTO], provider: String) -> String {
    var seen: [Double] = []
    for item in detail.values {
        guard let owner = item.secondary ?? item.primary, owner == provider,
              let delay = item.delaySeconds?.value.map({ Double($0) }), delay.isFinite else { continue }
        if !seen.contains(delay) { seen.append(delay) }
    }
    guard !seen.isEmpty else { return "" }
    return "声明延迟 " + seen.sorted().map { String(format: "%g 秒", $0) }.joined(separator: "、")
}

func coverageBySymbol(_ coverage: [CoverageDTO]?) -> [CoverageEntry] {
    guard let rows = coverage else { return [] }
    var grouped: [String: CoverageEntry] = [:]
    for row in rows {
        var entry = grouped[row.symbol] ?? CoverageEntry(symbol: row.symbol, raw: nil, qfq: nil, provider: nil, syncedAt: nil)
        if row.basis == "raw" || row.basis == "qfq" {
            if row.basis == "raw" { entry.raw = row } else { entry.qfq = row }
        }
        if let provider = row.provider { entry.provider = provider }
        if let synced = row.syncedAt {
            if entry.syncedAt.map({ synced > $0 }) ?? true { entry.syncedAt = synced }
        }
        grouped[row.symbol] = entry
    }
    return grouped.sorted { $0.key < $1.key }.map { _, entry in entry }
}

func coverageWindow(_ coverage: [CoverageDTO]?) -> (start: String, end: String) {
    guard let rows = coverage else {
        let end = ISO8601DateFormatter().string(from: Date()).prefix(10).description
        let start = Calendar.current.date(byAdding: .day, value: -90, to: Date())
        return (start.map { ISO8601DateFormatter().string(from: $0).prefix(10).description } ?? end, end)
    }
    var firsts: [String] = []
    var lasts: [String] = []
    for row in rows {
        if let first = row.first, !first.isEmpty { firsts.append(String(first.prefix(10))) }
        if let last = row.last, !last.isEmpty { lasts.append(String(last.prefix(10))) }
    }
    if firsts.isEmpty || lasts.isEmpty {
        let end = ISO8601DateFormatter().string(from: Date()).prefix(10).description
        let start = Calendar.current.date(byAdding: .day, value: -90, to: Date())
        return (start.map { ISO8601DateFormatter().string(from: $0).prefix(10).description } ?? end, end)
    }
    return (firsts.sorted().first!, lasts.sorted().last!)
}

func coverageLine(_ entry: CoverageEntry) -> String {
    func basisSpan(_ basis: CoverageDTO?, _ label: String) -> String {
        guard let basis else { return "\(label)缺失" }
        let first = basis.first ?? "—"
        let last = basis.last ?? "—"
        let rows = basis.rows?.int ?? 0
        return "\(label) \(first.prefix(10)) → \(last.prefix(10)) · \(rows) 根"
    }
    let provider = entry.provider ?? "—"
    let synced = entry.syncedAt ?? "无记录"
    let adjusted = entry.exemptFromAdjustment ? "前复权不适用" : basisSpan(entry.qfq, "前复权")
    return "\(adjusted) · \(basisSpan(entry.raw, "不复权")) · \(providerLabel(provider)) · 最近同步 \(synced)"
}

func coverageIncomplete(_ entry: CoverageEntry) -> Bool {
    entry.raw == nil || (entry.qfq == nil && !entry.exemptFromAdjustment)
}

func calendarLine(_ payload: CalendarDTO?, marketName: String) -> (name: String, head: String, holes: [String], wholeRange: Bool) {
    guard let payload else { return (marketName, "\(marketName) · 日历端点不可用", [], true) }
    let reference = payload.reference ?? "未命名"
    let start = payload.start ?? ""
    let end = payload.end ?? ""
    let openDays = payload.openDays.count
    let holes = payload.holes.compactMap(holeLine)
    let head = "\(marketName) · 基准 \(reference) · 区间 \(start) → \(end) · 交易日 \(openDays)"
    return (marketName, head, holes, openDays == 0 && !holes.isEmpty)
}

func holeLine(_ hole: CalendarHoleDTO) -> String? {
    let from = String(hole.from.prefix(10))
    let to = String(hole.to.prefix(10))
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
