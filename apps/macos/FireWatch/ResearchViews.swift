import SwiftUI
import AppKit

struct BriefsView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var researchDataStore: ResearchDataStore
    @State private var selectedBriefID: Int?
    @State private var board = ""
    @State private var daily = true
    @State private var useModel = false
    @State private var planDay = ""
    @State private var scheduled = false
    @State private var pre = "08:30"
    @State private var post = "15:30"

    private var sectors: [String] { researchDataStore.catalog?.sectorNames ?? [] }
    private var schedule: StationScheduleDTO? { researchDataStore.schedule }

    var body: some View {
        FWPage(
            title: "计划与复盘",
            subtitle: "交易日快照 · 数据与模型分开标注",
            trailing: {
                Button { Task { await load() } } label: {
                    HStack(spacing: FWSpacing.xs) {
                        FWIcon("lucide-refresh-cw", size: 13)
                        Text(researchDataStore.loading ? "刷新中…" : "刷新")
                    }
                }
                .buttonStyle(FWSecondaryButtonStyle())
                .disabled(researchDataStore.loading)
            },
            content: {
                if let error = researchDataStore.error { ErrorBanner(text: error) { Task { await load() } } }
                if let status = researchDataStore.status { StatusMessage(text: status) }
                if researchDataStore.loading && researchDataStore.briefs.isEmpty { BriefsSkeletonView() }
                GlassPanel {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) {
                        SectionHeader(title: "生成观测报告", subtitle: model.market.title)
                        HStack(spacing: FWSpacing.lg) {
                            if model.market == .CN {
                                FWDropdown(
                                    selection: $board,
                                    options: ([""] + sectors).map { FWDropdownOption(value: $0, label: $0.isEmpty ? "全部板块" : $0) },
                                    placeholder: "全部板块",
                                    minWidth: 200
                                )
                            } else {
                                TextField("计划交易日 YYYY-MM-DD", text: $planDay).textFieldStyle(GlassTextFieldStyle()).frame(maxWidth: 240)
                            }
                            Toggle("读取日 K 线", isOn: $daily)
                            Toggle("生成模型解读", isOn: $useModel)
                            Spacer(minLength: 0)
                        }
                        HStack {
                            Button("生成盘前计划") { Task { await generate("pre") } }.buttonStyle(FWPrimaryButtonStyle())
                            Button("生成盘后复盘") { Task { await generate("post") } }.buttonStyle(FWSecondaryButtonStyle())
                            if researchDataStore.busy { ProgressView().controlSize(.small) }
                        }.disabled(researchDataStore.busy)
                    }
                }
                if model.market == .CN {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            SectionHeader(title: "定时报告", subtitle: "下次盘前 \(schedule?.nextAt?.pre ?? "—") · 盘后 \(schedule?.nextAt?.post ?? "—")")
                            Toggle("按交易日自动生成", isOn: $scheduled)
                            HStack(alignment: .bottom, spacing: FWSpacing.lg) {
                                FWField("盘前时间") { TextField("08:30", text: $pre).textFieldStyle(GlassTextFieldStyle()) }.frame(width: 140)
                                FWField("盘后时间") { TextField("15:30", text: $post).textFieldStyle(GlassTextFieldStyle()) }.frame(width: 140)
                                Button("保存定时") { Task { await saveSchedule() } }.buttonStyle(FWSecondaryButtonStyle()).disabled(researchDataStore.busy || (scheduled && !daily))
                            }
                            if scheduled && !daily { Text("开启定时报告需要启用日 K 线。").font(FWTypography.caption).foregroundStyle(FWColors.warningText) }
                        }
                    }
                }
                HStack(alignment: .top, spacing: FWSpacing.lg) {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "报告历史")
                            if researchDataStore.briefs.isEmpty && !researchDataStore.loading {
                                EmptyState(title: "还没有观测报告", detail: "先选择样本并生成盘前计划或盘后复盘。", systemImage: "calendar")
                            } else {
                                ForEach(researchDataStore.briefs) { item in
                                    Button { Task { await open(item.id) } } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                                Text(item.kindLabel).font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink)
                                                Text("\(item.sessionDay ?? "交易日待确认") · \(item.createdAt ?? "")")
                                                    .font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                            }
                                            Spacer()
                                            Text(item.createdAt ?? "").font(FWTypography.caption).foregroundStyle(FWColors.quiet)
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).padding(.vertical, FWSpacing.sm)
                                    Divider().overlay(FWColors.navLine)
                                }
                            }
                        }
                    }.frame(width: 300, alignment: .leading)
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            if let detail = researchDataStore.briefDetail {
                                BriefReportHeader(detail: detail, selected: selectedBrief)
                                BriefModelView(model: detail.model)
                                if let comparison = detail.comparison {
                                    BriefComparisonView(comparison: comparison)
                                }
                                BriefObservationsView(observations: detail.observations)
                                BriefWalletsView(wallets: detail.wallets)
                                BriefRisksView(risks: detail.risks)
                                BriefPositionsView(positions: detail.positions)
                                BriefFillsView(fills: detail.fills)
                                if !detail.conditions.isEmpty {
                                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                        Text("次日观察条件").font(FWTypography.sectionTitle).foregroundStyle(FWColors.ink)
                                        ConditionsTableView(conditions: detail.conditions)
                                    }
                                }
                            } else {
                                EmptyState(title: "选择一份报告", detail: "这里会展示资金、行情、观察条件和完整来源字段。", systemImage: "doc.text.magnifyingglass")
                            }
                        }
                    }.frame(maxWidth: .infinity, minHeight: 360, alignment: .topLeading)
                }
            }
        )
        .task(id: "\(model.activeAccountID)-\(model.market.rawValue)") { await load() }
    }

    private var selectedBrief: BriefListItemDTO? {
        researchDataStore.briefs.first(where: { $0.id == selectedBriefID })
    }

    func load() async {
        await researchDataStore.loadBriefs(market: model.market, account: model.activeAccountID)
        if let schedule = researchDataStore.schedule {
            scheduled = schedule.enabled ?? false
            pre = schedule.times?.pre ?? "08:30"
            post = schedule.times?.post ?? "15:30"
            daily = schedule.scope?.daily ?? true
        }
    }

    func open(_ id: Int) async {
        selectedBriefID = id
        await researchDataStore.openBrief(id: id, account: model.activeAccountID)
    }

    func generate(_ kind: String) async {
        let boards = board.isEmpty ? sectors : [board]
        await researchDataStore.generateBrief(
            market: model.market,
            account: model.activeAccountID,
            boards: boards,
            watch: model.account.stocks.map(\.symbol),
            daily: daily,
            useModel: useModel,
            planDay: planDay.isEmpty ? nil : planDay
        )
        await load()
    }

    func saveSchedule() async {
        let boards = board.isEmpty ? sectors : [board]
        await researchDataStore.saveSchedule(
            enabled: scheduled,
            pre: pre,
            post: post,
            boards: boards,
            watch: model.account.stocks.map(\.symbol),
            daily: daily,
            account: model.activeAccountID
        )
        await load()
    }
}

