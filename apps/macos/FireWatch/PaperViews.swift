import SwiftUI

private enum PaperTab: String, CaseIterable, Identifiable {
    case ledger, strategy, cash
    var id: String { rawValue }
    var title: String { switch self { case .ledger: "持仓与成交"; case .strategy: "策略执行"; case .cash: "钱包与流水" } }
}

struct PaperView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var paperStore: PaperStore
    @State private var tab = PaperTab.ledger
    @State private var sheet: PaperSheet?

    var account: PaperAccountDTO? { paperStore.chain?.account }
    var body: some View {
        FWPage(
            title: "模拟盘",
            subtitle: "仅记录本地模拟资金与模拟成交，不会向证券公司发送订单",
            scrolls: false,
            trailing: {
                HStack(spacing: FWSpacing.sm) {
                    Button("资金操作") { sheet = .cash }.buttonStyle(FWSecondaryButtonStyle())
                    Button("录入模拟成交") { sheet = .fill }.buttonStyle(FWPrimaryButtonStyle())
                    Button { Task { await reload() } } label: {
                        HStack(spacing: FWSpacing.xs) {
                            FWIcon("lucide-refresh-cw", size: 13)
                            Text("刷新")
                        }
                    }
                    .buttonStyle(FWSecondaryButtonStyle())
                    .disabled(paperStore.loading)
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
                if let error = paperStore.error { ErrorBanner(text: error) { Task { await reload() } } }
                if let status = paperStore.status { StatusMessage(text: status) }
                if paperStore.loading && paperStore.chain == nil { PaperSkeletonView() }
                else {
                    switch tab {
                    case .ledger: LedgerView(account: account)
                    case .strategy: PaperStrategyWorkspace(model: model, changed: { await reload() })
                    case .cash: CashWorkspace(model: model, chain: paperStore.chain, refresh: { await reload() })
                    }
                }
            }
        )
        .task(id: model.activeAccountID) { await reload() }
        .sheet(item: $sheet) { item in
            switch item {
            case .cash: CashOperationSheet(model: model) { message in paperStore.status = message; await reload() }
            case .fill: FillEntrySheet(model: model) { paperStore.status = "模拟成交已记入台账。"; await reload() }
            }
        }
    }

    func reload() async {
        await paperStore.loadChain(account: model.activeAccountID)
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
    let account: PaperAccountDTO?
    @State private var selectedFill: PaperFillDTO?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                    ForEach(account?.wallets ?? []) { wallet in
                        GlassPanel {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                Label(wallet.currency, systemImage: "banknote").font(.headline)
                                Text(Money.format(wallet.cash?.int ?? 0, currency: wallet.currency)).font(.title2.bold()).monospacedDigit()
                                    .padding(.vertical, FWSpacing.xs)
                                Text("可用模拟资金").font(.caption).foregroundStyle(.secondary)
                                HStack(spacing: FWSpacing.lg) { MetricView(label: "净入金", value: Money.format(wallet.netContributions?.int ?? 0, currency: wallet.currency))
                                    MetricView(label: "已实现", value: Money.format(wallet.realized?.int ?? 0, currency: wallet.currency)) }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    }
                }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        SectionHeader(title: "当前持仓")
                        FWDataTable<FWTableJSONRow>(
                            columns: fwJSONTableColumns([
                                (key: "symbol", title: "证券代码", numeric: false, signed: false),
                                (key: "currency", title: "币种", numeric: false, signed: false),
                                (key: "quantity", title: "数量（股）", numeric: true, signed: false),
                                (key: "basis", title: "含费成本", numeric: true, signed: false),
                            ]),
                            rows: fwJSONRows(jsonRows(account?.positions ?? [])),
                            emptyText: "暂无持仓记录"
                        )
                    }
                }
                HStack(alignment: .top, spacing: FWSpacing.xl) {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "成交台账")
                            FWDataTable<FWTableJSONRow>(
                                columns: fwJSONTableColumns([
                                    (key: "filled_at", title: "时间", numeric: false, signed: false),
                                    (key: "symbol", title: "证券代码", numeric: false, signed: false),
                                    (key: "side", title: "方向", numeric: false, signed: false),
                                    (key: "quantity", title: "股数", numeric: true, signed: false),
                                    (key: "price", title: "价格", numeric: true, signed: false),
                                    (key: "amount", title: "金额", numeric: true, signed: false),
                                    (key: "realized", title: "已实现", numeric: true, signed: true),
                                ]),
                                rows: fwJSONRows(jsonRows(account?.fills ?? [])),
                                emptyText: "暂无成交记录",
                                onRowTap: { row in
                                    let filledAt = row.fields["filled_at"]?.stringValue
                                    let symbol = row.fields["symbol"]?.stringValue
                                    selectedFill = account?.fills.first { $0.filledAt == filledAt && $0.symbol == symbol }
                                })
                        }
                    }
                    if let selectedFill {
                        GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "成交凭据"); RecordInspector(value: .object([
                            "时间": .text(selectedFill.filledAt), "证券代码": .text(selectedFill.symbol), "方向": .text(selectedFill.side),
                            "数量": .number(Double(selectedFill.quantity?.int ?? 0)), "价格": .number(Double(selectedFill.price?.int ?? 0)),
                            "金额": .number(Double(selectedFill.amount?.int ?? 0)), "已实现": .number(Double(selectedFill.realized?.int ?? 0)),
                        ])) } }.frame(width: 280)
                    }
                }
            }
        }
    }
}

