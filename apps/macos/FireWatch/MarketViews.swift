import SwiftUI
import Charts

struct MarketOverviewView: View {
    @ObservedObject var model: AppModel
    @State private var symbol = ""
    @State private var stockDetail: String?
    @State private var paper: JSONValue?
    @State private var recent: [JSONValue] = []
    @State private var sectors: [String] = []
    @State private var loadError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    SectionHeader(title: "市场观测台", subtitle: "\(model.account.name) · \(model.account.stocks.count) 只本市场自选")
                    TextField("股票代码或名称", text: $symbol)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 280)
                        .onSubmit(openStock)
                    Button("查看", action: openStock).buttonStyle(.borderedProminent)
                }
                if let loadError { ErrorBanner(text: loadError) { Task { await load() } } }
                GlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "主要指数", subtitle: model.connected ? "实时 / 快照" : "等待连接")
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                            ForEach(model.market.indices, id: \.self) { code in
                                IndexCard(code: code, quote: model.quotes[code])
                            }
                        }
                    }
                }
                HStack(alignment: .top, spacing: 20) {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionHeader(title: "我的自选")
                            if model.account.stocks.isEmpty {
                                EmptyState(title: "还没有自选证券", detail: "到股票池搜索并加入自选。")
                            } else {
                                ForEach(model.account.stocks) { stock in
                                    Button {
                                        stockDetail = stock.symbol
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading) {
                                                Text(stock.name).font(.headline)
                                                SymbolText(symbol: stock.symbol).font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            QuoteValue(symbol: stock.symbol, model: model)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.vertical, FWSpacing.sm)
                                    Divider()
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    VStack(spacing: 20) {
                        GlassPanel {
                            VStack(alignment: .leading, spacing: 12) {
                                SectionHeader(title: "我的持仓", subtitle: "模拟")
                                if let paper {
                                    WalletSummary(paper: paper)
                                } else {
                                    Text("尚未设置该币种的模拟资金").foregroundStyle(.secondary)
                                }
                            }
                        }
                        GlassPanel {
                            VStack(alignment: .leading, spacing: 12) {
                                SectionHeader(title: "最近研究")
                                if recent.isEmpty {
                                    Text("当前市场暂无关联研究。").foregroundStyle(.secondary)
                                } else {
                                    ForEach(Array(recent.prefix(3).enumerated()), id: \.offset) { _, report in
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(report["kind"]?.stringValue ?? "市场报告").font(.headline)
                                            Text(report["as_of"]?.stringValue ?? "").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                        GlassPanel {
                            VStack(alignment: .leading, spacing: 12) {
                                SectionHeader(title: "市场宽度", subtitle: "本市场指数与自选")
                                MarketBreadthView(model: model)
                            }
                        }
                        GlassPanel {
                            VStack(alignment: .leading, spacing: 12) {
                                SectionHeader(title: "板块观察")
                                if sectors.isEmpty {
                                    Text("预置研究样本正在读取…").foregroundStyle(.secondary)
                                } else {
                                    ForEach(sectors, id: \.self) { sector in
                                        Label(sector, systemImage: "square.grid.2x2")
                                    }
                                }
                            }
                        }
                    }
                    .frame(width: 300)
                }
            }
        }
        .task(id: model.activeAccountID) { await load() }
        .sheet(isPresented: Binding(get: { stockDetail != nil }, set: { if !$0 { stockDetail = nil } })) {
            StockDetailView(model: model, symbol: stockDetail ?? "")
        }
    }

    func openStock() {
        let value = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { stockDetail = value }
    }

    func load() async {
        loadError = nil
        async let paperTask = model.api.request("/api/paper", account: model.activeAccountID)
        async let recentTask = model.api.request("/api/station/briefs", account: model.activeAccountID)
        async let catalogTask = model.api.request("/api/research-catalog")
        do {
            paper = try await paperTask
            recent = (try await recentTask).arrayValue ?? []
            sectors = (try await catalogTask)["sectors"]?.objectValue?.keys.sorted() ?? []
        } catch {
            loadError = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}

struct MarketBreadthView: View {
    @ObservedObject var model: AppModel

    var symbols: [String] { model.market.indices + model.account.stocks.map(\.symbol) }
    var aligned: [Quote] {
        symbols.compactMap { model.quotes[$0] }.filter { $0.changePct != nil }
    }
    var up: Int { aligned.filter { ($0.changePct ?? 0) > 0 }.count }
    var down: Int { aligned.filter { ($0.changePct ?? 0) < 0 }.count }
    var flat: Int { aligned.filter { ($0.changePct ?? 0) == 0 }.count }
    var average: Double {
        aligned.isEmpty ? 0 : aligned.reduce(0) { $0 + ($1.changePct ?? 0) } / Double(aligned.count)
    }

    var body: some View {
        if aligned.isEmpty {
            Text("等待行情连接…").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    breadthPill(label: "上涨", count: up, tone: .green)
                    breadthPill(label: "下跌", count: down, tone: .red)
                    breadthPill(label: "平盘", count: flat, tone: .secondary)
                }
                HStack {
                    MetricView(label: "平均涨跌幅", value: Money.percent(average), tone: average >= 0 ? .green : .red)
                    Spacer()
                    Text("样本 \(aligned.count)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    func breadthPill(label: String, count: Int, tone: Color) -> some View {
        VStack(spacing: 4) {
            Text("\(count)").font(.title2.bold()).monospacedDigit().foregroundStyle(tone)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, FWSpacing.sm)
        .background(tone.opacity(0.08), in: RoundedRectangle(cornerRadius: FWRadius.control))
    }
}

struct IndexCard: View {
    let code: String
    let quote: Quote?
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            Text(quote?.name ?? code).font(.subheadline).lineLimit(1)
            Text(quote?.price.map { String(format: "%.2f", $0) } ?? "—")
                .font(.title3.bold()).monospacedDigit()
            Text(Money.percent(quote?.changePct))
                .font(.caption)
                .foregroundStyle((quote?.changePct ?? 0) >= 0 ? FWColors.up : FWColors.down)
            Text(quote?.stale == true ? "旧数据 · \(quote?.source ?? "来源待核对")" : quote?.asOf.isEmpty == false ? quote!.asOf : "等待报价")
                .font(.caption2).foregroundStyle(quote?.stale == true ? .orange : .secondary).lineLimit(1)
        }
        .glassInset()
    }
}

struct QuoteValue: View {
    let symbol: String
    @ObservedObject var model: AppModel
    var body: some View {
        let quote = model.quotes[symbol]
        return VStack(alignment: .trailing, spacing: FWSpacing.xs) {
            Text(quote?.price.map { String(format: "%.2f %@", $0, quote?.currency ?? "") } ?? "—")
                .monospacedDigit()
            Text(Money.percent(quote?.changePct))
                .font(.caption)
                .foregroundStyle((quote?.changePct ?? 0) >= 0 ? FWColors.up : FWColors.down)
        }
    }
}

struct WalletSummary: View {
    let paper: JSONValue
    var body: some View {
        let wallets = paper["wallets"]?.arrayValue ?? []
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(wallets.enumerated()), id: \.offset) { _, wallet in
                HStack {
                    Text(wallet["currency"]?.stringValue ?? "—")
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("可用").font(.caption).foregroundStyle(.secondary)
                        Text(Money.format(wallet["cash"]?.intValue ?? 0, currency: wallet["currency"]?.stringValue ?? "CNY"))
                    }
                }
            }
            HStack {
                MetricView(label: "浮动盈亏", value: paper["unrealized"]?.intValue.map { Money.format($0) } ?? "—")
                MetricView(label: "已实现盈亏", value: paper["realized"]?.intValue.map { Money.format($0) } ?? "—")
            }
        }
    }
}

struct CatalogSecurity: Identifiable {
    let symbol: String
    let name: String
    let sector: String
    let quote: Quote?
    var id: String { symbol }

    init?(value: JSONValue) {
        guard let symbol = value["symbol"]?.stringValue else { return nil }
        self.symbol = symbol
        name = value["name"]?.stringValue ?? symbol
        sector = value["sector"]?.stringValue ?? ""
        if let raw = value["quote"] { quote = Quote(value: raw) } else { quote = nil }
    }
}

struct StockPoolView: View {
    @ObservedObject var model: AppModel
    @State private var stocks: [CatalogSecurity] = []
    @State private var query = ""
    @State private var concept = ""
    @State private var offset = 0
    @State private var total = 0
    @State private var loading = false
    @State private var error: String?
    @State private var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                SectionHeader(title: "股票池", subtitle: "目录 \(min(offset + 1, total))–\(min(offset + stocks.count, total)) / \(total)")
                Spacer()
                TextField("代码或名称", text: $query).textFieldStyle(.roundedBorder).frame(width: 200)
                TextField("概念", text: $concept).textFieldStyle(.roundedBorder).frame(width: 160)
                Button("筛选") { Task { await load(reset: true) } }.buttonStyle(.borderedProminent)
                Button("重置") {
                    query = ""; concept = ""
                    Task { await load(reset: true) }
                }
            }
            if let error { ErrorBanner(text: error) { Task { await load() } } }
            GlassPanel {
                if loading && stocks.isEmpty {
                    ProgressView("正在读取证券目录…")
                } else if stocks.isEmpty {
                    EmptyState(title: "没有符合条件的股票", detail: "可放宽筛选条件或重置。")
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                        ForEach(stocks) { stock in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(stock.name).font(.headline).lineLimit(1)
                                    SymbolText(symbol: stock.symbol).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                QuoteValue(symbol: stock.symbol, model: model)
                                Button("研究") { detail = stock.symbol }.buttonStyle(.bordered)
                                Button(model.account.stocks.contains(where: { $0.symbol == stock.symbol }) ? "移除" : "自选") {
                                    Task {
                                        if model.account.stocks.contains(where: { $0.symbol == stock.symbol }) { await model.removeWatch(symbol: stock.symbol) }
                                        else { await add(stock) }
                                    }
                                }
                            }
                            .glassInset()
                        }
                    }
                }
            }
            HStack {
                Button("上一页") { Task { await previous() } }.disabled(offset == 0 || loading)
                Spacer()
                Text("每批 32 只").foregroundStyle(.secondary)
                Spacer()
                Button("下一页") { Task { await next() } }.disabled(offset + stocks.count >= total || loading)
            }
        }
        .task(id: model.market) { await load(reset: true) }
        .sheet(isPresented: Binding(get: { detail != nil }, set: { if !$0 { detail = nil } })) {
            StockDetailView(model: model, symbol: detail ?? "")
        }
    }

    func load(reset: Bool = false) async {
        if reset { offset = 0 }
        loading = true
        error = nil
        do {
            let value = try await model.api.request("/api/catalog/securities?market=\(model.market.rawValue)&offset=\(offset)&limit=32&q=\(query)&concept=\(concept)")
            stocks = value["rows"]?.arrayValue?.compactMap(CatalogSecurity.init(value:)) ?? []
            total = value["total"]?.intValue ?? stocks.count
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
        loading = false
    }

    func previous() async {
        offset = max(0, offset - 32)
        await load()
    }

    func next() async {
        offset += 32
        await load()
    }

    func add(_ stock: CatalogSecurity) async {
        await model.addWatch(symbol: stock.symbol, name: stock.name, sector: stock.sector)
        error = model.errorMessage
    }
}