struct BriefsSkeletonView: View {
    var body: some View {
        HStack(alignment: .top, spacing: FWSpacing.xl) {
            GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "报告历史"); LoadingBlock(rows: 6) } }.frame(width: FWLayout.rightColumnWidth)
            GlassPanel { VStack(alignment: .leading, spacing: FWSpacing.lg) { SectionHeader(title: "报告详情"); LoadingBlock(rows: 8) } }.frame(maxWidth: .infinity)
        }
    }
}

struct ResearchAssistantDrawer: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var researchDataStore: ResearchDataStore
    let onClose: () -> Void
    @State private var draft = ""
    @State private var reportsOpen = false
    @State private var paramsOpen = false
    @State private var toolsOpen = false
    @State private var tab = "chat"
    @State private var wide = false
    @FocusState private var draftFocused: Bool

    @State private var scopeAccountID = ""
    @State private var scopeValue = "account"
    @AppStorage("fw-reasoning-effort") private var reasoningEffort = ""
    @State private var selectedModelID = ""
    @State private var modelSwitching = false

    private let examples = [
        "比较自选股最近 20 日的趋势、量能与风险",
        "当前自选中有哪些标的存在明显回撤风险？",
        "梳理自选股相关的近期研报观点与分歧",
    ]

    private let effortOptions = [
        FWDropdownOption(value: "", label: "默认"),
        FWDropdownOption(value: "low", label: "低"),
        FWDropdownOption(value: "medium", label: "中"),
        FWDropdownOption(value: "high", label: "高"),
    ]

    private var scopeAccount: BrokerAccount {
        model.accounts.first(where: { $0.id == scopeAccountID }) ?? model.account
    }

    private var portfolios: [PortfolioDTO] { researchDataStore.portfolios }

    private var scopeOptions: [FWDropdownOption<String>] {
        var items = [FWDropdownOption(value: "account", label: "自选池 · \(scopeAccount.name)")]
        items += scopeAccount.stocks.map { FWDropdownOption(value: "stock:\($0.symbol)", label: "个股 · \($0.name)") }
        items += portfolios.map { FWDropdownOption(value: "group:\($0.id)", label: "组合 · \($0.name ?? $0.id)") }
        return items
    }

    private var resolvedSymbols: [String] {
        if scopeValue.hasPrefix("stock:") {
            let symbol = String(scopeValue.dropFirst(6))
            return symbol.isEmpty ? scopeAccount.stocks.map(\.symbol) : [symbol]
        }
        if scopeValue.hasPrefix("group:"),
           let group = portfolios.first(where: { $0.id == String(scopeValue.dropFirst(6)) }),
           !group.stocks.isEmpty {
            return group.stocks.map(\.symbol)
        }
        return scopeAccount.stocks.map(\.symbol)
    }

    private var scopeBrief: String {
        if scopeValue.hasPrefix("stock:") {
            let symbol = String(scopeValue.dropFirst(6))
            return scopeAccount.stocks.first(where: { $0.symbol == symbol })?.name ?? "1 只标的"
        }
        if scopeValue.hasPrefix("group:"), let group = portfolios.first(where: { $0.id == String(scopeValue.dropFirst(6)) }) {
            return "\(group.name ?? group.id)"
        }
        return resolvedSymbols.isEmpty ? "可输入股票" : "\(min(resolvedSymbols.count, 6)) 只标的 / 次"
    }

    private var editorHeight: CGFloat {
        let lines = draft.components(separatedBy: "\n").count
        return min(120, max(40, CGFloat(lines) * 22 + 18))
    }

    private var modelOptions: [FWDropdownOption<String>] {
        guard let settings = researchDataStore.modelSettings else { return [] }
        return settings.providers.filter { provider in
            let saved = provider.savedUrl ?? ""
            let modelID = provider.model ?? ""
            let needsKey = provider.requiresKey ?? false
            let hasKey = provider.hasKey ?? false
            return !saved.isEmpty && !modelID.isEmpty && (!needsKey || hasKey)
        }.compactMap { provider -> FWDropdownOption<String>? in
            FWDropdownOption(value: provider.id, label: "\(provider.name ?? provider.id) · \(provider.model ?? "")")
        }
    }

    private var selectedModelLabel: String {
        modelOptions.first(where: { $0.value == selectedModelID })?.label ?? "读取模型…"
    }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(FWColors.border).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                headerBar
                if tab == "chat" { chatPane } else { evidencePane }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(FWColors.canvas)
        }
        .frame(width: wide ? 640 : 440)
        .frame(maxHeight: .infinity)
        .background(FWColors.canvas)
        .shadow(color: Color.black.opacity(0.18), radius: 24, x: -8, y: 0)
        .sheet(isPresented: $reportsOpen) { ReportLibraryView(model: model, draft: $draft) }
        .task {
            if scopeAccountID.isEmpty { scopeAccountID = model.activeAccountID }
            await loadModels()
        }
        .task(id: scopeAccountID) { await loadPortfolios() }
        .onChange(of: model.activeAccountID) { _, next in
            scopeAccountID = next
            scopeValue = "account"
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                tabButton(value: "chat", label: "对话")
                tabButton(value: "evidence", label: "证据")
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                AssistantIconButton(icon: "lucide-book-open", label: "检索机构研报", boxSize: 28) { reportsOpen = true }
                AssistantIconButton(icon: "lucide-square-pen", label: "新对话", boxSize: 28, disabled: model.researchBusy || model.messages.isEmpty) {
                    model.messages = []
                    model.researchEvidence = []
                    draft = ""
                }
                AssistantIconButton(icon: "lucide-maximize-2", label: wide ? "恢复抽屉宽度" : "加宽抽屉", boxSize: 28, active: wide) {
                    withAnimation(.easeOut(duration: 0.2)) { wide.toggle() }
                }
                AssistantIconButton(icon: "lucide-x", label: "关闭研究助手", boxSize: 28, action: onClose)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(FWColors.canvas)
        .overlay(alignment: .bottom) { Rectangle().fill(FWColors.border).frame(height: 1) }
    }

    private func tabButton(value: String, label: String) -> some View {
        let selected = tab == value
        return Button { tab = value } label: {
            Text(label)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? FWColors.ink : FWColors.muted)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(selected ? FWColors.inset : Color.clear, in: RoundedRectangle(cornerRadius: FWRadius.control))
                .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
        }
        .buttonStyle(.plain)
    }

    private var chatPane: some View {
        VStack(spacing: 0) {
            if model.messages.isEmpty {
                ScrollView { emptyState.padding(.horizontal, 20).padding(.top, 32).padding(.bottom, 16) }
                    .background(FWColors.canvas)
            } else {
                messageScroll
            }
            composerArea
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FWColors.canvas)
    }

    private var messageScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(model.messages) { message in
                        messageRow(message).id(message.id)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 16)
            }
            .background(FWColors.canvas)
            .onChange(of: model.messages.count) { _, _ in scrollToBottom(proxy) }
            .onChange(of: model.messages.last?.text) { _, _ in
                if model.researchBusy { scrollToBottom(proxy, animated: false) }
            }
        }
    }

    private func messageRow(_ message: ChatMessage) -> some View {
        Group {
            if message.role == .user {
                HStack {
                    Spacer(minLength: 79)
                    Text(message.text)
                        .font(.system(size: 14))
                        .lineSpacing(8)
                        .foregroundStyle(FWColors.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: 320, alignment: .leading)
                        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: 12))
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image("BrandLogo").resizable().renderingMode(.original).cornerRadius(6).frame(width: 22, height: 22)
                        Text("吹哨人").font(.system(size: 12, weight: .medium)).foregroundStyle(FWColors.muted)
                        Spacer(minLength: 0)
                    }
                    if message.text.isEmpty && model.researchBusy {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在读取证据并组织研究…").font(.system(size: 12)).foregroundStyle(FWColors.muted)
                        }
                    } else if !message.text.isEmpty {
                        Text(message.text)
                            .font(.system(size: 14))
                            .lineSpacing(6)
                            .foregroundStyle(FWColors.ink)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 2) {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(message.text, forType: .string)
                            } label: {
                                FWIcon("lucide-copy", size: 14)
                                    .foregroundStyle(FWColors.quiet)
                                    .frame(width: 28, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("复制回复")
                            .accessibilityLabel("复制回复")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image("BrandLogo").resizable().renderingMode(.original).cornerRadius(6).frame(width: 22, height: 22)
                Text("吹哨人").font(.system(size: 12, weight: .medium)).foregroundStyle(FWColors.muted)
            }
            Text("想研究什么？可以直接输入股票或问题，也可以试试下面几个方向。")
                .font(.system(size: 14))
                .lineSpacing(4)
                .foregroundStyle(FWColors.ink)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(examples, id: \.self) { example in
                    Button { ask(example) } label: {
                        Text(example)
                            .font(.system(size: 13))
                            .foregroundStyle(FWColors.accentText)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(minHeight: 30, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.researchBusy)
                }
            }
            .padding(.top, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var composerArea: some View {
        VStack(spacing: 0) {
            composerBox
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .background(FWColors.canvas)
    }

    private var composerBox: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $draft)
                    .font(.system(size: 14))
                    .lineSpacing(4)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 0)
                    .frame(height: editorHeight)
                    .focused($draftFocused)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        send()
                        return .handled
                    }
                if draft.isEmpty {
                    Text("输入研究问题…")
                        .font(.system(size: 14))
                        .foregroundStyle(FWColors.quiet)
                        .padding(.horizontal, 14)
                        .padding(.top, 13)
                        .allowsHitTesting(false)
                }
            }
            .padding(.top, 6)

            HStack(spacing: 4) {
                Button { toolsOpen.toggle() } label: {
                    FWIcon("lucide-plus", size: 16)
                        .foregroundStyle(FWColors.muted)
                        .frame(width: 28, height: 28)
                        .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
                }
                .buttonStyle(.plain)
                .help("添加材料与研究工具")
                .popover(isPresented: $toolsOpen, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Button {
                            toolsOpen = false
                            reportsOpen = true
                        } label: {
                            HStack(spacing: 8) {
                                FWIcon("lucide-book-open", size: 14).foregroundStyle(FWColors.muted)
                                Text("引用研报").font(.system(size: 13)).foregroundStyle(FWColors.ink)
                            }
                            .padding(.horizontal, 10).frame(width: 150, height: 32, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(4)
                    .background(FWColors.panel)
                }

                Button { paramsOpen.toggle() } label: {
                    FWIcon("lucide-sliders-horizontal", size: 16)
                        .foregroundStyle(paramsOpen ? FWColors.ink : FWColors.muted)
                        .frame(width: 28, height: 28)
                        .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
                }
                .buttonStyle(.plain)
                .help("范围、账户与推理强度")
                .accessibilityLabel("研究参数设置")
                .popover(isPresented: $paramsOpen, arrowEdge: .top) { paramsPopover }

                Text(scopeBrief)
                    .font(.system(size: 11))
                    .foregroundStyle(FWColors.quiet)
                    .lineLimit(1)
                    .frame(maxWidth: 104, alignment: .leading)

                Spacer(minLength: 4)

                FWDropdown(
                    selection: Binding(get: { selectedModelID }, set: { next in
                        if next != selectedModelID { switchModel(next) }
                    }),
                    options: modelOptions,
                    placeholder: selectedModelLabel,
                    minWidth: 140,
                    arrowEdge: .top,
                    fillWidth: true,
                    boxHeight: 32
                )
                .help("切换研究模型")
                .disabled(modelSwitching || modelOptions.isEmpty)
                .frame(width: 168, alignment: .trailing)

                if model.researchBusy {
                    Button { model.stopResearch() } label: {
                        RoundedRectangle(cornerRadius: 2).fill(FWColors.accentInk).frame(width: 9, height: 9)
                            .frame(width: 28, height: 28)
                            .background(FWColors.accent, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("停止研究")
                    .accessibilityLabel("停止研究")
                } else {
                    let canSend = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button { send() } label: {
                        FWIcon("lucide-arrow-up", size: 14)
                            .foregroundStyle(canSend ? FWColors.accentInk : FWColors.quiet)
                            .frame(width: 28, height: 28)
                            .background(canSend ? FWColors.accent : FWColors.hover, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help("发送问题")
                    .accessibilityLabel("发送问题")
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 10)
        }
        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(draftFocused ? FWColors.lighterBorder : FWColors.border, lineWidth: 1))
    }

    private var paramsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("研究参数").font(.system(size: 12, weight: .semibold)).foregroundStyle(FWColors.muted)

            paramFieldRow("证券账户", currentLabel: currentAccountLabel, options: model.accounts.map { FWDropdownOption(value: $0.id, label: $0.broker.isEmpty ? $0.name : "\($0.name) · \($0.broker)") }, selected: scopeAccountID) { next in
                scopeAccountID = next
                scopeValue = "account"
            }

            paramFieldRow("用户账户", currentLabel: model.userID != nil ? "\(model.userName) · 当前" : "本机工作区 · 访客",
                          options: [FWDropdownOption(value: "switch", label: model.userID != nil ? "切换 / 登录其他用户…" : "登录用户账户…")], selected: "current") { _ in
                switchUser()
            }

            paramFieldRow("研究范围", currentLabel: scopeOptions.first(where: { $0.value == scopeValue })?.label ?? "自选池", options: scopeOptions, selected: scopeValue) { next in
                scopeValue = next
            }

            paramFieldRow("推理强度", currentLabel: effortOptions.first(where: { $0.value == reasoningEffort })?.label ?? "默认", options: effortOptions, selected: reasoningEffort) { next in
                reasoningEffort = next
            }
        }
        .padding(12)
        .frame(width: 300)
        .background(FWColors.panel)
    }

    private func paramFieldRow(_ title: String, currentLabel: String, options: [FWDropdownOption<String>], selected: String, onSelect: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(FWColors.muted)
            FWDropdown(
                selection: Binding(get: { selected }, set: { onSelect($0) }),
                options: options,
                placeholder: currentLabel,
                minWidth: 0,
                fillWidth: true
            )
        }
    }

    private var currentAccountLabel: String {
        let acct = scopeAccount
        return acct.broker.isEmpty ? acct.name : "\(acct.name) · \(acct.broker)"
    }

    private func evidenceTitle(_ item: JSONValue) -> String {
        guard let display = try? JSONDecoder().decode(EvidenceDisplayDTO.self, from: JSONEncoder().encode(item)) else {
            return "研究证据"
        }
        return display.title ?? display.symbol ?? display.kind ?? "研究证据"
    }

    private var evidencePane: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("数据来源").font(.system(size: 13, weight: .semibold)).foregroundStyle(FWColors.ink)
                    Spacer()
                    if !model.researchEvidence.isEmpty {
                        Text("\(model.researchEvidence.count) 条").font(.system(size: 12)).foregroundStyle(FWColors.muted)
                    }
                }
                if model.researchEvidence.isEmpty {
                    Text("证据随研究返回：报价、日线、研报和本地研究数据会保留来源。")
                        .font(.system(size: 12))
                        .foregroundStyle(FWColors.muted)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                } else {
                    ForEach(Array(model.researchEvidence.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(evidenceTitle(item))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(FWColors.ink)
                            RecordInspector(value: item)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                    }
                }
            }
            .padding(16)
        }
        .background(FWColors.canvas)
    }

    private func switchUser() {
        Task {
            if model.userID != nil {
                await model.signOut()
            } else {
                model.requestLogin()
            }
        }
    }

    private func loadPortfolios() async {
        guard !scopeAccountID.isEmpty else { return }
        let accountKey = scopeAccountID
        await researchDataStore.loadPortfolios(account: accountKey)
        if scopeAccountID != accountKey { return }
        if !scopeOptions.contains(where: { $0.value == scopeValue }) {
            scopeValue = "account"
        }
    }

    private func loadModels() async {
        await researchDataStore.loadModelSettings()
        let active = researchDataStore.modelSettings?.active ?? ""
        selectedModelID = modelOptions.contains(where: { $0.value == active }) ? active : (modelOptions.first?.value ?? "")
    }

    private func switchModel(_ provider: String) {
        guard !modelSwitching else { return }
        modelSwitching = true
        Task {
            defer { modelSwitching = false }
            await researchDataStore.switchModel(id: provider)
            let active = researchDataStore.modelSettings?.active ?? ""
            selectedModelID = modelOptions.contains(where: { $0.value == active }) ? active : (modelOptions.first?.value ?? "")
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        guard let id = model.messages.last?.id else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) }
        } else {
            proxy.scrollTo(id, anchor: .bottom)
        }
    }

    private func ask(_ question: String) {
        guard !model.researchBusy else { return }
        model.messages.append(ChatMessage(role: .user, text: question))
        Task { await model.askResearch(symbols: resolvedSymbols, reasoningEffort: reasoningEffort) }
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !model.researchBusy else { return }
        model.messages.append(ChatMessage(role: .user, text: text))
        draft = ""
        Task { await model.askResearch(symbols: resolvedSymbols, reasoningEffort: reasoningEffort) }
    }
}

