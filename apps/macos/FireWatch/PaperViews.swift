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
    @State private var cashCurrency = "CNY"
    @State private var sheet: PaperSheet?
    @FocusState private var focusedAction: PaperSheet?

    var account: PaperAccountDTO? { paperStore.chain?.account }
    var body: some View {
        FWPage(
            title: "模拟盘",
            subtitle: "仅记录本地模拟资金与模拟成交，不会向证券公司发送订单",
            scrolls: false,
            trailing: {
                HStack(spacing: FWSpacing.sm) {
                    Button("资金操作") { sheet = .cash }.buttonStyle(.fwSecondary)
                        .focused($focusedAction, equals: .cash)
                    Button("录入模拟成交") { sheet = .fill }.buttonStyle(.fwPrimary)
                        .focused($focusedAction, equals: .fill)
                    Button { Task { await reload() } } label: {
                        HStack(spacing: FWSpacing.xs) {
                            FWIcon("lucide-refresh-cw", size: 13)
                            Text("刷新")
                        }
                    }
                    .buttonStyle(.fwSecondary)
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
                    case .ledger: LedgerView(account: account).id(model.activeAccountID)
                    case .strategy: PaperStrategyWorkspace(model: model, changed: { await reload() })
                    case .cash:
                        CashWorkspace(currency: $cashCurrency)
                            .disabled(paperStore.loading)
                    }
                }
            }
        )
        .onAppear { if model.strategyTarget != nil { tab = .strategy } }
        .task(id: [model.activeAccountID, tab == .cash ? cashCurrency : ""]) { await reload() }
        .sheet(item: $sheet) { item in
            switch item {
            case .cash: CashOperationSheet(model: model) { message in paperStore.status = message; await reload() }
            case .fill: FillEntrySheet(model: model) { paperStore.status = "模拟成交已记入台账。"; await reload() }
            }
        }
        .onChange(of: sheet) { previous, current in
            if current == nil { focusedAction = previous }
        }
    }

    func reload() async {
        await paperStore.loadChain(account: model.activeAccountID, transferCurrency: tab == .cash ? cashCurrency : nil)
    }
}

struct PaperSkeletonView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                    ForEach(0..<3, id: \.self) { _ in
                        FWSection { VStack(alignment: .leading, spacing: FWSpacing.md) { LoadingBlock(rows: 3) } }
                    }
                }
                HStack(alignment: .top, spacing: FWSpacing.xl) {
                    FWSection { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "当前持仓"); LoadingBlock(rows: 4) } }
                    FWSection { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "成交台账"); LoadingBlock(rows: 5) } }.frame(width: 280)
                }
            }
        }
    }
}

private enum PaperSheet: String, Identifiable { case cash, fill; var id: String { rawValue } }

struct LedgerView: View {
    let account: PaperAccountDTO?
    @State private var selectedFill: JSONValue?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                    ForEach(account?.wallets ?? []) { wallet in
                        FWSection {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                Label(wallet.currency, systemImage: "banknote").fwText(.cardTitle)
                                Text(wallet.cash?.int.map { Money.format($0, currency: wallet.currency) } ?? "—").fwText(.pageTitle).monospacedDigit().monospacedDigit()
                                    .padding(.vertical, FWSpacing.xs)
                                Text("可用模拟资金").fwText(.label).foregroundStyle(FWColors.muted)
                                HStack(spacing: FWSpacing.lg) { MetricView(label: "净入金", value: wallet.netContributions?.int.map { Money.format($0, currency: wallet.currency) } ?? "—")
                                    MetricView(label: "已实现", value: wallet.realized?.int.map { Money.format($0, currency: wallet.currency) } ?? "—") }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    }
                }
                FWSection {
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
                    FWSection {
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
                                onRowTap: { row in selectedFill = .object(row.fields) }
                            )
                        }
                    }
                    if let selectedFill {
                        FWSection {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                SectionHeader(title: "成交凭据")
                                if let id = selectedFill["id"]?.intValue, let symbol = selectedFill["symbol"]?.stringValue {
                                    DecisionLinkButton(kind: .paper, target: String(id), symbols: [symbol], side: selectedFill["side"]?.stringValue,
                                                       occurred: selectedFill["filled_at"]?.stringValue)
                                }
                                RecordInspector(value: selectedFill)
                            }
                        }
                        .frame(width: 240)
                    }
                }
            }
        }
    }
}

