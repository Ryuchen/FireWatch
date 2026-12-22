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
    @State private var warehouse: JSONValue?
    @State private var feeds: JSONValue?
    @State private var calendars: [String: JSONValue] = [:]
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
                    .buttonStyle(FWSecondaryButtonStyle())
                    .disabled(loading)
                }
            },
            bar: {
                DSTabBar(selection: $tab)
            },
            content: {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                summaryStrip
                if loading && warehouse == nil && feeds == nil {
                    DSPanel { LoadingBlock(rows: 6) }
                } else {
                    tabContent
                }
            }
        )
        .task { await load() }
    }

    private var summaryStrip: some View {
        let healthRows = mergedHealthRows(warehouse: warehouse)
        let healthyCount = healthRows.filter { !$0.missing && $0.ok }.count
        let arb = arbitrationSummary(warehouse: warehouse, feeds: feeds)
        let symbolCount = warehouse?["symbols"]?.intValue ?? coverageBySymbol(warehouse?["coverage"]).count
        let initial = loading && warehouse == nil && feeds == nil
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 16), count: 4), spacing: 16) {
            DSSummaryCard(icon: "lucide-layers", title: "已接入服务商",
                          value: initial ? "—" : "\(model.providers.count)", note: "公开能力与免费源一览")
            DSSummaryCard(icon: "lucide-heart-pulse", title: "通道健康",
                          value: initial ? "—" : "\(healthyCount)/\(healthRows.count)", note: "正常通道 / 统计通道",
                          tone: healthyCount > 0 ? FWColors.down : FWColors.warning)
            DSSummaryCard(icon: "lucide-network", title: "实时仲裁",
                          value: initial ? "—" : "\(arb.agreeCount) 一致",
                          note: arb.divergedCount > 0 ? "不一致 \(arb.divergedCount) 个" : "暂无分歧标的",
                          tone: arb.divergedCount > 0 ? FWColors.up : FWColors.accent)
            DSSummaryCard(icon: "lucide-database", title: "本地仓库证券",
                          value: initial ? "—" : "\(symbolCount)", note: "已收录 K 线覆盖", tone: FWColors.accent)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .providers:
            ProviderGridSection(providers: model.providers)
        case .health:
            ProviderHealthSection(feeds: feeds, rows: mergedHealthRows(warehouse: warehouse))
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

// MARK: - Pure data mapping (shared semantics with Web data-sources-view-model.js)

struct DSHealthRow {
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

func mergedHealthRows(warehouse: JSONValue?) -> [DSHealthRow] {
    let health = warehouse?["health"]?.arrayValue ?? []
    var byProvider: [String: JSONValue] = [:]
    var orderedNames = providerNames
    for item in health {
        guard let name = item["provider"]?.stringValue else { continue }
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

struct DSArbitrationSummary {
    let rows: [DSArbRow]
    let agreeCount: Int
    let divergedCount: Int
    let caption: String
}

func arbitrationSummary(warehouse: JSONValue?, feeds: JSONValue?) -> DSArbitrationSummary {
    var merged: [String: DSArbRow] = [:]
    for item in warehouse?["agreements"]?.arrayValue ?? [] {
        guard let symbol = item["symbol"]?.stringValue, !symbol.isEmpty else { continue }
        merged[symbol] = DSArbRow(symbol: symbol, primary: item["primary"]?.stringValue,
                                  secondary: item["secondary"]?.stringValue,
                                  diffPct: item["diff_pct"]?.doubleValue,
                                  state: item["state"]?.stringValue ?? "unknown")
    }
    for (symbol, item) in feeds?["detail"]?.objectValue ?? [:] where !symbol.isEmpty {
        merged[symbol] = DSArbRow(symbol: symbol, primary: item["primary"]?.stringValue,
                                  secondary: item["secondary"]?.stringValue,
                                  diffPct: item["diff_pct"]?.doubleValue,
                                  state: item["state"]?.stringValue ?? "unknown")
    }
    let rows = merged.values.sorted { $0.symbol < $1.symbol }
    let divergedCount = (feeds?["diverged"]?.arrayValue ?? []).filter { ($0.stringValue ?? "").isEmpty == false }.count
    let agreeCount = rows.filter { $0.state == "agree" }.count
    let caption = feeds != nil
        ? "本轮比对 \(rows.count) 个标的 · 分歧阈值 0.50% · 不一致 \(divergedCount) 个"
        : "实时通道端点不可用 · 未读取本轮仲裁"
    return DSArbitrationSummary(rows: rows, agreeCount: agreeCount, divergedCount: divergedCount, caption: caption)
}

func dsArbStateMeta(_ row: DSArbRow) -> (label: String, color: Color) {
    if row.state == "unavailable" { return ("备源不可用", FWColors.warning) }
    if row.state == "single_channel" || row.secondary == nil { return ("只有单通道", FWColors.muted) }
    switch row.state {
    case "agree": return ("一致", FWColors.down)
    case "diverge": return ("不一致", FWColors.up)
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

private struct DSTabBar: View {
    @Binding var selection: DSPageTab

    var body: some View {
        HStack(spacing: 2) {
            ForEach(DSPageTab.allCases) { item in
                let selected = selection == item
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { selection = item }
                } label: {
                    Text(item.title)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? FWColors.accentText : FWColors.ink)
                        .lineLimit(1)
                        .frame(width: 104, height: 32)
                        .background(selected ? FWColors.panel : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(selected ? FWColors.border : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(width: 104, height: 32)
                .contentShape(Rectangle())
            }
        }
        .padding(4)
        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous).stroke(FWColors.border, lineWidth: 1))
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct DSPanel<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous).stroke(FWColors.border, lineWidth: 1))
    }
}

private struct DSSummaryCard: View {
    let icon: String
    let title: String
    let value: String
    let note: String
    var tone: Color = FWColors.accent

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12)).foregroundStyle(FWColors.muted)
                Spacer(minLength: 0)
                FWIcon(icon, size: 16).foregroundStyle(tone)
            }
            .frame(height: 16)
            Text(value)
                .font(.system(size: 24, weight: .semibold)).monospacedDigit()
                .lineSpacing(0)
                .foregroundStyle(FWColors.ink)
            Text(note).font(.system(size: 12)).foregroundStyle(FWColors.quiet).lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
        .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous).stroke(FWColors.border, lineWidth: 1))
    }
}

