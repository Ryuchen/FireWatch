import SwiftUI

private enum PaperTab: String, CaseIterable, Identifiable {
    case ledger, strategy, cash
    var id: String { rawValue }
    var title: String { switch self { case .ledger: "持仓与成交"; case .strategy: "策略执行"; case .cash: "钱包与流水" } }
}

struct PaperView: View {
    @ObservedObject var model: AppModel
    @State private var tab = PaperTab.ledger
    @State private var chain: JSONValue?
    @State private var loading = true
    @State private var error: String?
    @State private var status: String?
    @State private var sheet: PaperSheet?

    var account: JSONValue? { chain?["account"] }
    var body: some View {
        FWPage(
            title: "模拟盘",
            subtitle: "仅记录本地模拟资金与模拟成交，不会向证券公司发送订单",
            scrolls: false,
            trailing: {
                HStack(spacing: FWSpacing.sm) {
                    Button("资金操作") { sheet = .cash }.buttonStyle(FWSecondaryButtonStyle())
                    Button("录入模拟成交") { sheet = .fill }.buttonStyle(FWPrimaryButtonStyle())
                    Button { Task { await load() } } label: {
                        HStack(spacing: FWSpacing.xs) {
                            FWIcon("lucide-refresh-cw", size: 13)
                            Text("刷新")
                        }
                    }
                    .buttonStyle(FWSecondaryButtonStyle())
                    .disabled(loading)
                }
            },
            bar: {
                FWSegmentedControl(
                    options: PaperTab.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                    selection: $tab
                )
                .frame(maxWidth: 480, alignment: .leading)
            },
            content: {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                if let status { StatusMessage(text: status) }
                if loading && chain == nil { PaperSkeletonView() }
                else {
                    switch tab {
                    case .ledger: LedgerView(model: model, paper: account)
                    case .strategy: PaperStrategyWorkspace(model: model, changed: { await load() })
                    case .cash: CashWorkspace(model: model, chain: chain, refresh: { await load() })
                    }
                }
            }
        )
        .task(id: model.activeAccountID) { await load() }
        .sheet(item: $sheet) { item in
            switch item {
            case .cash: CashOperationSheet(model: model, paper: account) { message in status = message; await load() }
            case .fill: FillEntrySheet(model: model) { status = "模拟成交已记入台账。"; await load() }
            }
        }
    }

    func load() async {
        loading = true; error = nil
        do { chain = try await model.api.request("/api/paper/chain", account: model.activeAccountID) }
        catch { self.error = error.fireWatchMessage }
        loading = false
    }
}

struct PaperSkeletonView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                    ForEach(0..<3, id: \.self) { _ in
                        GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { LoadingBlock(rows: 3) } }
                    }
                }
                HStack(alignment: .top, spacing: FWSpacing.xl) {
                    GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "当前持仓"); LoadingBlock(rows: 4) } }
                    GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "成交台账"); LoadingBlock(rows: 5) } }.frame(width: 280)
                }
            }
        }
    }
}

private enum PaperSheet: String, Identifiable { case cash, fill; var id: String { rawValue } }

struct LedgerView: View {
    @ObservedObject var model: AppModel
    let paper: JSONValue?
    @State private var selected: JSONValue?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                let wallets = paper?["wallets"]?.arrayValue ?? []
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                    ForEach(Array(wallets.enumerated()), id: \.offset) { _, wallet in
                        let currency = wallet["currency"]?.stringValue ?? "CNY"
                        GlassPanel {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                Label(currency, systemImage: "banknote").font(.headline)
                                Text(Money.format(wallet["cash"]?.intValue ?? 0, currency: currency)).font(.title2.bold()).monospacedDigit()
                                    .padding(.vertical, FWSpacing.xs)
                                Text("可用模拟资金").font(.caption).foregroundStyle(.secondary)
                                HStack(spacing: FWSpacing.lg) { MetricView(label: "净入金", value: RecordText.value(wallet["net_contributions"], key: "net_contributions", currency: currency))
                                    MetricView(label: "已实现", value: RecordText.value(wallet["realized"], key: "realized", currency: currency)) }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    }
                }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        SectionHeader(title: "当前持仓")
                        RecordTable(columns: [RecordColumn(key: "symbol", title: "证券代码", width: 112),
                            RecordColumn(key: "currency", title: "币种", width: 64), RecordColumn(key: "quantity", title: "数量（股）"),
                            RecordColumn(key: "basis", title: "含费成本")], rows: paper?["positions"]?.arrayValue ?? [])
                    }
                }
                HStack(alignment: .top, spacing: FWSpacing.xl) {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "成交台账")
                            RecordTable(columns: [RecordColumn(key: "filled_at", title: "时间", width: 168),
                                RecordColumn(key: "symbol", title: "证券代码", width: 96), RecordColumn(key: "side", title: "方向", width: 56),
                                RecordColumn(key: "quantity", title: "股数", width: 72), RecordColumn(key: "price", title: "价格", width: 80),
                                RecordColumn(key: "amount", title: "金额"), RecordColumn(key: "realized", title: "已实现")],
                                rows: paper?["fills"]?.arrayValue ?? [], onSelect: { selected = $0 })
                        }
                    }
                    if selected != nil {
                        GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "成交凭据"); RecordInspector(value: selected) } }.frame(width: 280)
                    }
                }
            }
        }
    }
}