struct CashWorkspace: View {
    @EnvironmentObject var paperStore: PaperStore
    @Binding var currency: String
    var chain: PaperChainDTO? { paperStore.chain }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                HStack(alignment: .top, spacing: FWSpacing.xl) {
                    FWSection {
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
                    FWSection {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "账户绑定与费率")
                            if chain?.bound == true, let broker = chain?.broker {
                                RecordInspector(value: .object([
                                    "账户": .text(broker.name), "券商": .text(broker.broker),
                                    "buy_bps": broker.buyBps?.double.map(JSONValue.number) ?? .null,
                                    "sell_bps": broker.sellBps?.double.map(JSONValue.number) ?? .null,
                                    "最低费用": .text(broker.minimum?.int.map { Money.format($0) } ?? "—"),
                                ]))
                            } else { Text("本机研究账户使用手工费用；登录账户可配置证券公司费率。").foregroundStyle(FWColors.quiet) }
                        }
                    }
                }
                FWSection {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        SectionHeader(title: "钱包流水")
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
                        HStack {
                            SectionHeader(title: "账户资金流水")
                            Spacer()
                            FWDropdown(
                                selection: $currency,
                                options: ["CNY", "USD", "HKD", "JPY", "KRW", "SGD"].map { FWDropdownOption(value: $0, label: $0) },
                                minWidth: 100
                            )
                            .accessibilityLabel("账户流水币种")
                        }
                        FWDataTable<FWTableJSONRow>(
                            columns: fwJSONTableColumns([
                                (key: "created_at", title: "时间", numeric: false, signed: false),
                                (key: "kind", title: "类型", numeric: false, signed: false),
                                (key: "delta", title: "变动", numeric: true, signed: true),
                                (key: "balance", title: "余额", numeric: true, signed: false),
                            ], currency: currency),
                            rows: fwJSONRows(jsonRows(paperStore.transfers)),
                            emptyText: "暂无账户资金流水",
                            loading: paperStore.loading
                        )
                    }
                }
            }
        }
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
    @State private var requestID = UUID()
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: "模拟资金操作", subtitle: "本地虚拟资金划转与初始化，仅作用于模拟盘")
            FWSegmentedControl(
                options: [FWSegmentedOption(value: "transfer", label: "账户划转"), FWSegmentedOption(value: "wallet", label: "钱包充值/提取"), FWSegmentedOption(value: "fund", label: "初始化资金")],
                selection: $operation
            )
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                HStack(alignment: .top, spacing: FWSpacing.md) {
                    FWField("币种") {
                        FWDropdown(selection: $currency, options: ["CNY", "USD", "HKD", "JPY", "KRW", "SGD"].map { FWDropdownOption(value: $0, label: $0) }, fillWidth: true)
                    }
                    if operation != "fund" {
                        FWField("方向") {
                            FWDropdown(selection: $direction, options: directionOptions, fillWidth: true)
                        }
                    }
                }
                if operation == "transfer" {
                    FWField(direction == "withdraw" ? "去向" : "来源") {
                        FWSegmentedControl(
                            options: [FWSegmentedOption(value: "external", label: "外部虚拟资金"), FWSegmentedOption(value: "wallet", label: "个人钱包")],
                            selection: $route
                        )
                    }
                }
                FWField((operation == "fund" ? "期初资金" : "金额") + "（\(currency)）", error: !amount.isEmpty && !valid ? "金额须大于零，最多两位小数。" : nil) {
                    fwInput("0.00", text: $amount).textFieldStyle(FWTextFieldStyle())
                }
            }
            if let error { ErrorBanner(text: error) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(.fwSecondary)
                Button("确认") { Task { await submit() } }.buttonStyle(.fwPrimary).disabled(!valid)
            }
        }
        .fwDialog()
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .onChange(of: operation) { _, value in direction = value == "wallet" ? "topup" : "deposit" }
        .onChange(of: [operation, currency, direction, amount, route]) { _, _ in
            requestID = UUID()
            error = nil
        }
    }
    var directionOptions: [FWDropdownOption<String>] {
        if operation == "wallet" {
            return [FWDropdownOption(value: "topup", label: "充值"), FWDropdownOption(value: "withdraw", label: "提取")]
        }
        return [FWDropdownOption(value: "deposit", label: "转入账户"), FWDropdownOption(value: "withdraw", label: "转出账户")]
    }
    var valid: Bool { (Money.cents(from: amount) ?? 0) > 0 }

    func submit() async {
        guard !busy, let cents = Money.cents(from: amount), cents > 0 else { return }
        busy = true
        defer { busy = false }
        error = nil
        let account = model.activeAccountID
        do {
            switch operation {
            case "fund":
                try await model.paperStore.submitFund(amountCents: cents, currency: currency, account: account)
            case "wallet":
                try await model.paperStore.submitWallet(amountCents: cents, currency: currency, direction: direction,
                                                        account: account, requestID: requestID)
            default:
                try await model.paperStore.submitTransfer(amountCents: cents, currency: currency, direction: direction,
                                                          route: route, account: account, requestID: requestID)
            }
            await done("已处理 \(Money.format(cents, currency: currency)) 的模拟资金操作。")
            dismiss()
        } catch {
            self.error = error.fireWatchMessage
        }
    }
}