private struct DSBadge: View {
    let text: String
    var color: Color = FWColors.accent
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).font(.system(size: 11, weight: .medium)).lineSpacing(0).lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: FWRadius.pill, style: .continuous))
        .foregroundStyle(color)
    }
}

private struct DSTableHeader: View {
    let columns: [(String, CGFloat)]
    let flexibleTitle: String

    var body: some View {
        HStack(spacing: 12) {
            ForEach(columns.indices, id: \.self) { i in
                Text(columns[i].0)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(FWColors.muted)
                    .lineLimit(1)
                    .frame(width: columns[i].1, alignment: .leading)
            }
            Text(flexibleTitle)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(FWColors.muted)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct DSTableDivider: View {
    var body: some View { Rectangle().fill(FWColors.border).frame(height: 1) }
}

private struct DSEmptyText: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13))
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
        if provider.official { return ("官方", FWColors.accent) }
        if provider.requiresKey { return ("需密钥", FWColors.warning) }
        return ("免费", FWColors.down)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text(provider.name).font(FWTypography.sectionTitle).foregroundStyle(FWColors.ink)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                DSBadge(text: badgeInfo.text, color: badgeInfo.color)
            }

            Text(metaText)
                .font(.system(size: 12)).foregroundStyle(FWColors.muted)
                .fixedSize(horizontal: false, vertical: true)

            DSTableDivider()

            VStack(alignment: .leading, spacing: 6) {
                Text("支持能力").font(.system(size: 11, weight: .medium)).foregroundStyle(FWColors.quiet)
                    .frame(height: 14, alignment: .leading)
                ForEach(provider.capabilities.prefix(5)) { capability in
                    HStack(spacing: 8) {
                        FWIcon(capabilityIcon(capability.name), size: 12).foregroundStyle(FWColors.quiet)
                            .frame(width: 12, height: 12)
                        Text(capabilityLabel(capability.name))
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(FWColors.ink).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(capability.markets.isEmpty ? "通用" : capability.markets.joined(separator: " "))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(FWColors.muted).lineLimit(1)
                    }
                    .frame(height: 20)
                }
                if provider.capabilities.count > 5 {
                    Text("+\(provider.capabilities.count - 5) 项能力")
                        .font(.system(size: 11)).foregroundStyle(FWColors.quiet).lineLimit(1)
                }
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 10) {
                DSTableDivider()
                HStack(spacing: 4) {
                    FWIcon("lucide-key-round", size: 12).foregroundStyle(FWColors.quiet)
                        .frame(width: 12, height: 12)
                    Text(provider.requiresKey ? "需配置 API 密钥后使用" : "免密钥直接接入")
                        .font(.system(size: 12))
                        .foregroundStyle(provider.requiresKey ? FWColors.warning : FWColors.muted)
                        .lineLimit(1)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 260, maxHeight: .infinity, alignment: .topLeading)
        .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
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
    let feeds: JSONValue?
    let rows: [DSHealthRow]

    private let columns: [(String, CGFloat)] = [("通道", 130), ("状态", 90), ("失败次数", 80), ("最近成功", 160)]

    var body: some View {
        DSPanel {
            SectionHeader(title: "通道健康", subtitle: "本机仓库记录与实时仲裁延迟")
            if rows.isEmpty {
                DSEmptyText(text: "暂无健康记录 · 点上方「刷新」重新核验。")
            } else {
                VStack(spacing: 0) {
                    DSTableHeader(columns: columns, flexibleTitle: "详情 / 声明延迟")
                    DSTableDivider()
                    ForEach(rows.indices, id: \.self) { idx in
                        if idx > 0 { DSTableDivider() }
                        rowView(rows[idx])
                    }
                }
            }
        }
    }

    private func rowView(_ row: DSHealthRow) -> some View {
        let detail = feeds?["detail"]?.objectValue ?? [:]
        let delays = providerDelays(detail, provider: row.provider)
        return HStack(alignment: .center, spacing: 12) {
            Text(providerLabel(row.provider))
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(FWColors.ink).lineLimit(1)
                .frame(width: 130, alignment: .leading)
            Group {
                if row.missing { DSBadge(text: "待核验", color: FWColors.muted) }
                else if row.ok { DSBadge(text: "正常", color: FWColors.down) }
                else { DSBadge(text: "异常", color: FWColors.up) }
            }
            .frame(width: 90, alignment: .leading)
            Text("\(row.errors)")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(row.errors > 0 ? FWColors.up : FWColors.muted).lineLimit(1)
                .frame(width: 80, alignment: .leading)
            Text(compactTime(row.lastOk))
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(FWColors.ink).lineLimit(1)
                .frame(width: 160, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if !delays.isEmpty {
                    Text(delays).font(.system(size: 12)).foregroundStyle(FWColors.accent).fixedSize(horizontal: false, vertical: true)
                }
                if let lastError = row.lastError, !row.ok {
                    Text("最近错误：\(lastError)").font(.system(size: 12)).foregroundStyle(FWColors.upText)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                } else if row.missing {
                    Text("后端本轮没有该通道的健康记录").font(.system(size: 12)).foregroundStyle(FWColors.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Arbitration

private struct ArbitrationSection: View {
    let summary: DSArbitrationSummary

    private let columns: [(String, CGFloat)] = [("证券代码", 120), ("通道对", 220), ("状态", 110)]

    var body: some View {
        DSPanel {
            SectionHeader(title: "实时通道仲裁", subtitle: summary.caption)
            if summary.rows.isEmpty {
                DSEmptyText(text: "还没有比对记录 · 行情服务开始轮询后会展示主备源差异。")
            } else {
                VStack(spacing: 0) {
                    DSTableHeader(columns: columns, flexibleTitle: "差异")
                    DSTableDivider()
                    ForEach(summary.rows.indices, id: \.self) { idx in
                        if idx > 0 { DSTableDivider() }
                        rowView(summary.rows[idx])
                    }
                }
            }
        }
    }

    private func rowView(_ row: DSArbRow) -> some View {
        let badge = dsArbStateMeta(row)
        return HStack(alignment: .center, spacing: 12) {
            Text(displayCodeUpper(row.symbol))
                .font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(FWColors.ink).lineLimit(1)
                .frame(width: 120, alignment: .leading)
            Text(dsArbPairText(row))
                .font(.system(size: 12)).foregroundStyle(FWColors.ink).lineLimit(1)
                .frame(width: 220, alignment: .leading)
            DSBadge(text: badge.label, color: badge.color)
                .frame(width: 110, alignment: .leading)
            Text(dsArbDiffText(row))
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(FWColors.muted).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Coverage

private struct CoverageSection: View {
    let warehouse: JSONValue?

    private let columns: [(String, CGFloat)] = [("证券代码", 100), ("状态", 84), ("前复权区间", 190), ("不复权区间", 190)]

    var entries: [JSONValue] { coverageBySymbol(warehouse?["coverage"]) }

    var caption: String {
        let count = warehouse?["symbols"]?.intValue ?? entries.count
        let window = coverageWindow(warehouse?["coverage"])
        return "已收录 \(count) 个证券 · 声明区间 \(window.start) → \(window.end)"
    }

    var body: some View {
        DSPanel {
            SectionHeader(title: "本机仓库覆盖", subtitle: caption)
            if entries.isEmpty {
                DSEmptyText(text: "仓库里没有 K 线记录。")
            } else {
                VStack(spacing: 0) {
                    DSTableHeader(columns: columns, flexibleTitle: "来源 / 最近同步")
                    DSTableDivider()
                    ForEach(entries.indices, id: \.self) { idx in
                        if idx > 0 { DSTableDivider() }
                        rowView(entries[idx])
                    }
                }
            }
        }
    }

    private func rowView(_ entry: JSONValue) -> some View {
        let incomplete = coverageIncomplete(entry)
        return HStack(alignment: .center, spacing: 12) {
            Text(displayCodeUpper(entry["symbol"]?.stringValue ?? "—"))
                .font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(FWColors.ink).lineLimit(1)
                .frame(width: 100, alignment: .leading)
            DSBadge(text: incomplete ? "不完整" : "完整", color: incomplete ? FWColors.warning : FWColors.down)
                .frame(width: 84, alignment: .leading)
            Text(spanText(entry["qfq"]))
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(FWColors.ink).lineLimit(1)
                .frame(width: 190, alignment: .leading)
            Text(spanText(entry["raw"]))
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(FWColors.ink).lineLimit(1)
                .frame(width: 190, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(providerLabel(entry["provider"]?.stringValue ?? "未知通道")).font(.system(size: 12)).foregroundStyle(FWColors.muted).lineLimit(1)
                Text("同步 \(compactTime(entry["synced_at"]?.stringValue))").font(.system(size: 12)).foregroundStyle(FWColors.quiet).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func spanText(_ basis: JSONValue?) -> String {
        guard let basis, basis.objectValue != nil else { return "缺失" }
        let first = String((basis["first"]?.stringValue ?? "—").prefix(10))
        let last = String((basis["last"]?.stringValue ?? "—").prefix(10))
        let rows = basis["rows"]?.intValue ?? 0
        return "\(first) → \(last) · \(rows)"
    }
}

// MARK: - Calendar

private struct CalendarSection: View {
    let calendars: [String: JSONValue]

    private let orderedMarkets = ["CN", "HK", "US"]
    private let marketNames = ["CN": "A 股", "HK": "港股", "US": "美股"]

    var body: some View {
        DSPanel {
            SectionHeader(title: "交易日历", subtitle: "本地 bar 存在即视为交易日")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(orderedMarkets, id: \.self) { market in
                    calendarCard(market: market, payload: calendars[market])
                }
            }
        }
    }

    private func calendarCard(market: String, payload: JSONValue?) -> some View {
        let name = marketNames[market] ?? market
        let info = calendarLine(payload, marketName: name)
        let hasGap = !info.holes.isEmpty
        let metaText = info.head.hasPrefix("\(info.name) · ") ? String(info.head.dropFirst(info.name.count + 3)) : info.head
        let detail = info.wholeRange ? "整段区间没有本地 bar：该市场历史未回填"
            : hasGap ? "缺口：\(info.holes.joined(separator: "；"))" : ""
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(FWColors.ink)
                Spacer(minLength: 0)
                if payload == nil { DSBadge(text: "不可用", color: FWColors.muted) }
                else if hasGap { DSBadge(text: info.wholeRange ? "历史未回填" : "存在缺口", color: FWColors.warning) }
                else { DSBadge(text: "无连续缺口", color: FWColors.down) }
            }
            Text(payload == nil ? "日历端点不可用" : metaText)
                .font(.system(size: 12)).foregroundStyle(FWColors.muted)
                .fixedSize(horizontal: false, vertical: true)
            if payload != nil && !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 12)).foregroundStyle(FWColors.warningText)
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
    guard let payload else { return (marketName, "\(marketName) · 日历端点不可用", [], true) }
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
