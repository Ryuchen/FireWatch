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

struct StockDetailView: View {
    @ObservedObject var model: AppModel
    let symbol: String
    @Environment(\.dismiss) private var dismiss
    @State private var period = "day"
    @State private var adjustment = "qfq"
    @State private var bars: [Bar] = []
    @State private var fundamentals: JSONValue?
    @State private var factors: JSONValue?
    @State private var factorError: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button("返回") { dismiss() }
                Spacer()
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
            }
            if let error { ErrorBanner(text: error) { Task { await load() } } }
            GlassPanel {
                HStack {
                    VStack(alignment: .leading) {
                        Text(model.quotes[symbol]?.name ?? symbol).font(.title.bold())
                        SymbolText(symbol: symbol).foregroundStyle(.secondary)
                    }
                    Spacer()
                    QuoteValue(symbol: symbol, model: model)
                }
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
        .padding(24)
        .frame(minWidth: 820, minHeight: 650)
        .task(id: "\(period)-\(adjustment)-\(symbol)") { model.focus(on: symbol); await load() }
    }

    func load() async {
        error = nil; factorError = nil
        do {
            async let barsTask = model.bars(for: symbol, period: period, adjustment: adjustment)
            async let fundamentalsTask = model.api.request("/api/market/fundamentals/\(symbol)")
            async let factorsTask = model.api.request("/api/market/factors/\(symbol)")
            bars = try await barsTask
            do { factors = try await factorsTask } catch { factorError = error.fireWatchMessage }
            do { fundamentals = try await fundamentalsTask } catch { factorError = error.fireWatchMessage }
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
