import SwiftUI

struct DataSourcesView: View {
    @ObservedObject var model: AppModel
    @State private var warehouse: JSONValue?
    @State private var feeds: JSONValue?
    @State private var calendars: [String: JSONValue] = [:]
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xl) {
            HStack {
                SectionHeader(title: "数据源", subtitle: "\(model.providers.count) 个已接入 · 本机仓库与通道健康")
                Spacer()
                Button("刷新") { Task { await load() } }.disabled(loading)
            }
            if let error { ErrorBanner(text: error) { Task { await load() } } }
            if loading && warehouse == nil && feeds == nil {
                LoadingBlock(rows: 6)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: FWSpacing.xl) {
                        ProviderGridSection(model: model)
                        ProviderHealthSection(warehouse: warehouse, feeds: feeds)
                        ArbitrationSection(feeds: feeds)
                        CoverageSection(warehouse: warehouse)
                        CalendarSection(calendars: calendars)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await load() }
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

struct ProviderGridSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "已接入服务商", subtitle: "能力、许可与密钥要求")
                if model.providers.isEmpty {
                    EmptyState(title: "暂无数据源", detail: "请确认后端服务已启动。", systemImage: "antenna.radiowaves.left.and.right")
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: FWSpacing.lg)], spacing: FWSpacing.lg) {
                        ForEach(model.providers) { provider in
                            ProviderCard(provider: provider)
                        }
                    }
                }
            }
        }
    }
}

struct ProviderCard: View {
    let provider: Provider

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            HStack(alignment: .firstTextBaseline) {
                Text(provider.name)
                    .font(.headline)
                Spacer()
                if provider.official {
                    Label("官方", systemImage: "checkmark.shield")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: FWSpacing.sm) {
                Badge(text: provider.license)
                if provider.requiresKey {
                    Badge(text: "需 API Key", tone: .orange)
                } else {
                    Badge(text: "免费", tone: .green)
                }
            }

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                ForEach(provider.capabilities) { capability in
                    HStack(alignment: .top, spacing: FWSpacing.sm) {
                        Image(systemName: capabilityIcon(capability.name))
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                            Text(capabilityLabel(capability.name))
                                .font(.callout.weight(.medium))
                            Text("市场: \(capability.markets.joined(separator: ", "))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
            }

            if provider.requiresKey {
                HStack(spacing: FWSpacing.sm) {
                    Image(systemName: "key.fill")
                        .font(.caption)
                    Text("需在环境变量或后端配置对应密钥")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(FWSpacing.sm)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: FWRadius.control))
            }
        }
        .padding(FWSpacing.lg)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous)
            .stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func capabilityIcon(_ name: String) -> String {
        switch name {
        case "quote": "chart.line.uptrend.xyaxis"
        case "bars": "chart.bar"
        case "intraday": "clock.arrow.circlepath"
        case "fundamentals": "doc.text"
        case "disclosures": "newspaper"
        case "pool": "list.bullet.rectangle"
        case "constituents": "person.3"
        default: "circle.grid.2x2"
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

struct ProviderHealthSection: View {
    let warehouse: JSONValue?
    let feeds: JSONValue?

    var rows: [JSONValue] {
        let health = warehouse?["health"]?.arrayValue ?? []
        let detail = feeds?["detail"]?.objectValue ?? [:]
        var seen = Set<String>()
        var result: [JSONValue] = []
        for item in health {
            if let provider = item["provider"]?.stringValue {
                seen.insert(provider)
                result.append(item)
            }
        }
        for key in detail.keys where !seen.contains(key) {
            result.append(.object(["provider": .text(key), "ok": .bool(false), "errors": .number(0),
                                   "last_ok": .null, "last_error": .null]))
        }
        for provider in providerNames where !seen.contains(provider) {
            result.append(.object(["provider": .text(provider), "ok": .bool(false), "errors": .number(0),
                                   "last_ok": .null, "last_error": .null, "missing": .bool(true)]))
        }
        return result
    }

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "通道健康", subtitle: "仓库健康记录与实时仲裁")
                if rows.isEmpty {
                    EmptyState(title: "暂无健康记录", detail: "刷新后从本机仓库读取通道状态。", systemImage: "heart.text.square")
                } else {
                    RecordTable(columns: [RecordColumn(key: "provider", title: "通道", width: 120),
                                          RecordColumn(key: "status", title: "状态", width: 120),
                                          RecordColumn(key: "detail", title: "详情")],
                                rows: rows.map(providerHealthRow))
                }
            }
        }
    }

    func providerHealthRow(_ item: JSONValue) -> JSONValue {
        let provider = item["provider"]?.stringValue ?? "—"
        let missing = item["missing"]?.boolValue ?? false
        let ok = item["ok"]?.boolValue ?? false
        let errors = item["errors"]?.intValue ?? 0
        let lastError = item["last_error"]?.stringValue
        let lastOk = item["last_ok"]?.stringValue
        var parts: [String] = []
        if missing {
            parts.append("后端本轮没有该通道的健康记录")
        } else if ok {
            parts.append(errors > 0 ? "正常 · 累计 \(errors) 次失败" : "正常")
        } else {
            parts.append("\(errors) 次失败")
            if let lastError { parts.append("最近错误：\(lastError)") }
            parts.append(lastOk != nil ? "最近成功 \(lastOk!)" : "无成功记录")
        }
        let detail = feeds?["detail"]?.objectValue ?? [:]
        let delays = providerDelays(detail, provider: provider)
        if !delays.isEmpty { parts.append(delays) }
        return .object(["provider": .text(providerLabel(provider)),
                        "status": .text(missing ? "待核验" : (ok ? "正常" : "异常")),
                        "detail": .text(parts.joined(separator: " · "))])
    }
}