private struct AssistantIconButton: View {
    let icon: String
    let label: String
    var boxSize: CGFloat = 28
    var active = false
    var disabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            FWIcon(icon, size: 16)
                .foregroundStyle(iconColor)
                .frame(width: boxSize, height: boxSize)
                .background(hovering && !disabled ? FWColors.inset : (active ? FWColors.inset : Color.clear), in: RoundedRectangle(cornerRadius: FWRadius.control))
                .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }

    private var iconColor: Color {
        if disabled { return FWColors.quiet.opacity(0.5) }
        if active { return FWColors.ink }
        return hovering ? FWColors.ink : FWColors.quiet
    }
}

struct ReportLibraryView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var researchDataStore: ResearchDataStore
    @Binding var draft: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var institution = ""
    @State private var offset = 0

    private var reports: [ResearchReport] { researchDataStore.researchReports }
    private var total: Int { researchDataStore.researchTotal }
    private var institutions: [String] { researchDataStore.researchInstitutions }
    private var loading: Bool { researchDataStore.loading }
    private var error: String? { researchDataStore.error }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xl) {
            HStack(alignment: .center) { PageHeader(title: "机构研报索引", subtitle: "共 \(total) 篇"); Spacer(); Button("完成") { dismiss() }.buttonStyle(FWSecondaryButtonStyle()) }
            HStack(spacing: FWSpacing.sm) {
                TextField("标题或关键词", text: $query).textFieldStyle(GlassTextFieldStyle()).onSubmit { Task { await search(0) } }
                FWDropdown(
                    selection: $institution,
                    options: [FWDropdownOption(value: "", label: "全部机构")] + institutions.map { FWDropdownOption(value: $0, label: $0) },
                    minWidth: 180
                )
                Button("搜索") { Task { await search(0) } }.buttonStyle(FWPrimaryButtonStyle())
            }
            if let error { ErrorBanner(text: error) { Task { await search(offset) } } }
            if loading && reports.isEmpty { LoadingBlock(rows: 7) } else if reports.isEmpty {
                EmptyState(title: "没有匹配的研报", detail: "更换关键词或机构，或翻页后再试。", systemImage: "newspaper")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                        ForEach(reports) { report in
                            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                Group {
                                    if let url = URL(string: report.url) { Link(report.title, destination: url) } else { Text(report.title) }
                                }
                                .font(FWTypography.bodySemibold)
                                .lineLimit(2)
                                .frame(height: 36, alignment: .topLeading)
                                Text("\(report.institution) · \(report.published)").font(FWTypography.caption).foregroundStyle(.secondary).lineLimit(1)
                                HStack {
                                    Spacer()
                                    Button("引用") {
                                        let tag = "[[report:\(report.id)]]"
                                        if !draft.contains(tag) { draft += (draft.isEmpty ? "" : "\n") + "《\(report.title)》\(tag)" }
                                        dismiss()
                                    }
                                    .buttonStyle(FWSecondaryButtonStyle())
                                    .controlSize(.small)
                                    .disabled(draft.components(separatedBy: "[[report:").count > 8 && !draft.contains(report.id))
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 116, maxHeight: .infinity, alignment: .topLeading)
                            .glassInset()
                        }
                    }
                }
            }
            HStack { Button("上一页") { Task { await search(max(0, offset - 10)) } }.buttonStyle(FWSecondaryButtonStyle()).disabled(offset == 0 || loading)
                Spacer(); Text("第 \(offset / 10 + 1) 页").font(FWTypography.caption).foregroundStyle(FWColors.muted); Spacer()
                Button("下一页") { Task { await search(offset + 10) } }.buttonStyle(FWSecondaryButtonStyle()).disabled(offset + reports.count >= total || loading) }
        }.padding(FWSpacing.xxl).frame(minWidth: 820, minHeight: 620).task { await search(0) }
    }

    func search(_ start: Int) async {
        await researchDataStore.searchResearch(query: query, institution: institution, limit: 10, offset: start)
        offset = start
    }
}