struct FillEntrySheet: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var decisions: DecisionStore
    var initial: DecisionRef? = nil
    @State private var decision: DecisionRef?
    let done: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var symbol = ""
    @State private var side = "buy"
    @State private var quantity = "100"
    @State private var price = ""
    @State private var fee = "0"
    @State private var note = ""
    @State private var busy = false
    @State private var requestID = UUID()
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: "录入模拟成交", subtitle: "用于复盘与验证，不会下单。数量须为整数，价格最多四位小数。")
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                HStack(alignment: .top, spacing: FWSpacing.md) {
                    FWField("证券代码") {
                        fwInput("例如 sh600519", text: $symbol)
                            .textFieldStyle(FWTextFieldStyle())
                            .onChange(of: symbol) { _, value in
                                let quote = model.quotes[value]
                                price = quote?.stale == false ? quote?.price.map { String($0) } ?? "" : ""
                            }
                    }
                    FWField("方向") {
                        FWSegmentedControl(options: [FWSegmentedOption(value: "buy", label: "买入"),
                                                     FWSegmentedOption(value: "sell", label: "卖出")], selection: $side)
                    }
                }
                HStack(alignment: .top, spacing: FWSpacing.md) {
                    FWField("成交数量（股）", error: !quantity.isEmpty && count == nil ? "请输入 1 至 1000 万的整数。" : nil) {
                        fwInput("100", text: $quantity).textFieldStyle(FWTextFieldStyle())
                    }
                    FWField("成交单价", error: count != nil && !price.isEmpty && estimatedCents == nil ? "请检查单价精度和成交额。" : nil) {
                        fwInput("0.0000", text: $price).textFieldStyle(FWTextFieldStyle())
                    }
                    if model.userID == nil {
                        FWField("费用", error: feeCents == nil ? "费用最多两位小数，不能超过成交额。" : nil) {
                            fwInput("0.00", text: $fee).textFieldStyle(FWTextFieldStyle())
                        }
                    }
                }
                FWField("交易笔记", error: note.unicodeScalars.count > 500 ? "交易笔记最多 500 字。" : nil) {
                    TextEditor(text: $note).fwEditorBox(minHeight: 88).frame(height: 96)
                }
                FWField("关联决策（可选）") {
                    FWDropdown(selection: $decision, options: [.init(value: nil, label: "不关联")] + choices, fillWidth: true)
                }
            }
            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                Text("确认前核对").fwText(.cardTitle)
                let market = Market.allCases.first { $0.currency == currency }
                Text("账户 \(model.account.name) · 市场 \(market?.title ?? "—") · 币种 \(currency)")
                Text("方向：\(side == "buy" ? "买入" : "卖出") · 数量：\(quantity) 股")
                Text("预估成交额：\(estimatedCents.map { Money.format($0, currency: currency) } ?? "—")")
                if model.userID == nil {
                    Text("预估费用：\(feeCents.map { Money.format($0, currency: currency) } ?? "—")")
                } else {
                    Text("实际费用按已保存的费率计算。").fwText(.detail).foregroundStyle(FWColors.quiet)
                }
            }.fwText(.body).frame(maxWidth: .infinity, alignment: .leading).fwInset()
            if let error { ErrorBanner(text: error) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(.fwSecondary)
                Button("记录模拟成交") { Task { await submit() } }.buttonStyle(.fwPrimary).disabled(!valid)
            }
        }
        .fwDialog(width: 520)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .onAppear {
            if let initial, let file = decisions.files.first(where: { $0.ref == initial }), let plan = file.current?.document {
                symbol = file.symbol
                decision = initial
                side = plan.action.side ?? "buy"
                quantity = plan.quantity.map(String.init) ?? ""
            } else { symbol = model.account.stocks.first?.symbol ?? "" }
        }
        .task { await decisions.load() }
        .onChange(of: decision) { requestID = UUID() }
        .onChange(of: [symbol, side]) {
            if !choices.contains(where: { $0.value == decision }) { decision = nil }
        }
        .onChange(of: [symbol, side, quantity, price, fee, note]) { _, _ in
            requestID = UUID()
            error = nil
        }
    }

    private var choices: [FWDropdownOption<DecisionRef?>] {
        guard let normalized = try? MarketSymbol.normalize(symbol) else { return [] }
        return decisions.choices(symbols: [normalized], side: side, currentOnly: true)
    }
    private var currency: String { (try? MarketSymbol.tradingCurrency(MarketSymbol.normalize(symbol))) ?? "—" }
    private var count: Int? {
        guard let value = Int(quantity), (1...10_000_000).contains(value) else { return nil }
        return value
    }
    private var estimatedCents: Int? { count.flatMap { Money.fillCents(price: price, quantity: $0) } }
    private var feeCents: Int? {
        guard let value = Money.cents(from: fee), value <= (estimatedCents ?? Int.max) else { return nil }
        return value
    }
    private var valid: Bool {
        !symbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && estimatedCents != nil
            && feeCents != nil && note.unicodeScalars.count <= 500
    }

    func submit() async {
        guard !busy, valid, let count, let feeCents else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            try await model.paperStore.submitFill(symbol: symbol, side: side, quantity: count, price: price,
                                                  feeCents: feeCents, note: note, account: model.activeAccountID,
                                                  requestID: requestID, decision: decision)
            await decisions.load()
            await done()
            dismiss()
        } catch {
            self.error = error.fireWatchMessage
        }
    }
}