struct CashWorkspace: View {
    @ObservedObject var model: AppModel
    let chain: JSONValue?
    let refresh: () async -> Void
    @State private var transfers: [JSONValue] = []
    @State private var currency = "CNY"
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                HStack(alignment: .top, spacing: FWSpacing.xl) {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "个人钱包", subtitle: "外部虚拟资金与账户资金分层管理")
                            RecordTable(columns: [RecordColumn(key: "currency", title: "币种"), RecordColumn(key: "balance", title: "钱包余额"),
                                RecordColumn(key: "contributed", title: "累计充值")], rows: chain?["wallet"]?["wallets"]?.arrayValue ?? [])
                        }
                    }
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "账户绑定与费率")
                            if chain?["bound"]?.boolValue == true { RecordInspector(value: chain?["broker"]) }
                            else { Text("本机研究账户使用手工费用；登录账户可配置证券公司费率。").foregroundStyle(.secondary) }
                        }
                    }
                }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        HStack {
                            SectionHeader(title: "钱包流水")
                            Spacer()
                            FWDropdown(
                                selection: $currency,
                                options: ["CNY", "USD", "HKD", "JPY", "KRW", "SGD"].map { FWDropdownOption(value: $0, label: $0) },
                                minWidth: 100
                            )
                        }
                        RecordTable(columns: [RecordColumn(key: "created_at", title: "时间", width: 180), RecordColumn(key: "route", title: "方向"),
                            RecordColumn(key: "currency", title: "币种", width: 72), RecordColumn(key: "delta", title: "变动"),
                            RecordColumn(key: "balance", title: "余额")], rows: chain?["wallet"]?["items"]?.arrayValue ?? [], currency: currency)
                        SectionHeader(title: "账户资金流水")
                        RecordTable(columns: [RecordColumn(key: "created_at", title: "时间", width: 180), RecordColumn(key: "kind", title: "类型"),
                            RecordColumn(key: "delta", title: "变动"), RecordColumn(key: "balance", title: "余额")], rows: transfers, currency: currency)
                    }
                }
                if let error { ErrorBanner(text: error) { Task { await loadTransfers() } } }
            }
        }.task(id: "\(model.activeAccountID)-\(currency)") { await loadTransfers() }
    }

    func loadTransfers() async {
        do { transfers = try await model.api.request("/api/paper/transfers?currency=\(currency)", account: model.activeAccountID)["items"]?.arrayValue ?? [] }
        catch { self.error = error.fireWatchMessage }
    }
}