enum SkillFilter: String, CaseIterable {
    case all, enabled, disabled, builtIn, custom
    var title: String {
        switch self {
        case .all: "全部"
        case .enabled: "已启用"
        case .disabled: "未启用"
        case .builtIn: "内置"
        case .custom: "自定义"
        }
    }
}

struct SkillsView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var researchDataStore: ResearchDataStore
    @State private var selected: Skill?
    @State private var importer = false
    @State private var source = ""
    @State private var query = ""
    @State private var filter: SkillFilter = .all

    private var skills: [Skill] { researchDataStore.skills }
    private var builtInIDs: Set<String> { Set(researchDataStore.catalog?.skills.map(\.id) ?? []) }
    private var loading: Bool { researchDataStore.loading }
    private var busy: Bool { researchDataStore.busy }
    private var error: String? { researchDataStore.error }
    @State private var status: String?

    var filteredSkills: [Skill] {
        skills.filter { skill in
            let matchesQuery = query.isEmpty || skill.title.localizedCaseInsensitiveContains(query) || skill.id.localizedCaseInsensitiveContains(query)
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .enabled: matchesFilter = skill.enabled
            case .disabled: matchesFilter = !skill.enabled
            case .builtIn: matchesFilter = builtInIDs.contains(skill.id)
            case .custom: matchesFilter = !builtInIDs.contains(skill.id)
            }
            return matchesQuery && matchesFilter
        }
    }

    var body: some View {
        FWPage(
            title: "技能库",
            subtitle: "显式启用后才可用于研究",
            scrolls: false,
            trailing: {
                Button { importer = true } label: {
                    HStack(spacing: FWSpacing.xs) { FWIcon("lucide-plus", size: 13); Text("导入技能") }
                }
                .buttonStyle(FWPrimaryButtonStyle())
            },
            bar: {
                HStack(spacing: FWSpacing.md) {
                    HStack(spacing: FWSpacing.sm) {
                        FWIcon("lucide-search", size: 14).foregroundStyle(FWColors.muted)
                        TextField("搜索技能名称或 ID", text: $query)
                            .textFieldStyle(.plain)
                            .font(FWTypography.body)
                    }
                    .padding(.horizontal, FWSpacing.md)
                    .frame(width: 320).frame(minHeight: FWLayout.controlHeight)
                    .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                    .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.lighterBorder, lineWidth: 1))
                    FWSegmentedControl(
                        options: SkillFilter.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                        selection: $filter
                    )
                    .frame(maxWidth: 400)
                    Spacer(minLength: 0)
                }
            },
            content: {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                if let status { StatusMessage(text: status) }
                HStack(alignment: .top, spacing: FWSpacing.lg) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: FWSpacing.xs) {
                            if loading { LoadingBlock(rows: 6) }
                            ForEach(filteredSkills) { skill in
                                Button { Task { await open(skill) } } label: {
                                    HStack(spacing: FWSpacing.md) {
                                        VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                            Text(skill.title).font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink)
                                            HStack(spacing: FWSpacing.xs) {
                                                Text(skill.id).font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                                Badge(text: builtInIDs.contains(skill.id) ? "内置" : "自定义", tone: builtInIDs.contains(skill.id) ? FWColors.accent : FWColors.warning)
                                            }
                                        }
                                        Spacer(minLength: FWSpacing.sm)
                                        Badge(text: skill.enabled ? "已启用" : "未启用", tone: skill.enabled ? FWColors.connected : FWColors.quiet)
                                    }
                                    .padding(FWSpacing.md)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selected?.id == skill.id ? FWColors.accentDim : FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.control))
                                    .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
                                }
                                .buttonStyle(.plain)
                            }
                            if !loading && filteredSkills.isEmpty {
                                EmptyState(title: skills.isEmpty ? "还没有技能" : "无匹配技能", detail: skills.isEmpty ? "从 GitHub 的 SKILL.md 导入研究流程。" : "尝试更换搜索词或筛选条件。")
                            }
                        }
                        .padding(FWSpacing.sm)
                    }
                    .frame(width: 360).frame(maxHeight: .infinity)
                    .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card))
                    .overlay(RoundedRectangle(cornerRadius: FWRadius.card).stroke(FWColors.border, lineWidth: 1))
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            if let selected {
                                SectionHeader(title: selected.title, subtitle: selected.id)
                                ScrollView {
                                    Text(selected.instructions)
                                        .font(FWTypography.body)
                                        .foregroundStyle(FWColors.ink)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                Divider().overlay(FWColors.navLine)
                                HStack(spacing: FWSpacing.sm) {
                                    Toggle("启用该技能", isOn: Binding(get: { selected.enabled }, set: { value in Task { await toggle(selected, enabled: value) } })).disabled(busy)
                                    Spacer(minLength: FWSpacing.sm)
                                    Button("删除技能", role: .destructive) { Task { await remove(selected) } }
                                        .buttonStyle(FWSecondaryButtonStyle())
                                        .disabled(busy)
                                    Button("在研究中提问") {
                                        model.assistantOpen = true
                                        model.messages.append(ChatMessage(role: .user, text: "/\(selected.id) 请按该技能复核当前自选股"))
                                        Task { await model.askResearch() }
                                    }
                                    .buttonStyle(FWPrimaryButtonStyle())
                                }
                            } else {
                                EmptyState(title: "选择技能", detail: "查看说明并明确启用。导入内容只作为研究指令，不会自动执行本机操作。")
                                Spacer(minLength: 0)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        )
        .task { await load() }.sheet(isPresented: $importer) { importSheet }
    }

    var importSheet: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            PageHeader(title: "导入 SKILL.md", subtitle: "支持 GitHub 文件链接、raw 地址，或直接粘贴技能文本。")
            TextEditor(text: $source).fwEditorBox(minHeight: 240).frame(height: 260)
            HStack { Spacer(); Button("取消") { importer = false }.buttonStyle(FWSecondaryButtonStyle()); Button("导入") { Task { await importSkill() } }.buttonStyle(FWPrimaryButtonStyle()).disabled(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy) }
        }.padding(FWSpacing.xxl).frame(width: 620)
    }

    func load() async {
        await researchDataStore.loadSkills(account: model.activeAccountID)
        if let selected { self.selected = skills.first(where: { $0.id == selected.id }) }
    }
    func open(_ skill: Skill) async {
        selected = skills.first(where: { $0.id == skill.id }) ?? skill
    }
    func toggle(_ skill: Skill, enabled: Bool) async {
        await researchDataStore.toggleSkill(id: skill.id, enabled: enabled, account: model.activeAccountID)
        status = enabled ? "技能已启用。" : "技能已停用。"
        await load()
    }
    func remove(_ skill: Skill) async {
        await researchDataStore.removeSkill(id: skill.id, account: model.activeAccountID)
        selected = nil
        status = "技能已删除。"
        await load()
    }
    func importSkill() async {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        await researchDataStore.importSkill(url: text.hasPrefix("http") ? text : nil, text: text.hasPrefix("http") ? nil : text, account: model.activeAccountID)
        source = ""
        importer = false
        await load()
    }
}