private enum StockDetailTab: String, CaseIterable, Identifiable {
    case chart, profile, disclosures
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chart: "行情"
        case .profile: "公司资料"
        case .disclosures: "公告披露"
        }
    }
}

struct StockDetailView: View {
    @ObservedObject var model: AppModel
    let symbol: String
    @Environment(\.dismiss) private var dismiss
    @State private var tab: StockDetailTab = .chart
    @State private var period = "day"
    @State private var adjustment = "qfq"
    @State private var bars: [Bar] = []
    @State private var fundamentals: JSONValue?
    @State private var factors: JSONValue?
    @State private var profile: JSONValue?
    @State private var disclosures: JSONValue?
    @State private var factorError: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button("返回") { dismiss() }
                Spacer()
                Picker("详情页", selection: $tab) {
                    ForEach(StockDetailTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
            }
            if let error { ErrorBanner(text: error) { Task { await load() } } }
            headerCard
            switch tab {
            case .chart: chartTab
            case .profile: profileTab
            case .disclosures: disclosuresTab
            }
        }
        .padding(24)
        .frame(minWidth: 820, minHeight: 650)
        .task(id: "\(tab)-\(period)-\(adjustment)-\(symbol)") { model.focus(on: symbol); await load() }
    }

    var headerCard: some View {
        GlassPanel {
            HStack {
                VStack(alignment: .leading) {
                    Text(model.quotes[symbol]?.name ?? symbol).font(.title.bold())
                    SymbolText(symbol: symbol).foregroundStyle(.secondary)
                }
                Spacer()
                QuoteValue(symbol: symbol, model: model)
            }
        }
    }

    var chartTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("周期", selection: $period) {
                    Text("日线").tag("day")
                    Text("周线").tag("week")
                    Text("月线").tag("month")
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                Picker("复权", selection: $adjustment) {
                    Text("前复权").tag("qfq")
                    Text("不复权").tag("raw")
                }
                .pickerStyle(.menu)
                Spacer()
            }
            GlassPanel {
                if bars.isEmpty {
                    ProgressView("正在读取历史行情…").frame(maxWidth: .infinity, minHeight: 320)
                } else {
                    Chart(bars.suffix(80)) { bar in
                        LineMark(x: .value("日期", bar.time), y: .value("收盘", bar.close))
                            .foregroundStyle(.blue)
                        AreaMark(x: .value("日期", bar.time), y: .value("收盘", bar.close))
                            .foregroundStyle(.blue.opacity(0.08))
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(minHeight: 320)
                }
            }
            HStack(alignment: .top, spacing: FWSpacing.lg) {
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        SectionHeader(title: "技术指标与因子", subtitle: factors?["as_of"]?.stringValue)
                        if let factorError { ErrorBanner(text: factorError) }
                        FactorSnapshotView(value: factors)
                    }
                }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        SectionHeader(title: "财务指标")
                        FundamentalView(value: fundamentals)
                    }
                }
            }
        }
    }

    var profileTab: some View {
        ScrollView {
            GlassPanel {
                VStack(alignment: .leading, spacing: 16) {
                    SectionHeader(title: "公司资料")
                    if let profile = profile?["profile"] {
                        VStack(alignment: .leading, spacing: 12) {
                            if let name = profile["name"]?.stringValue { Text(name).font(.headline) }
                            if let english = profile["english_name"]?.stringValue { Text(english).font(.callout).foregroundStyle(.secondary) }
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 12) {
                                MetricView(label: "交易所", value: profile["exchange"]?.stringValue ?? "—")
                                MetricView(label: "行业", value: profile["industry"]?.stringValue ?? "—")
                                MetricView(label: "成立日期", value: profile["founded"]?.stringValue ?? "—")
                                MetricView(label: "上市日期", value: profile["listed"]?.stringValue ?? "—")
                                MetricView(label: "董事长", value: profile["chair"]?.stringValue ?? "—")
                                MetricView(label: "员工人数", value: profile["employees"]?.displayText ?? "—")
                            }
                            if let site = profile["site"]?.stringValue, let url = URL(string: site) {
                                Link("官方网站", destination: url).font(.callout)
                            }
                            if let address = profile["address"]?.stringValue {
                                Text("总部地址").font(.caption).foregroundStyle(.secondary)
                                Text(address).font(.callout)
                            }
                            if let description = profile["description"]?.stringValue {
                                Text("公司简介").font(.caption).foregroundStyle(.secondary)
                                Text(description).font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                            if let business = profile["business"]?.stringValue {
                                Text("经营范围").font(.caption).foregroundStyle(.secondary)
                                Text(business).font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else {
                        Text("该公司暂无资料。").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    var disclosuresTab: some View {
        ScrollView {
            GlassPanel {
                VStack(alignment: .leading, spacing: 16) {
                    SectionHeader(title: "公告披露")
                    let items = disclosures?["items"]?.arrayValue ?? []
                    if items.isEmpty {
                        Text("暂无公告数据。").foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(items.prefix(20).enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .top, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        if let url = item["url"]?.stringValue.flatMap(URL.init(string:)) {
                                            Link(item["title"]?.stringValue ?? "", destination: url)
                                        } else {
                                            Text(item["title"]?.stringValue ?? "").font(.callout)
                                        }
                                        Text(item["date"]?.stringValue ?? "").font(.caption).foregroundStyle(.secondary)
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

    func load() async {
        error = nil; factorError = nil
        do {
            async let barsTask = model.bars(for: symbol, period: period, adjustment: adjustment)
            async let fundamentalsTask = model.api.request("/api/market/fundamentals/\(symbol)")
            async let factorsTask = model.api.request("/api/market/factors/\(symbol)")
            async let profileTask = model.api.request("/api/market/company/profile?symbol=\(symbol)")
            async let disclosuresTask = model.api.request("/api/market/disclosures?symbol=\(symbol)")
            bars = try await barsTask
            do { factors = try await factorsTask } catch { factorError = error.fireWatchMessage }
            do { fundamentals = try await fundamentalsTask } catch { factorError = error.fireWatchMessage }
            do { profile = try await profileTask } catch { factorError = error.fireWatchMessage }
            do { disclosures = try await disclosuresTask } catch { factorError = error.fireWatchMessage }
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}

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
    let value: JSONValue?
    var body: some View {
        let rows = value?["rows"]?.arrayValue ?? []
        return Group {
            if rows.isEmpty {
                Text("该市场暂无可比财务指标。").foregroundStyle(.secondary)
            } else {
                ForEach(Array(rows.prefix(4).enumerated()), id: \.offset) { _, report in
                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                        HStack {
                            Text(report["period"]?.stringValue ?? "—")
                            Spacer()
                            Text("营收 \(report["revenue"]?.displayText ?? "—")")
                            Text("净利润 \(report["net_profit"]?.displayText ?? "—")")
                        }
                        Text("ROE \(report["roe"]?.displayText ?? "—")% · EPS \(report["eps"]?.displayText ?? "—") · 毛利率 \(report["gross_margin"]?.displayText ?? "—")%")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
        }
    }
}