struct CashOperationSheet: View {
    @ObservedObject var model: AppModel
    let paper: JSONValue?
    let done: (String) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var operation = "transfer"
    @State private var currency = "CNY"
    @State private var direction = "deposit"
    @State private var amount = "10000"
    @State private var route = "external"
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            PageHeader(title: "模拟资金操作", subtitle: "本地虚拟资金划转与初始化，仅作用于模拟盘")
            FWSegmentedControl(
                options: [FWSegmentedOption(value: "transfer", label: "账户划转"), FWSegmentedOption(value: "wallet", label: "钱包充值/提取"), FWSegmentedOption(value: "fund", label: "初始化资金")],
                selection: $operation
            )
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                FWFormRow(label: "币种", labelWidth: 116) {
                    FWDropdown(selection: $currency, options: ["CNY", "USD", "HKD", "JPY", "KRW", "SGD"].map { FWDropdownOption(value: $0, label: $0) }, minWidth: 160)
                }
                if operation != "fund" {
                    FWFormRow(label: "方向", labelWidth: 116) {
                        FWDropdown(selection: $direction, options: directionOptions, minWidth: 160)
                    }
                }
                if operation == "transfer" {
                    FWFormRow(label: "来源", labelWidth: 116) {
                        FWSegmentedControl(
                            options: [FWSegmentedOption(value: "external", label: "外部虚拟资金"), FWSegmentedOption(value: "wallet", label: "个人钱包")],
                            selection: $route
                        )
                    }
                }
                FWFormRow(label: operation == "fund" ? "期初资金（元）" : "金额（元）", labelWidth: 116) {
                    TextField("0.00", text: $amount).textFieldStyle(GlassTextFieldStyle())
                }
            }
            if let error { ErrorBanner(text: error) }
            HStack { Spacer(); Button("取消") { dismiss() }.buttonStyle(FWSecondaryButtonStyle()); Button("确认") { Task { await submit() } }.buttonStyle(FWPrimaryButtonStyle()).disabled(busy || !valid) }
        }.padding(FWSpacing.xxl).frame(width: 540).onChange(of: operation) { _, value in direction = value == "wallet" ? "topup" : "deposit"; error = nil }
    }
    var directionOptions: [FWDropdownOption<String>] {
        if operation == "wallet" {
            return [FWDropdownOption(value: "topup", label: "充值"), FWDropdownOption(value: "withdraw", label: "提取")]
        }
        return [FWDropdownOption(value: "deposit", label: "转入账户"), FWDropdownOption(value: "withdraw", label: "转出账户")]
    }
    var valid: Bool { guard let cents = Money.cents(from: amount) else { return false }; return operation == "fund" || cents > 0 }
    func submit() async {
        guard valid, let cents = Money.cents(from: amount) else { error = "请输入有效的金额，最多两位小数。"; return }
        busy = true; error = nil
        let body = JSONValue.object(operation == "fund" ? ["currency": .text(currency), "initial": .text(amount)] :
            ["currency": .text(currency), "direction": .text(direction), "amount": .text(amount), "route": .text(route), "request_id": .text(UUID().uuidString.lowercased())])
        do {
            _ = try await model.api.request("/api/paper/\(operation)", method: "POST", body: operation == "fund" ? body : body, account: model.activeAccountID)
            await done("已处理 \(Money.format(cents, currency: currency)) 的模拟资金操作。"); dismiss()
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
}

struct FillEntrySheet: View {
    @ObservedObject var model: AppModel
    let done: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var symbol = ""
    @State private var side = "buy"
    @State private var quantity = "100"
    @State private var price = ""
    @State private var fee = "0"
    @State private var note = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            PageHeader(title: "录入模拟成交", subtitle: "用于复盘与验证，不会下单。数量须为整数，价格最多四位小数。")
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                FWFormRow(label: "证券代码", labelWidth: 116) { TextField("例如 sh600519", text: $symbol).textFieldStyle(GlassTextFieldStyle()).onChange(of: symbol) { _, value in
                    if let quote = model.quotes[value], let current = quote.price { price = String(current) }
                } }
                FWFormRow(label: "方向", labelWidth: 116) {
                    FWSegmentedControl(options: [FWSegmentedOption(value: "buy", label: "买入"), FWSegmentedOption(value: "sell", label: "卖出")], selection: $side)
                        .frame(maxWidth: 220, alignment: .leading)
                }
                FWFormRow(label: "成交数量（股）", labelWidth: 116) { TextField("100", text: $quantity).textFieldStyle(GlassTextFieldStyle()) }
                FWFormRow(label: "成交单价", labelWidth: 116) { TextField("0.0000", text: $price).textFieldStyle(GlassTextFieldStyle()) }
                if model.account.id == "default" { FWFormRow(label: "费用", labelWidth: 116) { TextField("0.00", text: $fee).textFieldStyle(GlassTextFieldStyle()) } }
                FWFormRow(label: "交易笔记", labelWidth: 116, alignment: .top) { TextEditor(text: $note).fwEditorBox(minHeight: 88) }
            }
            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                Text("确认前核对").font(.headline)
                Text("账户：\(model.account.name) · 市场：\(model.market.title) · 币种：\(model.quotes[symbol]?.currency ?? model.market.currency)")
                Text("方向：\(side == "buy" ? "买入" : "卖出") · 数量：\(quantity) 股")
                Text("预估成交额：\(estimatedAmount) · 预估费用：\(Money.format(Money.cents(from: fee) ?? 0, currency: model.quotes[symbol]?.currency ?? model.market.currency))")
                if model.userID != nil { Text("登录账户的实际费用由后端按已保存费率计算。").font(.caption).foregroundStyle(.secondary) }
            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).glassInset()
            if let error { ErrorBanner(text: error) }
            HStack { Spacer(); Button("取消") { dismiss() }.buttonStyle(FWSecondaryButtonStyle()); Button("记录模拟成交") { Task { await submit() } }.buttonStyle(FWPrimaryButtonStyle()).disabled(busy || !valid) }
        }.padding(FWSpacing.xxl).frame(width: 520).onAppear { symbol = model.account.stocks.first?.symbol ?? ""; if let current = model.quotes[symbol]?.price { price = String(current) } }
    }
    var valid: Bool { !symbol.isEmpty && Int(quantity) != nil && Double(price) != nil && Money.cents(from: fee) != nil }
    var estimatedAmount: String {
        guard let price = Double(price), let count = Int(quantity), price > 0, count > 0 else { return "—" }
        let cents = Int((price * Double(count) * 100).rounded())
        return Money.format(cents, currency: model.quotes[symbol]?.currency ?? model.market.currency)
    }
    func submit() async {
        guard let count = Int(quantity), count > 0 else { error = "数量须为正整数。"; return }
        busy = true; error = nil
        let body = JSONValue.object(["request_id": .text(UUID().uuidString.lowercased()), "symbol": .text(symbol), "side": .text(side),
            "quantity": .number(Double(count)), "price": .text(price), "fee": .text(fee), "note": .text(note)])
        do { _ = try await model.api.request("/api/paper/fills", method: "POST", body: body, account: model.activeAccountID); await done(); dismiss() }
        catch { self.error = error.fireWatchMessage }
        busy = false
    }
}