struct ConditionsTableView: View {
    let conditions: [BriefConditionDTO]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: FWSpacing.md) {
                header("指标", width: 120)
                header("观察值", width: 100)
                header("阈值", width: 100)
                header("状态", width: 100)
            }
            .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
            Divider()
            ForEach(conditions) { row in
                HStack(spacing: FWSpacing.md) {
                    cell(row.metric ?? "—", width: 120)
                    cell(row.value ?? "—", width: 100)
                    cell(row.threshold ?? "—", width: 100)
                    HStack {
                        if let met = row.met {
                            Badge(text: met ? "满足" : "未满足", tone: met ? .green : .orange)
                        } else {
                            Text("—").foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .frame(width: 100)
                }
                .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
                Divider().opacity(0.5)
            }
        }
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: FWRadius.control))
    }

    func header(_ title: String, width: CGFloat? = nil) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }

    func cell(_ text: String, width: CGFloat? = nil) -> some View {
        Text(text).font(.callout).lineLimit(2)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }
}

// MARK: - Brief report structured views

private struct BriefReportHeader: View {
    let detail: BriefDetailDTO
    let selected: BriefListItemDTO?

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            HStack {
                Text(selected?.kindLabel ?? "观测报告").font(FWTypography.pageTitle)
                Spacer()
                if selected?.kind == "post" {
                    Badge(text: "盘后复盘", tone: .blue)
                } else {
                    Badge(text: "盘前计划", tone: .secondary)
                }
            }
            Text("\(selected?.sessionDay ?? "交易日待确认") · 生成于 \(selected?.createdAt ?? "—")")
                .font(.callout).foregroundStyle(.secondary)
            let metrics = headerMetrics
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                ForEach(Array(metrics.enumerated()), id: \.offset) { _, item in
                    MetricView(label: item.label, value: item.value)
                }
            }
        }
    }

    var headerMetrics: [(label: String, value: String)] {
        var result: [(String, String)] = []
        for wallet in detail.wallets {
            if let cash = wallet.cash?.int {
                result.append(("\(wallet.currency ?? "—") 现金", Money.format(cash, currency: wallet.currency ?? "CNY")))
            }
        }
        result.append(("模拟持仓", "\(detail.positions.count) 只"))
        return result
    }
}