struct ArbitrationSection: View {
    let feeds: JSONValue?

    var rows: [JSONValue] {
        let agreements = feeds?["agreements"]?.arrayValue ?? []
        let detail = feeds?["detail"]?.objectValue ?? [:]
        var merged: [String: JSONValue] = [:]
        for item in agreements {
            if let symbol = item["symbol"]?.stringValue {
                merged[symbol] = item
            }
        }
        for (symbol, item) in detail {
            merged[symbol] = item
        }
        return merged.values.sorted {
            ($0["symbol"]?.stringValue ?? "") < ($1["symbol"]?.stringValue ?? "")
        }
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
                    EmptyState(title: "还没有比对记录", detail: "行情服务开始轮询后，这里会展示主备源差异。", systemImage: "arrow.left.arrow.right")
                } else {
                    RecordTable(columns: [RecordColumn(key: "symbol", title: "证券代码", width: 120),
                                          RecordColumn(key: "pair", title: "通道对", width: 180),
                                          RecordColumn(key: "state", title: "状态", width: 120),
                                          RecordColumn(key: "diff", title: "差异")],
                                rows: rows.map(arbitrationRow))
                }
            }
        }
    }

    func arbitrationRow(_ item: JSONValue) -> JSONValue {
        let symbol = item["symbol"]?.stringValue ?? "—"
        let primary = item["primary"]?.stringValue ?? "—"
        let secondary = item["secondary"]?.stringValue
        let state = item["state"]?.stringValue ?? "unknown"
        let diff = item["diff_pct"]?.doubleValue ?? 0
        let pair = secondary.map { "\(providerLabel(primary)) ↔ \(providerLabel($0))" } ?? providerLabel(primary)
        let stateText: String
        switch state {
        case "agree": stateText = "一致"
        case "diverge": stateText = "不一致"
        case "single_channel": stateText = "只有单通道"
        case "unavailable": stateText = "备源不可用"
        default: stateText = "待核验"
        }
        return .object(["symbol": .text(symbol), "pair": .text(pair),
                        "state": .text(stateText),
                        "diff": .text(secondary != nil && state != "unavailable" ? String(format: "差异 %.2f%%", diff) : "—")])
    }
}

struct CoverageSection: View {
    let warehouse: JSONValue?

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
                    EmptyState(title: "仓库里没有 K 线记录", detail: "行情服务回填后，这里会展示每只证券的 raw/qfq 区间与最近同步时间。", systemImage: "internaldrive")
                } else {
                    RecordTable(columns: [RecordColumn(key: "symbol", title: "证券代码", width: 120),
                                          RecordColumn(key: "status", title: "覆盖状态", width: 100),
                                          RecordColumn(key: "coverage", title: "覆盖情况")],
                                rows: entries.map(coverageRow))
                }
            }
        }
    }

    func coverageRow(_ entry: JSONValue) -> JSONValue {
        let symbol = entry["symbol"]?.stringValue ?? "—"
        let incomplete = coverageIncomplete(entry)
        return .object(["symbol": .text(symbol),
                        "status": .text(incomplete ? "不完整" : "完整"),
                        "coverage": .text(coverageLine(entry))])
    }
}

struct CalendarSection: View {
    let calendars: [String: JSONValue]

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "交易日历", subtitle: "本地 bar 存在即视为交易日")
                if calendars.isEmpty {
                    EmptyState(title: "暂无日历记录", detail: "刷新后读取 CN / HK / US 的交易日历与缺口。", systemImage: "calendar")
                } else {
                    RecordTable(columns: [RecordColumn(key: "market", title: "市场", width: 120),
                                          RecordColumn(key: "head", title: "区间"),
                                          RecordColumn(key: "holes", title: "缺口")],
                                rows: calendarRows)
                }
            }
        }
    }

    var calendarRows: [JSONValue] {
        let markets = ["CN": "A 股", "HK": "港股", "US": "美股"]
        return calendars.sorted { $0.key < $1.key }.map { market, payload in
            let line = calendarLine(payload, marketName: markets[market] ?? market)
            return .object(["market": .text(line.name), "head": .text(line.head),
                            "holes": .text(line.wholeRange
                                ? "整段区间没有本地 bar：该市场历史未回填"
                                : (line.holes.isEmpty ? "无连续缺口" : "缺口：\(line.holes.joined(separator: "；"))"))])
        }
    }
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