struct PaperStrategyWorkspace: View {
    @ObservedObject var model: AppModel
    let changed: () async -> Void
    @State private var strategies: [JSONValue] = []
    @State private var runs: [JSONValue] = []
    @State private var plans: [JSONValue] = []
    @State private var strategyID = ""
    @State private var planID = ""
    @State private var controls: JSONValue?
    @State private var performance: JSONValue?
    @State private var preview: JSONValue?
    @State private var matching = "open"
    @State private var loading = true
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?
    @State private var deployOpen = false
    @State private var deployRun = ""
    @State private var deployVariant = "top"
    @State private var reason = ""

    var strategy: JSONValue? { strategies.first { $0["id"]?.stringValue == strategyID } }
    var plan: JSONValue? { plans.first { $0["id"]?.stringValue == planID } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                if let status { StatusMessage(text: status) }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        HStack { SectionHeader(title: "策略与计划"); Spacer(); Button("从回测接入") { Task { await prepareDeploy() } }.buttonStyle(FWPrimaryButtonStyle()) }
                        if strategies.isEmpty && !loading { EmptyState(title: "尚未接入策略", detail: "选择一条已保存的回测记录，生成下一交易日模拟计划。") }
                        if !strategies.isEmpty {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                FWFormRow(label: "已接入策略") {
                                    FWDropdown(
                                        selection: $strategyID,
                                        options: strategies.map { row in
                                            FWDropdownOption(
                                                value: row["id"]?.stringValue ?? "",
                                                label: "\(row["definition"]?["name"]?.stringValue ?? row["label"]?.stringValue ?? "回测策略") · \(row["variant"]?.stringValue ?? "top")"
                                            )
                                        },
                                        minWidth: 360
                                    )
                                    .onChange(of: strategyID) { _, _ in planID = ""; preview = nil; Task { await loadPlans() } }
                                }
                                FWFormRow(label: "模拟计划") {
                                    FWDropdown(
                                        selection: $planID,
                                        options: plans.map { row in
                                            FWDropdownOption(value: row["id"]?.stringValue ?? "", label: "\(row["signal_day"]?.stringValue ?? "—") → \(row["execution_day"]?.stringValue ?? "—")")
                                        },
                                        placeholder: "暂无模拟计划",
                                        minWidth: 360
                                    )
                                    .onChange(of: planID) { _, _ in preview = nil }
                                }
                            }
                        }
                    }
                }
                if model.market != .CN {
                    GlassPanel { EmptyState(title: "策略执行目前面向 A 股", detail: "切换至 A 股市场后可生成和确认模拟计划。") }
                } else if !strategies.isEmpty {
                    ControlPanel(controls: controls, reason: $reason, busy: busy, action: control)
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "开盘计划", subtitle: plan?["can_execute"]?.boolValue == true ? "可确认执行" : "等待执行窗口")
                            HStack(spacing: FWSpacing.sm) {
                                Button("生成下一交易日计划") { Task { await action("prepare") } }.buttonStyle(FWSecondaryButtonStyle()).disabled(busy)
                                Text("撮合").font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                FWDropdown(selection: $matching, options: [FWDropdownOption(value: "open", label: "开盘价"), FWDropdownOption(value: "book_ioc", label: "对手一档 IOC")], minWidth: 140)
                                Button("开盘预检") { Task { await action("preview") } }.buttonStyle(FWSecondaryButtonStyle()).disabled(busy || plan == nil)
                                Button("确认模拟执行") { Task { await action("execute") } }.buttonStyle(FWPrimaryButtonStyle()).disabled(busy || plan?["can_execute"]?.boolValue != true)
                            }
                            if busy { ProgressView().controlSize(.small) }
                            if let plan {
                                Text("信号日 \(plan["signal_day"]?.stringValue ?? "—") · 执行日 \(plan["execution_day"]?.stringValue ?? "—") · 资金基准 \(RecordText.value(plan["capital"], key: "capital"))")
                                    .font(.callout).foregroundStyle(.secondary)
                                RecordTable(columns: [RecordColumn(key: "symbol", title: "证券代码", width: 100), RecordColumn(key: "side", title: "方向", width: 56),
                                    RecordColumn(key: "rank", title: "排名", width: 56), RecordColumn(key: "reference", title: "参考昨收"),
                                    RecordColumn(key: "reason", title: "信号依据"), RecordColumn(key: "state", title: "状态")],
                                    rows: plan["outcome"]?.arrayValue ?? plan["orders"]?.arrayValue ?? [])
                                let skipped = plan["skipped"]?.arrayValue ?? []
                                if !skipped.isEmpty { DisclosureGroup("计划筛除记录（\(skipped.count)）") { RecordTable(columns: [RecordColumn(key: "symbol", title: "代码"), RecordColumn(key: "reason", title: "原因")], rows: skipped) } }
                            } else { Text("尚无模拟计划，请先生成。").foregroundStyle(.secondary) }
                        }
                    }
                    if let preview {
                        let table = previewTable(preview)
                        GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.lg) { SectionHeader(title: "预检结果", subtitle: "执行时将重新核对行情与账户余额")
                            Text(previewCaption).font(.caption).foregroundStyle(.secondary)
                            HStack { MetricView(label: "预检前现金", value: RecordText.value(preview["cash_before"], key: "cash")); MetricView(label: "预检后现金", value: RecordText.value(preview["cash_after"], key: "cash")) }
                            RecordTable(columns: table.columns, rows: table.rows)
                            let riskyOrders = preview["orders"]?.arrayValue?.filter { $0["risk"] != nil } ?? []
                            if !riskyOrders.isEmpty {
                                Text("订单风控详情").font(.headline)
                                ForEach(Array(riskyOrders.enumerated()), id: \.offset) { _, order in
                                    if let risk = order["risk"] {
                                        GlassPanel {
                                            OrderRiskView(risk: risk)
                                        }
                                    }
                                }
                            }
                        } }
                    }
                    if let performance { StrategyPerformanceView(report: performance) }
                }
                if loading && strategies.isEmpty { GlassPanel { LoadingBlock(rows: 4) } }
            }
        }.task(id: model.activeAccountID) { await load() }.sheet(isPresented: $deployOpen) { deploySheet }
    }

    var deploySheet: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            PageHeader(title: "从回测接入模拟盘", subtitle: "选择一条已保存的回测记录生成模拟策略")
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                FWFormRow(label: "回测记录", labelWidth: 96) {
                    FWDropdown(
                        selection: $deployRun,
                        options: runs.map { run in
                            FWDropdownOption(value: run["id"]?.stringValue ?? "", label: "\(run["label"]?.stringValue ?? "A 股样本") · \(run["start"]?.stringValue ?? "") 至 \(run["end"]?.stringValue ?? "")")
                        },
                        minWidth: 360
                    )
                }
                FWFormRow(label: "执行版本", labelWidth: 96) {
                    FWSegmentedControl(
                        options: [FWSegmentedOption(value: "all", label: "所有确认信号"), FWSegmentedOption(value: "top", label: "同日第一名 / 集中度限制")],
                        selection: $deployVariant
                    )
                }
            }
            if let error { ErrorBanner(text: error) }
            HStack { Spacer(); Button("取消") { deployOpen = false }.buttonStyle(FWSecondaryButtonStyle()); Button("接入") { Task { await deploy() } }.buttonStyle(FWPrimaryButtonStyle()).disabled(deployRun.isEmpty || busy) }
        }.padding(FWSpacing.xxl).frame(width: 580)
    }

    func load() async {
        loading = true; error = nil
        do {
            strategies = try await model.api.request("/api/paper/strategies", account: model.activeAccountID).arrayValue ?? []
            strategyID = strategies.contains { $0["id"]?.stringValue == strategyID } ? strategyID : strategies.first?["id"]?.stringValue ?? ""
            controls = try await model.api.request("/api/paper/strategies/controls", account: model.activeAccountID)
            await loadPlans()
        } catch { self.error = error.fireWatchMessage }
        loading = false
    }
    func loadPlans() async {
        guard !strategyID.isEmpty else { plans = []; performance = nil; return }
        do {
            plans = try await model.api.request("/api/paper/strategies/\(strategyID)/plans", account: model.activeAccountID).arrayValue ?? []
            planID = plans.contains { $0["id"]?.stringValue == planID } ? planID : plans.first?["id"]?.stringValue ?? ""
            performance = try await model.api.request("/api/paper/strategies/\(strategyID)/performance", account: model.activeAccountID)
        } catch { self.error = error.fireWatchMessage }
    }
    func prepareDeploy() async {
        do {
            runs = try await model.api.request("/api/research/portfolio-backtests", account: model.activeAccountID).arrayValue ?? []
            deployRun = runs.first?["id"]?.stringValue ?? ""; deployOpen = true
        } catch { self.error = error.fireWatchMessage }
    }
    func deploy() async {
        busy = true
        do {
            let saved = try await model.api.request("/api/paper/strategies", method: "POST", body: .object(["run": .text(deployRun), "variant": .text(deployVariant)]), account: model.activeAccountID)
            strategyID = saved["id"]?.stringValue ?? ""; deployOpen = false; status = "回测策略已接入模拟盘。"; await load()
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func action(_ name: String) async {
        busy = true; error = nil; status = nil
        do {
            var path = "/api/paper/strategies/\(strategyID)/plans"
            if name != "prepare", let id = plan?["id"]?.stringValue { path += "/\(id)/\(name)" }
            var body: [String: JSONValue] = [:]
            if name != "prepare", let revision = plan?["revision"]?.intValue { body["revision"] = .number(Double(revision)) }
            if name != "prepare" && matching != "open" { body["matching"] = .text(matching) }
            let result = try await model.api.request(path, method: "POST", body: .object(body), account: model.activeAccountID, timeout: 120)
            if name == "preview" { preview = result; status = "预检完成，确认执行时会重新核对。" }
            else {
                if let id = result["id"]?.stringValue { planID = id }
                status = name == "execute" ? "模拟成交结果已记入台账。" : "下一交易日计划已保存。"; await loadPlans(); if name == "execute" { await changed() }
            }
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func control(_ name: String) async {
        guard let controls else { return }
        busy = true; error = nil
        var body: [String: JSONValue] = ["action": .text(name), "reason": .text(reason), "request_id": .text(UUID().uuidString.lowercased())]
        if let revision = controls["revision"]?.intValue { body["revision"] = .number(Double(revision)) }
        if let pending = controls["pending_key"]?.stringValue { body["pending_key"] = .text(pending) }
        do { _ = try await model.api.request("/api/paper/strategies/controls", method: "POST", body: .object(body), account: model.activeAccountID); status = "账户级风控状态已更新。"; reason = ""; await load() }
        catch { self.error = error.fireWatchMessage }
        busy = false
    }

    var previewCaption: String {
        guard let orders = preview?["orders"]?.arrayValue else { return "—" }
        let ready = orders.filter { $0["state"]?.stringValue == "ready" }.count
        let partial = orders.filter { $0["state"]?.stringValue == "partial_ready" }.count
        let unfilled = orders.filter { $0["state"]?.stringValue == "unfilled" }.count
        let blocked = orders.filter { $0["state"]?.stringValue == "blocked" }.count
        var parts = ["\(preview?["as_of"]?.stringValue ?? "—") 上海时间", "可成交 \(ready) 笔"]
        if partial > 0 { parts.append("可部分成交 \(partial) 笔") }
        if unfilled > 0 { parts.append("即时撤回 \(unfilled) 笔") }
        parts.append("拦截 \(blocked) 笔")
        return parts.joined(separator: " · ")
    }

    func previewTable(_ preview: JSONValue) -> (columns: [RecordColumn], rows: [JSONValue]) {
        let audited = preview["orders"]?.arrayValue?.contains { $0["risk"] != nil } ?? false
        let book = matching == "book_ioc"
        var columns: [RecordColumn] = [RecordColumn(key: "symbol", title: "证券代码"), RecordColumn(key: "state", title: "预检结果"),
            RecordColumn(key: "quantity", title: "预计股数"), RecordColumn(key: "price", title: "预计价格"),
            RecordColumn(key: "amount", title: "成交金额"), RecordColumn(key: "fee", title: "预计费用")]
        if audited { columns.append(RecordColumn(key: "approved_quantity", title: "风控核准", width: 80)) }
        if book { columns.append(RecordColumn(key: "book_text", title: "盘口与余量")) }
        let rows: [JSONValue] = preview["orders"]?.arrayValue?.map { order in
            var copy = order.objectValue ?? [:]
            if let risk = order["risk"], let approved = risk["approved_quantity"] {
                copy["approved_quantity"] = approved
            }
            if book, let bookInfo = order["book"] {
                copy["book_text"] = .text("委托 \(order["requested_quantity"]?.displayText ?? "—") 股 · 余 \(order["remaining_quantity"]?.displayText ?? "—") 股 · \(bookEvidence(bookInfo))")
            }
            return JSONValue.object(copy)
        } ?? []
        return (columns, rows)
    }

    func bookEvidence(_ book: JSONValue) -> String {
        let bid = book["bid"]?.arrayValue?.first?.doubleValue
        let ask = book["ask"]?.arrayValue?.first?.doubleValue
        var parts: [String] = []
        if let bid { parts.append("买一 \(String(format: "%.2f", bid))") }
        if let ask { parts.append("卖一 \(String(format: "%.2f", ask))") }
        return parts.isEmpty ? "盘口待核对" : parts.joined(separator: " · ")
    }
}

struct ControlPanel: View {
    let controls: JSONValue?
    @Binding var reason: String
    let busy: Bool
    let action: (String) async -> Void
    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "账户级风控", subtitle: controls?["paused_by"]?.stringValue == nil ? "策略可运行" : "当前已暂停")
                Text(scopeCaption).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: FWSpacing.sm) { TextField("操作原因（会记录到风控事件）", text: $reason).textFieldStyle(GlassTextFieldStyle())
                    Button(controls?["paused_by"]?.stringValue == nil ? "暂停策略" : "恢复策略") { Task { await action(controls?["paused_by"]?.stringValue == nil ? "pause" : "resume") } }.buttonStyle(FWSecondaryButtonStyle()).disabled(busy)
                    Button("撤销待执行计划") { Task { await action("cancel_pending") } }.buttonStyle(FWSecondaryButtonStyle()).disabled(busy) }
                if let events = controls?["events"]?.arrayValue, !events.isEmpty {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        Text("风控事件历史").font(.headline)
                        VStack(alignment: .leading, spacing: FWSpacing.xs) {
                            ForEach(Array(events.enumerated()), id: \.offset) { _, event in
                                HStack(alignment: .top, spacing: FWSpacing.md) {
                                    Badge(text: eventLabel(event["action"]), tone: eventTone(event["action"]))
                                    VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                                        Text("\(event["at"]?.stringValue ?? "—") · 操作 #\(event["seq"]?.displayText ?? "—")\(event["orders"] != nil ? " · 撤回 \(event["orders"]?.displayText ?? "") 笔委托" : "")")
                                            .font(.caption).foregroundStyle(.secondary)
                                        if let reasonText = event["reason"]?.stringValue, !reasonText.isEmpty {
                                            Text(reasonText).font(.caption)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    var scopeCaption: String {
        let plans = controls?["plans"]?.intValue ?? 0
        let orders = controls?["orders"]?.intValue ?? 0
        return "A 股模拟策略 · \(plans) 个待执行计划 · \(orders) 笔委托"
    }

    func eventLabel(_ value: JSONValue?) -> String {
        switch value?.stringValue {
        case "pause": return "暂停开仓"
        case "resume": return "恢复开仓"
        case "cancel_pending": return "批量撤单"
        default: return value?.stringValue ?? "—"
        }
    }

    func eventTone(_ value: JSONValue?) -> Color {
        switch value?.stringValue {
        case "pause": return .orange
        case "resume": return .green
        case "cancel_pending": return .red
        default: return .secondary
        }
    }
}

struct StrategyPerformanceView: View {
    let report: JSONValue
    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "策略收盘绩效", subtitle: "按可核对的收盘价计算")
                Text(countsCaption).font(.caption).foregroundStyle(.secondary)
                if report["counts"]?.objectValue?["awaiting_close"]?.intValue ?? 0 > 0 {
                    Text("本交易日已成交 \(report["counts"]?["awaiting_close"]?.displayText ?? "") 笔，收盘后计入绩效。").font(.caption).foregroundStyle(.secondary)
                }
                let summary = report["summary"]
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: FWSpacing.md)], spacing: FWSpacing.lg) {
                    MetricView(label: "累计净盈亏", value: RecordText.value(summary?["pnl"], key: "pnl"))
                    MetricView(label: "已实现", value: RecordText.value(summary?["realized"], key: "realized"))
                    MetricView(label: "浮动盈亏", value: RecordText.value(summary?["unrealized"], key: "unrealized"))
                    MetricView(label: "最大回撤额", value: RecordText.value(summary?["drawdown"], key: "drawdown"))
                }
                Text(coverageCaption).font(.caption).foregroundStyle(.secondary)
                if (summary?["intervened"]?.intValue ?? 0) > 0 {
                    Text("\(summary?["intervened"]?.displayText ?? "") 次持仓出现账户其他成交，介入后累计盈亏和全期回撤待核对。").font(.caption).foregroundStyle(.orange)
                }
                if let peak = summary?["peak_day"]?.stringValue, let trough = summary?["trough_day"]?.stringValue, (summary?["drawdown"]?.intValue ?? 0) > 0 {
                    Text("最大收盘回撤区间 · \(peak) 至 \(trough)").font(.caption).foregroundStyle(.secondary)
                }
                if let missing = report["missing_calendar_years"]?.arrayValue, !missing.isEmpty {
                    Text("交易日历待核对 · " + missing.compactMap(\.stringValue).joined(separator: "、")).font(.caption).foregroundStyle(.orange)
                }
                if let issues = report["issues"]?.arrayValue, !issues.isEmpty {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        Text("待核对记录（\(issues.count)）").font(.headline)
                        RecordTable(columns: [RecordColumn(key: "day", title: "交易日", width: 120), RecordColumn(key: "symbol", title: "证券代码", width: 100),
                            RecordColumn(key: "reason", title: "原因"), RecordColumn(key: "plan", title: "计划", width: 80)], rows: issues)
                    }
                }
                if let rounds = report["rounds"]?.arrayValue, !rounds.isEmpty {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        Text("持仓与平仓明细（\(rounds.count)）").font(.headline)
                        RecordTable(columns: [RecordColumn(key: "symbol", title: "证券代码", width: 100), RecordColumn(key: "opened", title: "买入日", width: 120),
                            RecordColumn(key: "state", title: "状态", width: 120), RecordColumn(key: "quantity", title: "股数", width: 80),
                            RecordColumn(key: "cost", title: "含费成本"), RecordColumn(key: "market_value", title: "市值／卖出净额"),
                            RecordColumn(key: "profit", title: "净盈亏")], rows: rounds)
                    }
                }
                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                    Text("每日收盘盈亏").font(.headline)
                    RecordTable(columns: [RecordColumn(key: "date", title: "交易日"), RecordColumn(key: "realized", title: "已实现"),
                        RecordColumn(key: "unrealized", title: "浮动盈亏"), RecordColumn(key: "pnl", title: "累计净盈亏")], rows: report["daily"]?.arrayValue?.reversed() ?? [])
                }
            }
        }
    }

    var countsCaption: String {
        let counts = report["counts"]?.objectValue ?? [:]
        let filled = counts["filled"]?.intValue ?? 0
        let blocked = counts["blocked"]?.intValue ?? 0
        let cancelled = counts["cancelled"]?.intValue ?? 0
        let unconfirmed = counts["unconfirmed"]?.intValue ?? 0
        let fees = RecordText.value(counts["fees"], key: "fees")
        var parts = ["截至 \(report["as_of"]?.stringValue ?? "—") 收盘", "成交 \(filled) 笔", "拦截 \(blocked) 笔", "撤单 \(cancelled) 笔", "到期未确认 \(unconfirmed) 笔", "成交费用 \(fees)"]
        if let partial = counts["partial"]?.intValue, partial > 0 { parts.append("部分成交 \(partial) 笔") }
        if let unfilled = counts["unfilled"]?.intValue, unfilled > 0 { parts.append("即时未成交 \(unfilled) 笔") }
        return parts.joined(separator: " · ")
    }

    var coverageCaption: String {
        let summary = report["summary"]?.objectValue ?? [:]
        let open = summary["open"]?.intValue ?? 0
        let marked = summary["marked"]?.intValue ?? 0
        let closed = summary["closed"]?.intValue ?? 0
        let complete = summary["complete_days"]?.intValue ?? 0
        let total = (report["daily"]?.arrayValue ?? []).count
        let coverage = open > 0 ? "持仓收盘估值 \(marked)/\(open) 只" : "当前无策略持仓"
        return "已平仓 \(closed) 次 · \(coverage) · 可核对盈亏 \(complete)/\(total) 个交易日"
    }
}