private struct BriefModelView: View {
    let model: BriefModelDTO?

    var body: some View {
        guard let model else { return AnyView(EmptyView()) }
        return AnyView(VStack(alignment: .leading, spacing: FWSpacing.sm) {
            Label("模型解读", systemImage: "sparkles").font(.headline)
            Text("\(model.name ?? "未知模型") · \(model.provider ?? "未知来源") · 延迟 \(model.latencyMs?.int ?? 0)ms")
                .font(.callout).textSelection(.enabled)
        }.glassInset())
    }
}

private struct BriefComparisonView: View {
    let comparison: BriefComparisonDTO

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            SectionHeader(title: "策略对照", subtitle: "模拟组合 vs 基准")
            HStack(spacing: FWSpacing.lg) {
                comparisonColumn(title: "模拟组合", side: comparison.strategy)
                comparisonColumn(title: "基准", side: comparison.benchmark)
            }
        }
    }

    func comparisonColumn(title: String, side: BriefComparisonSideDTO?) -> some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            Text(title).font(.headline)
            MetricView(label: "收益率", value: Money.percent(side?.returnPct?.double))
            MetricView(label: "最大回撤", value: Money.percent(side?.maxDrawdown?.double))
            MetricView(label: "交易次数", value: "\(side?.trades?.int ?? 0)")
            MetricView(label: "胜率", value: Money.percent(side?.winRate?.double))
        }
        .glassInset()
    }
}