struct CashWorkspace: View {
    @ObservedObject var model: AppModel
    let chain: PaperChainDTO?
    let refresh: () async -> Void
    @State private var currency = "CNY"
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                HStack(alignment: .top, spacing: FWSpacing.xl) {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "个人钱包", subtitle: "外部虚拟资金与账户资金分层管理")
                            FWDataTable<FWTableJSONRow>(
                                columns: fwJSONTableColumns([
                                    (key: "currency", title: "币种", numeric: false, signed: false),
                                    (key: "balance", title: "钱包余额", numeric: true, signed: false),
                                    (key: "contributed", title: "累计充值", numeric: true, signed: false),
                                ]),
                                rows: fwJSONRows(jsonRows(chain?.wallet?.wallets ?? [])),
                                emptyText: "暂无钱包记录"
                            )
                        }
                    }
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "账户绑定与费率")
                            if chain?.bound == true, let broker = chain?.broker {
                                RecordInspector(value: .object([
                                    "账户": .text(broker.name), "券商": .text(broker.broker),
                                    "买入费率": .text("\(broker.buyBps?.double ?? 0)%"), "卖出费率": .text("\(broker.sellBps?.double ?? 0)%"),
                                    "最低费用": .text(Money.format(broker.minimum?.int ?? 0)),
                                ]))
                            } else { Text("本机研究账户使用手工费用；登录账户可配置证券公司费率。").foregroundStyle(.secondary) }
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
                        FWDataTable<FWTableJSONRow>(
                            columns: fwJSONTableColumns([
                                (key: "created_at", title: "时间", numeric: false, signed: false),
                                (key: "route", title: "方向", numeric: false, signed: false),
                                (key: "currency", title: "币种", numeric: false, signed: false),
                                (key: "delta", title: "变动", numeric: true, signed: true),
                                (key: "balance", title: "余额", numeric: true, signed: false),
                            ]),
                            rows: fwJSONRows(jsonRows(chain?.wallet?.items ?? [])),
                            emptyText: "暂无钱包流水"
                        )
                        SectionHeader(title: "账户资金流水")
                        FWDataTable<FWTableJSONRow>(
                            columns: fwJSONTableColumns([
                                (key: "created_at", title: "时间", numeric: false, signed: false),
                                (key: "kind", title: "类型", numeric: false, signed: false),
                                (key: "delta", title: "变动", numeric: true, signed: true),
                                (key: "balance", title: "余额", numeric: true, signed: false),
                            ]),
                            rows: fwJSONRows(jsonRows(model.paperStore.transfers)),
                            emptyText: "暂无账户资金流水"
                        )
                    }
                }
                if let error { ErrorBanner(text: error) { Task { await loadTransfers() } } }
            }
        }.task(id: "\(model.activeAccountID)-\(currency)") { await loadTransfers() }
    }

    func loadTransfers() async {
        await model.paperStore.loadTransfers(currency: currency, account: model.activeAccountID)
    }
}

struct CashOperationSheet: View {
    @ObservedObject var model: AppModel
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
        do {
            switch operation {
            case "fund": await model.paperStore.submitFund(amountCents: cents, currency: currency, account: model.activeAccountID)
            case "wallet": await model.paperStore.submitWallet(amountCents: cents, currency: currency, direction: direction, account: model.activeAccountID)
            default: await model.paperStore.submitTransfer(amountCents: cents, currency: currency, route: route, account: model.activeAccountID)
            }
            if let error = model.paperStore.error { self.error = error }
            else { await done("已处理 \(Money.format(cents, currency: currency)) 的模拟资金操作。"); dismiss() }
        }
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
        let priceCents = Int((Double(price) ?? 0) * 100)
        await model.paperStore.submitFill(symbol: symbol, side: side, quantity: count, priceCents: priceCents, account: model.activeAccountID)
        if let error = model.paperStore.error { self.error = error }
        else { await done(); dismiss() }
        busy = false
    }
}