struct OrderRiskView: View {
    let risk: JSONValue
    var status: String {
        if !(risk["missing_marks"]?.arrayValue ?? []).isEmpty { return "持仓待估值" }
        guard let approved = risk["approved_quantity"]?.intValue else { return "未获额度" }
        guard let requested = risk["requested_quantity"]?.intValue else { return "—" }
        if approved < requested { return "已缩量" }
        return "通过"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            HStack {
                Label(status, systemImage: status == "通过" ? "checkmark.shield" : "exclamationmark.shield")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(statusColor)
                Spacer()
                Text("预算 \(risk["requested_quantity"]?.displayText ?? "—") 股 · 核准 \(risk["approved_quantity"]?.displayText ?? "—") 股")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: FWSpacing.lg) {
                MetricView(label: "预检前现金", value: RecordText.value(risk["cash_before"], key: "cash"))
                MetricView(label: "本单预算", value: RecordText.value(risk["budget"], key: "cash"))
                if let before = risk["nav_before"], let after = risk["nav_after"] {
                    MetricView(label: "NAV", value: "\(RecordText.value(before, key: "cash")) → \(RecordText.value(after, key: "cash"))")
                }
            }
            if let matched = risk["matched_quantity"]?.intValue, matched > 0 {
                Text("撮合 \(matched) 股 · 金额 \(RecordText.value(risk["matched_amount"], key: "amount")) · 费用 \(RecordText.value(risk["matched_fee"], key: "fee")) · 开盘估值 \(RecordText.value(risk["matched_open_value"], key: "value"))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let limits = risk["limits"]?.arrayValue, !limits.isEmpty {
                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                    Text("敞口限额").font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(limits.enumerated()), id: \.offset) { _, limit in
                        HStack {
                            Text(limitName(limit)).font(.callout)
                            Text("\(limit["pct"]?.displayText ?? "—")%").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text("\(RecordText.value(limit["before"], key: "value")) → \(RecordText.value(limit["after"], key: "value")) / 上限 \(RecordText.value(limit["ceiling"], key: "value"))")
                                .font(.caption).monospacedDigit()
                            if limit["binding"]?.boolValue == true {
                                Text("原委托超限").font(.caption2).padding(.horizontal, FWSpacing.xs).padding(.vertical, FWSpacing.xxs)
                                    .background(.orange.opacity(0.2), in: Capsule())
                            }
                        }
                    }
                }
            }
            if let missing = risk["missing_marks"]?.arrayValue, !missing.isEmpty {
                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                    Text("持仓开盘估值待核对").font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(missing.enumerated()), id: \.offset) { _, item in
                        Text("\(item["symbol"]?.stringValue ?? "—") · \(item["reason"]?.stringValue ?? "—")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let holdings = risk["holdings"]?.arrayValue, !holdings.isEmpty {
                DisclosureGroup("开盘持仓估值（\(holdings.count)）") {
                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                        ForEach(Array(holdings.enumerated()), id: \.offset) { _, stock in
                            Text("\(displayTicker(stock["symbol"]?.stringValue ?? "")) · \(stock["quantity"]?.displayText ?? "—") 股 · \(RecordText.value(stock["value"], key: "value"))\(holdingGroups(stock))")
                                .font(.caption).monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    func limitName(_ limit: JSONValue) -> String {
        let name = limit["name"]?.stringValue ?? "—"
        guard limit["key"]?.stringValue == "stock_exposure_pct" else { return name }
        return displayTicker(name)
    }

    func holdingGroups(_ stock: JSONValue) -> String {
        guard let groups = stock["groups"]?.arrayValue, !groups.isEmpty else { return "" }
        return " · " + groups.compactMap { $0.stringValue }.joined(separator: " · ")
    }

    var statusColor: Color {
        switch status {
        case "通过": .green
        case "已缩量", "持仓待估值": .orange
        default: .red
        }
    }
}

private func displayTicker(_ symbol: String) -> String {
    symbol.replacingOccurrences(of: "sh", with: "").replacingOccurrences(of: "sz", with: "").replacingOccurrences(of: "bj", with: "")
}