private struct BriefObservationsView: View {
    let observations: [BriefObservationDTO]

    var body: some View {
        guard !observations.isEmpty else { return AnyView(EmptyView()) }
        return AnyView(VStack(alignment: .leading, spacing: FWSpacing.lg) {
            SectionHeader(title: "观察项", subtitle: "按交易市场的最新可得收盘日对齐 · 日线采用不复权价格")
            ForEach(observations) { row in
                observationCard(row)
            }
        })
    }

    func observationCard(_ row: BriefObservationDTO) -> some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            HStack {
                Text(row.title ?? "—").font(.headline)
                Spacer()
                if let severity = row.severity {
                    Badge(text: severity, tone: severity == "high" ? .red : (severity == "medium" ? .orange : .secondary))
                }
            }
            Text(row.text ?? "").font(.callout).foregroundStyle(.secondary)
        }.glassInset()
    }
}

private struct BriefWalletsView: View {
    let wallets: [BriefWalletDTO]

    var body: some View {
        guard !wallets.isEmpty else { return AnyView(EmptyView()) }
        return AnyView(VStack(alignment: .leading, spacing: FWSpacing.lg) {
            SectionHeader(title: "模拟资金", subtitle: "金额按币种分列")
            ForEach(wallets) { wallet in
                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                    Text("\(wallet.currency ?? "—") 模拟账本").font(.headline)
                    MetricView(label: "现金余额", value: Money.format(wallet.cash?.int ?? 0, currency: wallet.currency ?? "CNY"))
                }.glassInset()
            }
        })
    }
}

private struct BriefRisksView: View {
    let risks: [BriefRiskDTO]

    var body: some View {
        guard !risks.isEmpty else { return AnyView(EmptyView()) }
        return AnyView(VStack(alignment: .leading, spacing: FWSpacing.lg) {
            SectionHeader(title: "风险提示")
            ForEach(risks) { risk in
                HStack(spacing: FWSpacing.sm) {
                    Badge(text: risk.title ?? "风险", tone: .orange)
                    Text(risk.detail ?? "").font(.callout)
                    Spacer()
                }.glassInset()
            }
        })
    }
}

private struct BriefPositionsView: View {
    let positions: [BriefPositionDTO]

    var body: some View {
        guard !positions.isEmpty else { return AnyView(EmptyView()) }
        return AnyView(VStack(alignment: .leading, spacing: FWSpacing.lg) {
            SectionHeader(title: "持仓明细")
            VStack(spacing: 0) {
                HStack(spacing: FWSpacing.md) {
                    header("代码", width: 100)
                    header("名称")
                    header("数量", width: 80)
                    header("成本价", width: 90)
                    header("现价", width: 90)
                    header("盈亏%", width: 80)
                }
                .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.sm)
                Divider()
                ForEach(positions) { position in
                    HStack(spacing: FWSpacing.md) {
                        cell(position.symbol ?? "—", width: 100)
                        cell(position.name ?? "—")
                        cell("\(position.quantity?.int ?? 0)", width: 80)
                        cell(position.avgPrice?.double.map { String(format: "%.2f", $0) } ?? "—", width: 90)
                        cell(position.currentPrice?.double.map { String(format: "%.2f", $0) } ?? "—", width: 90)
                        cell(Money.percent(position.pnlPct?.double), width: 80)
                    }
                    .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.sm)
                    Divider().opacity(0.5)
                }
            }
            .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: FWRadius.control))
        })
    }

    func header(_ title: String, width: CGFloat? = nil) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }

    func cell(_ text: String, width: CGFloat? = nil) -> some View {
        Text(text).font(.callout).lineLimit(1)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }
}

private struct BriefFillsView: View {
    let fills: [BriefFillDTO]

    var body: some View {
        guard !fills.isEmpty else { return AnyView(EmptyView()) }
        return AnyView(VStack(alignment: .leading, spacing: FWSpacing.lg) {
            SectionHeader(title: "近期模拟成交")
            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                ForEach(fills) { fill in
                    HStack(spacing: FWSpacing.sm) {
                        VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                            Text(fill.symbol ?? "—").font(.headline)
                            Text("\(fill.date ?? "") · \(fill.side == "buy" ? "买入" : "卖出") \(fill.quantity?.int ?? 0) 股 · \(fill.price?.double.map { String(format: "%.2f", $0) } ?? "—")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let pnl = fill.pnl?.double {
                            Text(Money.percent(pnl))
                                .font(.callout).foregroundStyle(pnl >= 0 ? .green : .red)
                        }
                    }.glassInset()
                }
            }
        })
    }
}