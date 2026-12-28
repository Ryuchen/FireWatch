import SwiftUI
import AppKit
import UniformTypeIdentifiers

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
                .buttonStyle(.fwSecondary)
                .disabled(researchDataStore.loading)
            },
            content: {
                if let error = researchDataStore.error { ErrorBanner(text: error) { Task { await load() } } }
                if let status = researchDataStore.status { StatusMessage(text: status) }
                if researchDataStore.loading && researchDataStore.briefs.isEmpty { BriefsSkeletonView() }
                FWSection {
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
                                fwInput("计划交易日 YYYY-MM-DD", text: $planDay).textFieldStyle(FWTextFieldStyle()).frame(maxWidth: 240)
                            }
                            Toggle("读取日 K 线", isOn: $daily)
                            Toggle("生成模型解读", isOn: $useModel)
                            Spacer(minLength: 0)
                        }
                        HStack {
                            Button("生成盘前计划") { Task { await generate("pre") } }.buttonStyle(.fwPrimary)
                            Button("生成盘后复盘") { Task { await generate("post") } }.buttonStyle(.fwSecondary)
                            if researchDataStore.busy { ProgressView().controlSize(.small) }
                        }.disabled(researchDataStore.busy)
                    }
                }
                if model.market == .CN {
                    FWSection {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            SectionHeader(title: "定时报告", subtitle: "下次盘前 \(schedule?.nextAt?.pre ?? "—") · 盘后 \(schedule?.nextAt?.post ?? "—")")
                            Toggle("按交易日自动生成", isOn: $scheduled)
                            HStack(alignment: .bottom, spacing: FWSpacing.lg) {
                                FWField("盘前时间") { fwInput("08:30", text: $pre).textFieldStyle(FWTextFieldStyle()) }.frame(width: 140)
                                FWField("盘后时间") { fwInput("15:30", text: $post).textFieldStyle(FWTextFieldStyle()) }.frame(width: 140)
                                Button("保存定时") { Task { await saveSchedule() } }.buttonStyle(.fwSecondary).disabled(researchDataStore.busy || (scheduled && !daily))
                            }
                            if scheduled && !daily { Text("开启定时报告需要启用日 K 线。").fwText(.detail).foregroundStyle(FWColors.warningText) }
                        }
                    }
                }
                HStack(alignment: .top, spacing: FWSpacing.lg) {
                    FWSection {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "报告历史")
                            if researchDataStore.briefs.isEmpty && !researchDataStore.loading {
                                EmptyState(title: "还没有观测报告", detail: "先选择样本并生成盘前计划或盘后复盘。", systemImage: "calendar")
                            } else {
                                ForEach(researchDataStore.briefs) { item in
                                    Button { Task { await open(item.id) } } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                                Text(item.kindLabel).fwText(.cardTitle).foregroundStyle(FWColors.ink)
                                                Text("\(item.sessionDay ?? "交易日待确认") · \(item.createdAt ?? "")")
                                                    .fwText(.caption).foregroundStyle(FWColors.quiet)
                                            }
                                            Spacer()
                                            Text(item.createdAt ?? "").fwText(.caption).foregroundStyle(FWColors.quiet)
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).padding(.vertical, FWSpacing.sm)
                                    Divider().overlay(FWColors.navLine)
                                }
                            }
                        }
                    }.frame(width: 300, alignment: .leading)
                    FWSection {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            if let detail = researchDataStore.briefDetail {
                                BriefReportHeader(detail: detail, selected: selectedBrief)
                                if let id = selectedBriefID {
                                    DecisionLinkButton(kind: .brief, target: String(id),
                                        symbols: detail.observations.map(\.symbol) + (detail.conditions ?? []).map(\.symbol) + detail.positions.map(\.symbol))
                                }
                                BriefModelView(model: detail.model)
                                if let comparison = detail.comparison {
                                    BriefComparisonView(comparison: comparison, report: selectedBriefID)
                                }
                                BriefObservationsView(observations: detail.observations)
                                BriefWalletsView(wallets: detail.wallets)
                                BriefRisksView(risks: detail.risks)
                                BriefPositionsView(positions: detail.positions)
                                BriefFillsView(fills: detail.fills)
                                if let conditions = detail.conditions, !conditions.isEmpty {
                                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                        Text("次日观察条件").fwText(.sectionTitle).foregroundStyle(FWColors.ink)
                                        ConditionsTableView(conditions: conditions, report: selectedBriefID)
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
        .task(id: "\(model.activeAccountID)-\(model.market.rawValue)") {
            selectedBriefID = nil
            let target = model.takeSource(.brief).flatMap(Int.init)
            await load()
            if let target, !Task.isCancelled { await open(target) }
        }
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
            kind: kind,
            market: model.market,
            account: model.activeAccountID,
            boards: boards,
            watch: model.account.stocks.map(\.symbol),
            daily: daily,
            useModel: useModel,
            planDay: planDay.isEmpty ? nil : planDay
        )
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
    }
}

struct BriefsSkeletonView: View {
    var body: some View {
        HStack(alignment: .top, spacing: FWSpacing.xl) {
            FWSection { VStack(alignment: .leading, spacing: FWSpacing.md) { SectionHeader(title: "报告历史"); LoadingBlock(rows: 6) } }.frame(width: FWLayout.rightColumnWidth)
            FWSection { VStack(alignment: .leading, spacing: FWSpacing.lg) { SectionHeader(title: "报告详情"); LoadingBlock(rows: 8) } }.frame(maxWidth: .infinity)
        }
    }
}

struct ResearchDraft {
    var text = ""
    var accountID = ""
    var scope = "account"
    var attachment:Data?
    var fileName = ""
    var depth = "standard"
    var question: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct ResearchAssistantDrawer: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var researchDataStore: ResearchDataStore
    @Binding var draft: ResearchDraft
    let onClose: () -> Void
    @State private var reportsOpen = false
    @State private var choosingFile = false
    @State private var paramsOpen = false
    @State private var tab = "chat"
    @State private var wide = false
    @State private var expandedEvidence: Int?
    @FocusState private var draftFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("fw-reasoning-effort") private var reasoningEffort = ""
    @State private var selectedModelID = ""
    @State private var modelSwitching = false
    @State private var loadingModels = true
    @State private var notice: String?

    private let examples = [
        (icon: "lucide-trending-up", question: "比较自选股最近 20 日的趋势、量能与风险"),
        (icon: "lucide-shield-check", question: "当前自选中有哪些标的存在明显回撤风险？"),
        (icon: "lucide-file-text", question: "梳理自选股相关的近期研报观点与分歧"),
    ]

    private let effortOptions = [
        FWDropdownOption(value: "", label: "默认"),
        FWDropdownOption(value: "low", label: "低"),
        FWDropdownOption(value: "medium", label: "中"),
        FWDropdownOption(value: "high", label: "高"),
    ]

    private var scopeAccount: BrokerAccount {
        model.accounts.first(where: { $0.id == draft.accountID }) ?? model.account
    }

    private var portfolios: [PortfolioDTO] { researchDataStore.portfolios }

    private var scopeOptions: [FWDropdownOption<String>] {
        var items = [FWDropdownOption(value: "account", label: "自选池 · \(scopeAccount.name)")]
        items += scopeAccount.stocks.map { FWDropdownOption(value: "stock:\($0.symbol)", label: "个股 · \($0.name)") }
        items += portfolios.map { FWDropdownOption(value: "group:\($0.id)", label: "组合 · \($0.name ?? $0.id)") }
        return items
    }

    private var resolvedSymbols: [String] {
        if draft.scope.hasPrefix("stock:") {
            let symbol = String(draft.scope.dropFirst(6))
            return symbol.isEmpty ? scopeAccount.stocks.map(\.symbol) : [symbol]
        }
        if draft.scope.hasPrefix("group:"),
           let group = portfolios.first(where: { $0.id == String(draft.scope.dropFirst(6)) }),
           !group.stocks.isEmpty {
            return group.stocks.map(\.symbol)
        }
        return scopeAccount.stocks.map(\.symbol)
    }

    private var scopeBrief: String {
        if draft.scope.hasPrefix("stock:") {
            let symbol = String(draft.scope.dropFirst(6))
            return scopeAccount.stocks.first(where: { $0.symbol == symbol })?.name ?? "1 只标的"
        }
        if draft.scope.hasPrefix("group:"), let group = portfolios.first(where: { $0.id == String(draft.scope.dropFirst(6)) }) {
            return "\(group.name ?? group.id)"
        }
        return resolvedSymbols.isEmpty ? "可输入股票" : "每次 \(min(resolvedSymbols.count, 6)) 只"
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

    private var drawerWidth: CGFloat { wide ? 640 : 440 }

    private var modelLabel: String {
        if loadingModels { return "读取模型…" }
        let provider = researchDataStore.modelSettings?.providers.first { $0.id == selectedModelID }
        return provider?.model ?? "未配置模型"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(FWColors.border).frame(height: 1)
            if tab == "chat" { chatPane } else { evidencePane }
        }
        .frame(maxWidth: drawerWidth, maxHeight: .infinity, alignment: .top)
        .background(FWColors.canvas)
        .overlay(alignment: .leading) { Rectangle().fill(FWColors.border).frame(width: 1) }
        .sheet(isPresented: $reportsOpen, onDismiss: { draftFocused = true }) {
            ReportLibraryView(model: model, draft: $draft.text)
        }
        .task {
            draftFocused = true
            if draft.accountID.isEmpty { draft.accountID = model.activeAccountID }
            await loadModels()
        }
        .fileImporter(isPresented:$choosingFile,allowedContentTypes:[.json]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom:url)
                defer { try? handle.close() }
                guard let bytes = try handle.read(upToCount:32*1024*1024+1),bytes.count <= 32*1024*1024 else {
                    throw APIError.http(status:413,detail:"研究文件上限为 32 MiB。")
                }
                model.researchSnapshot = nil
                draft.attachment = bytes
                draft.fileName = url.lastPathComponent
                notice = nil
                draftFocused = true
            } catch { notice = error.fireWatchMessage }
        }
        .task(id: draft.accountID) { await loadPortfolios() }
        .onChange(of:model.researchSnapshot?.title,initial:true) {
            if model.researchSnapshot != nil { draft.attachment = nil }
        }
        .onChange(of: model.researchEvidence) { expandedEvidence = nil }
        .onChange(of: draftFocused) { _, focused in
            if focused { paramsOpen = false }
        }
        .onChange(of: tab) {
            paramsOpen = false
            if tab == "chat" { draftFocused = true }
        }
        .onChange(of: paramsOpen) { _, open in
            draftFocused = !open && tab == "chat"
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Text("研究助手").fwText(.sectionTitle)
            FWSegmentedControl(options: [
                FWSegmentedOption(value: "chat", label: "对话"),
                FWSegmentedOption(value: "evidence", label: model.researchEvidence.isEmpty ? "证据" : "证据 \(model.researchEvidence.count)")
            ], selection: $tab)
            .frame(width: model.researchEvidence.isEmpty ? 116 : 140)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                AssistantIconButton(icon: "lucide-square-pen", label: "新对话", disabled: model.researchBusy || model.messages.isEmpty) {
                    model.messages = []
                    model.researchEvidence = []
                    model.researchError = nil
                    draft.text = ""
                    notice = nil
                    paramsOpen = false
                    tab = "chat"
                    draftFocused = true
                }
                AssistantIconButton(icon: "lucide-maximize-2", label: wide ? "恢复抽屉宽度" : "加宽抽屉", active: wide) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { wide.toggle() }
                }
                AssistantIconButton(icon: "lucide-x", label: "关闭研究助手", action: onClose)
                    .keyboardShortcut(paramsOpen ? nil : .cancelAction)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
    }

    private var chatPane: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                if model.messages.isEmpty {
                    ScrollView { emptyState.padding(.horizontal, 20).padding(.top, 40) }
                } else {
                    messageScroll
                }
                if paramsOpen {
                    Color.clear.contentShape(Rectangle()).onTapGesture { paramsOpen = false }
                    paramsPopover.padding(.horizontal, 16).padding(.bottom, 4)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            composerArea
        }
    }

    private var messageScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(model.messages) { message in
                        messageRow(message).id(message.id)
                    }
                }
                .padding(20)
            }
            .onAppear { scrollToBottom(proxy, animated: false) }
            .task(id: model.focusMessage) {
                if let id = model.focusMessage {
                    proxy.scrollTo(id, anchor: .top)
                    model.focusMessage = nil
                }
            }
            .onChange(of: model.messages.count) { scrollToBottom(proxy) }
            .onChange(of: model.messages.last?.text) {
                if model.researchBusy { scrollToBottom(proxy, animated: false) }
            }
        }
    }

    @ViewBuilder
    private func messageRow(_ message: ChatMessage) -> some View {
        if message.role == .user {
            Text(verbatim: message.text)
                .fwText(.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(FWColors.inset, in: RoundedRectangle(cornerRadius: 10))
                .frame(maxWidth: (drawerWidth - 40) * 0.8, alignment: .trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else if !message.text.isEmpty || (model.researchBusy && message.id == model.messages.last?.id) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image("BrandLogo", bundle: .fireWatch).resizable().frame(width: 18, height: 18)
                    Text("吹哨人").fwText(.label).foregroundStyle(FWColors.muted)
                }
                if message.text.isEmpty {
                    ProgressView("正在查阅研究资料…")
                        .controlSize(.small)
                        .fwText(.detail)
                        .foregroundStyle(FWColors.quiet)
                } else {
                    if message.reportListing != true || (message.citations ?? []).isEmpty {
                        Text(verbatim: message.text)
                            .fwText(.body)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    MessageEvidenceView(message: message)
                    AssistantIconButton(icon: "lucide-copy", label: "复制回复") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(message.text, forType: .string)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image("BrandSymbol", bundle: .fireWatch).resizable().frame(width: 32, height: 32)
                .padding(.bottom, 8)
            Text("今天想研究什么？").fwText(.sectionTitle)
            Text("输入股票名称、代码或问题，也可以从自选池开始。")
                .fwText(.detail)
                .foregroundStyle(FWColors.quiet)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(examples, id: \.question) { item in
                    Button { ask(item.question) } label: {
                        HStack(spacing: 12) {
                            FWIcon(item.icon, size: 16).foregroundStyle(FWColors.accentText)
                            Text(item.question).fwText(.body).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            FWIcon("lucide-chevron-right", size: 14).foregroundStyle(FWColors.quiet)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.researchBusy || modelSwitching)
                    if item.question != examples.last?.question {
                        Rectangle().fill(FWColors.border).frame(height: 1).padding(.leading, 28)
                    }
                }
            }
            .padding(.top, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var composerArea: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return VStack(alignment: .leading, spacing: 8) {
            if let notice = model.researchError ?? notice, !paramsOpen {
                HStack(spacing: 8) {
                    FWIcon("lucide-triangle-alert", size: 15)
                    Text(notice).fwText(.detail).lineLimit(3).textSelection(.enabled)
                    Spacer(minLength: 0)
                    if model.researchError != nil, draft.text.isEmpty,
                       let last = model.messages.last(where: { $0.role == .user }) {
                        Button("重新编辑") {
                            draft.text = last.text
                            draftFocused = true
                            model.researchError = nil
                        }
                        .buttonStyle(.plain)
                        .fwText(.label).foregroundStyle(FWColors.accentText)
                    }
                    AssistantIconButton(icon: "lucide-x", label: "关闭提示") {
                        self.notice = nil
                        model.researchError = nil
                    }
                }
                .foregroundStyle(FWColors.errorText)
            }
            VStack(spacing: 8) {
                if let snapshot = model.researchSnapshot {
                    HStack(spacing:8) {
                        Text(snapshot.title).fwText(.detail).lineLimit(1)
                        Spacer()
                        AssistantIconButton(icon:"lucide-x",label:"移除研究快照") { model.researchSnapshot = nil }
                    }
                }
                if draft.attachment != nil {
                    HStack(spacing:8) {
                        Text("本机选股 · "+draft.fileName).fwText(.detail).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        AssistantIconButton(icon:"lucide-x",label:"移除研究文件") { draft.attachment = nil }
                    }
                }
                TextField("", text: $draft.text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .fwText(.body)
                    .lineLimit(1...4)
                    .frame(minHeight: 22, alignment: .topLeading)
                    .overlay(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
                        if draft.text.isEmpty {
                            Text("输入研究问题…").fwText(.detail).foregroundStyle(FWColors.quiet)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .focused($draftFocused)
                    .accessibilityLabel("研究问题")
                    .onKeyPress(.return, phases: .down) { press in
                        let editor = NSApp.keyWindow?.firstResponder as? NSTextView
                        guard editor?.hasMarkedText() != true else { return .ignored }
                        if press.modifiers.contains(.shift) {
                            guard let editor else { return .ignored }
                            editor.insertNewlineIgnoringFieldEditor(nil)
                        } else {
                            send()
                        }
                        return .handled
                    }
                    .padding(.horizontal, 4)
                HStack(spacing: 4) {
                    AssistantIconButton(icon: "lucide-book-open", label: "检索与引用研报") {
                        paramsOpen = false
                        reportsOpen = true
                    }
                    AssistantIconButton(icon: "lucide-sliders-horizontal", label: "研究参数设置", active: paramsOpen) {
                        paramsOpen.toggle()
                    }
                    AssistantIconButton(icon:"lucide-file-text",label:"附加选股 JSON（仅在本机处理）",disabled:model.researchBusy) {
                        paramsOpen = false
                        choosingFile = true
                    }
                    Text(scopeBrief)
                        .fwText(.detail)
                        .foregroundStyle(FWColors.quiet)
                        .lineLimit(1)
                        .help(scopeBrief)
                    Spacer(minLength: 0)
                    FWDropdown(
                        selection: Binding(get: { selectedModelID }, set: { next in
                            if next != selectedModelID { switchModel(next) }
                        }),
                        options: modelOptions,
                        placeholder: modelLabel,
                        minWidth: 0,
                        arrowEdge: .top,
                        fillWidth: true,
                        inlineLabel: modelLabel
                    )
                    .accessibilityLabel("切换研究模型")
                    .help(modelOptions.first { $0.value == selectedModelID }?.label ?? modelLabel)
                    .disabled(modelSwitching || modelOptions.isEmpty || model.researchBusy)
                    .frame(maxWidth: wide ? 260 : 172)
                    sendButton
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(FWColors.panel, in: shape)
            .overlay(shape.strokeBorder(draftFocused ? FWColors.focus : FWColors.fieldLine, lineWidth: draftFocused ? 2 : 1)
                .allowsHitTesting(false))
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private var sendButton: some View {
        let busy = model.researchBusy
        let enabled = busy || (!modelSwitching && !draft.question.isEmpty)
        let label = busy ? "停止研究" : "发送问题"
        return Button {
            if busy { model.stopResearch() } else { send() }
        } label: {
            Group {
                if busy { RoundedRectangle(cornerRadius: 2).frame(width: 10, height: 10) }
                else { FWIcon("lucide-arrow-up", size: 16) }
            }
            .foregroundStyle(enabled ? FWColors.accentInk : FWColors.disabledText)
            .frame(width: 28, height: 28)
            .background(enabled ? FWColors.accent : FWColors.disabledBg, in: RoundedRectangle(cornerRadius: FWRadius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .help(busy ? label : "发送问题 · 回车发送，Shift + 回车换行")
    }

    private var paramsPopover: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("研究参数").fwText(.sectionTitle)
                Spacer()
                AssistantIconButton(icon: "lucide-x", label: "关闭研究参数") { paramsOpen = false }
                    .keyboardShortcut(.cancelAction)
            }
            paramFieldRow("证券账户", currentLabel: currentAccountLabel, options: model.accounts.map { FWDropdownOption(value: $0.id, label: $0.broker.isEmpty ? $0.name : "\($0.name) · \($0.broker)") }, selected: draft.accountID) { next in
                draft.attachment = nil
                model.researchSnapshot = nil
                draft.accountID = next
                draft.scope = "account"
            }
            paramFieldRow("用户账户", currentLabel: model.userID != nil ? "\(model.userName) · 当前" : "本机工作区 · 访客",
                          options: [FWDropdownOption(value: "switch", label: model.userID != nil ? "切换 / 登录其他用户…" : "登录用户账户…")], selected: "current") { _ in
                switchUser()
            }
            paramFieldRow("研究范围", currentLabel: "自选池", options: scopeOptions, selected: draft.scope) { draft.scope = $0; model.researchSnapshot = nil }
            Button("附加所选范围的行情快照（最多 6 只）") {
                do {
                    model.researchSnapshot = try ResearchSnapshot(page:model.selected,scope:resolvedSymbols,quotes:model.quotes)
                    paramsOpen = false
                } catch { notice = error.fireWatchMessage }
            }.buttonStyle(.fwSecondary).disabled(resolvedSymbols.isEmpty || model.researchBusy)
            paramFieldRow("研究深度",currentLabel:"标准",options:[FWDropdownOption(value:"standard",label:"标准"),
                FWDropdownOption(value:"deep",label:"深度复核（模型对话会多次请求）")],selected:draft.depth) { draft.depth = $0 }
            paramFieldRow("推理强度", currentLabel: "默认", options: effortOptions, selected: reasoningEffort) { reasoningEffort = $0 }
        }
        .padding(16)
        .frame(width: 328)
        .background(shape.fill(FWColors.panel).shadow(color: Color.black.opacity(0.12), radius: 12, y: 4))
        .overlay(shape.strokeBorder(FWColors.border).allowsHitTesting(false))
    }

    private func paramFieldRow(_ title: String, currentLabel: String, options: [FWDropdownOption<String>], selected: String, onSelect: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).fwText(.label).foregroundStyle(FWColors.muted)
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
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("数据来源").fwText(.sectionTitle)
                    Spacer()
                    AssistantIconButton(icon: "lucide-book-open", label: "检索与引用研报") { reportsOpen = true }
                }
                .padding(.bottom, 8)
                if model.researchEvidence.isEmpty {
                    Text("研究完成后，在这里查看引用的行情、日线、研报和本地数据。")
                        .fwText(.detail)
                        .foregroundStyle(FWColors.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(Array(model.researchEvidence.enumerated()), id: \.offset) { index, item in
                        let open = expandedEvidence == index
                        Rectangle().fill(FWColors.border).frame(height: 1)
                        Button { expandedEvidence = open ? nil : index } label: {
                            HStack(spacing: 8) {
                                FWIcon("lucide-file-text", size: 15).foregroundStyle(FWColors.quiet)
                                Text(evidenceTitle(item)).fwText(.label)
                                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                FWIcon("lucide-chevron-down", size: 14)
                                    .foregroundStyle(FWColors.quiet).rotationEffect(.degrees(open ? 180 : 0))
                            }
                            .frame(minHeight: 40).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(open ? "已展开" : "已收起")
                        if open {
                            if let address = item["url"]?.stringValue,let url = URL(string:address),url.scheme == "https",
                               url.host != nil,url.user == nil,url.password == nil {
                                Link("打开来源",destination:url).fwText(.label).padding(.leading,24)
                            }
                            RecordInspector(value: item, excluded: ["title"])
                                .padding(.leading, 24).padding(.bottom, 16)
                        }
                    }
                }
            }
            .padding(20)
        }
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
        guard !draft.accountID.isEmpty else { return }
        let accountKey = draft.accountID
        await researchDataStore.loadPortfolios(account: accountKey)
        if draft.accountID != accountKey { return }
        if !scopeOptions.contains(where: { $0.value == draft.scope }) {
            draft.scope = "account"
        }
    }

    private func loadModels() async {
        await researchDataStore.loadModelSettings()
        loadingModels = false
        if researchDataStore.modelSettings == nil { notice = researchDataStore.error }
        let active = researchDataStore.modelSettings?.active ?? ""
        selectedModelID = modelOptions.contains(where: { $0.value == active }) ? active : (modelOptions.first?.value ?? "")
    }

    private func switchModel(_ provider: String) {
        guard !modelSwitching else { return }
        modelSwitching = true
        Task {
            defer { modelSwitching = false }
            await researchDataStore.switchModel(id: provider)
            notice = researchDataStore.error
            let active = researchDataStore.modelSettings?.active ?? ""
            selectedModelID = modelOptions.contains(where: { $0.value == active }) ? active : (modelOptions.first?.value ?? "")
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        guard let id = model.messages.last?.id else { return }
        if animated && !reduceMotion {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) }
        } else {
            proxy.scrollTo(id, anchor: .bottom)
        }
    }

    private func ask(_ question: String) {
        guard !model.researchBusy, !modelSwitching else { return }
        notice = nil
        paramsOpen = false
        let account = model.activeAccountID
        let owner = model.userID
        let snapshot = model.researchSnapshot
        let symbols = snapshot?.symbols ?? resolvedSymbols
        let effort = reasoningEffort
        let file = draft.attachment,deep = draft.depth == "deep"
        Task { @MainActor in
            guard !model.researchBusy, model.activeAccountID == account, model.userID == owner else { return }
            var message = ChatMessage(role:.user,text:question)
            if file != nil { message.localOnly = true }
            model.messages.append(message)
            await model.askResearch(symbols:symbols,reasoningEffort:effort,deep:deep,attachment:file,snapshot:snapshot)
            if model.researchError == nil, snapshot?.value == model.researchSnapshot?.value { model.researchSnapshot = nil }
            if file != nil, model.activeAccountID == account,model.userID == owner,draft.attachment == file {
                if model.researchError == nil { draft.attachment = nil }
                else if draft.text.isEmpty { draft.text = question }
            }
        }
    }

    private func send() {
        guard !draft.question.isEmpty, !model.researchBusy, !modelSwitching else { return }
        ask(draft.question)
        draft.text = ""
        draftFocused = true
    }
}

private struct AssistantIconButton: View {
    let icon: String
    let label: String
    var active = false
    var disabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            FWIcon(icon, size: 16)
                .foregroundStyle(iconColor)
                .frame(width: 28, height: 28)
                .background(active ? FWColors.accentDim : (hovering && !disabled ? FWColors.inset : Color.clear), in: RoundedRectangle(cornerRadius: FWRadius.control))
                .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }

    private var iconColor: Color {
        if disabled { return FWColors.quiet }
        if active { return FWColors.accentText }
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
            FWDialogHeader(title: "机构研报索引", subtitle: "共 \(total) 篇")
            HStack(spacing: FWSpacing.sm) {
                fwInput("标题或关键词", text: $query).textFieldStyle(FWTextFieldStyle()).onSubmit { Task { await search(0) } }
                FWDropdown(
                    selection: $institution,
                    options: [FWDropdownOption(value: "", label: "全部机构")] + institutions.map { FWDropdownOption(value: $0, label: $0) },
                    minWidth: 180
                )
                Button("搜索") { Task { await search(0) } }.buttonStyle(.fwPrimary)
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
                                .fwText(.cardTitle)
                                .lineLimit(2)
                                .frame(height: 36, alignment: .topLeading)
                                Text("\(report.institution) · \(report.published)").fwText(.caption).foregroundStyle(FWColors.quiet).lineLimit(1)
                                DecisionCapture(symbol: "", origin: "研报索引",
                                    item: DecisionEvidence(kind: .gap, text: "\(report.title) · \(report.institution)", source: .report, key: report.id,
                                        origin: report.url, occurred: report.published, known: Date().ISO8601Format()),
                                    title: "保存书目信息")
                                HStack {
                                    Spacer()
                                    Button("引用") {
                                        let tag = "[[report:\(report.id)]]"
                                        if !draft.contains(tag) { draft += (draft.isEmpty ? "" : "\n") + "《\(report.title)》\(tag)" }
                                        dismiss()
                                    }
                                    .buttonStyle(.fwSecondary)
                                    .controlSize(.small)
                                    .disabled(draft.components(separatedBy: "[[report:").count > 8 && !draft.contains(report.id))
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 116, maxHeight: .infinity, alignment: .topLeading)
                            .fwInset()
                        }
                    }
                }
            }
            HStack { Button("上一页") { Task { await search(max(0, offset - 10)) } }.buttonStyle(.fwSecondary).disabled(offset == 0 || loading)
                Spacer(); Text("第 \(offset / 10 + 1) 页").fwText(.caption).foregroundStyle(FWColors.quiet); Spacer()
                Button("下一页") { Task { await search(offset + 10) } }.buttonStyle(.fwSecondary).disabled(offset + reports.count >= total || loading) }
        }.frame(minHeight: 540).fwDialog(width: 820).task { await search(0) }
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
                .buttonStyle(.fwPrimary)
            },
            bar: {
                HStack(spacing: FWSpacing.md) {
                    HStack(spacing: FWSpacing.sm) {
                        FWIcon("lucide-search", size: 14).foregroundStyle(FWColors.muted)
                        fwInput("搜索技能名称或 ID", text: $query)
                            .textFieldStyle(.plain)
                            .fwText(.body)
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
                                            Text(skill.title).fwText(.cardTitle).foregroundStyle(FWColors.ink)
                                            HStack(spacing: FWSpacing.xs) {
                                                Text(skill.id).fwText(.caption).foregroundStyle(FWColors.quiet)
                                                Badge(text: builtInIDs.contains(skill.id) ? "内置" : "自定义", tone: builtInIDs.contains(skill.id) ? FWColors.accentText : FWColors.warningText)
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
                    FWSection {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            if let selected {
                                SectionHeader(title: selected.title, subtitle: selected.id)
                                ScrollView {
                                    Text(selected.instructions)
                                        .fwText(.body)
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
                                        .buttonStyle(.fwSecondary)
                                        .disabled(busy)
                                    Button("在研究中提问") {
                                        model.assistantOpen = true
                                        model.messages.append(ChatMessage(role: .user, text: "/\(selected.id) 请按该技能复核当前自选股"))
                                        Task { await model.askResearch() }
                                    }
                                    .buttonStyle(.fwPrimary)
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
            FWDialogHeader(title: "导入 SKILL.md", subtitle: "支持 GitHub 文件链接、raw 地址，或直接粘贴技能文本。")
            TextEditor(text: $source).fwEditorBox(minHeight: 240).frame(height: 260)
            HStack { Spacer(); Button("取消") { importer = false }.buttonStyle(.fwSecondary); Button("导入") { Task { await importSkill() } }.buttonStyle(.fwPrimary).disabled(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy) }
        }.fwDialog()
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
    var report: Int?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: FWSpacing.md) {
                header("指标")
                header(conditions.first?.status == nil ? "依据日期" : "观察值", width: 92)
                header("阈值", width: 82)
                header("状态", width: 72)
                if report != nil { header("决策", width: 60) }
            }
            .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
            Divider()
            ForEach(conditions) { row in
                HStack(spacing: FWSpacing.md) {
                    cell(row.metric)
                    cell(row.actual?.double.map { $0.formatted() } ?? (row.status == nil ? row.basisDay ?? "—" : "—"), width: 92)
                    cell(row.threshold?.double.map { $0.formatted() } ?? "—", width: 82)
                    HStack {
                        switch row.status {
                        case "triggered": Badge(text: "已触发", tone: FWColors.connected)
                        case "follow": Text("未触发").foregroundStyle(FWColors.muted)
                        case nil: Text("待复核").foregroundStyle(FWColors.quiet)
                        default: Text("未核验").foregroundStyle(FWColors.warningText)
                        }
                        Spacer()
                    }
                    .frame(width: 72)
                    if let report {
                        DecisionCapture(symbol: row.symbol, origin: "简报 #\(report)", item: row.evidence(report: report), title: "引用")
                            .frame(width: 60).disabled(MarketSymbol.isIndex(row.symbol))
                    }
                }
                .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
                Divider().opacity(0.5)
            }
        }
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: FWRadius.control))
    }

    func header(_ title: String, width: CGFloat? = nil) -> some View {
        Text(title).fwText(.label).foregroundStyle(FWColors.muted)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }

    func cell(_ text: String, width: CGFloat? = nil) -> some View {
        Text(text).fwText(.body).fixedSize(horizontal:false,vertical:true).monospacedDigit()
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
                Text(selected?.kindLabel ?? "观测报告").fwText(.pageTitle)
                Spacer()
                if selected?.kind == "post" {
                    Badge(text: "盘后复盘", tone: FWColors.research)
                } else {
                    Badge(text: "盘前计划", tone: FWColors.research)
                }
            }
            Text("\(selected?.sessionDay ?? "交易日待确认") · 生成于 \(selected?.createdAt ?? "—")")
                .fwText(.caption).foregroundStyle(FWColors.quiet)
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
                result.append(("\(wallet.currency) 现金", Money.format(cash, currency: wallet.currency)))
            }
        }
        result.append(("模拟持仓", "\(detail.positions.count) 只"))
        return result
    }
}

private struct BriefModelView: View {
    let model: BriefModelDTO?

    var body: some View {
        if let model, model.status != "off" {
            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                Label(model.name ?? "模型解读", systemImage: "sparkles").fwText(.cardTitle)
                Text(model.text ?? (model.status == "no_data" ? "缺少可供解读的公开行情。" : "模型暂不可用。"))
                    .fwText(.body).textSelection(.enabled)
            }.fwInset()
        }
    }
}

private struct BriefComparisonView: View {
    let comparison: BriefComparisonDTO
    let report: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            SectionHeader(title: "盘前条件复核")
            if comparison.checks.isEmpty {
                Text(comparison.status == "missing_plan" ? "未匹配到当日开盘前的计划。" : "盘前计划没有可复核的条件。").fwText(.body)
            } else {
                ConditionsTableView(conditions: comparison.checks, report: report)
            }
        }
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
                Text(row.symbol).fwText(.cardTitle)
                Text(row.date ?? "—").fwText(.caption)
                if !row.aligned { Badge(text: "未核验", tone: FWColors.warningText) }
            }
            let price = row.close?.double.map { $0.formatted() } ?? "—"
            Text("收盘 \(price) · 涨跌 \(Money.percent(row.changePct?.double))").fwText(.body)
            if let low = row.rangeLow?.double, let high = row.rangeHigh?.double {
                Text("前 20 日区间 \(low.formatted()) – \(high.formatted()) · 量比 \(row.volumeRatio?.double.map { $0.formatted() } ?? "—")")
                    .fwText(.detail)
            }
        }.fwInset()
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
                    Text("\(wallet.currency) 模拟账本").fwText(.cardTitle)
                    MetricView(label: "总权益", value: wallet.equity?.int.map { Money.format($0, currency: wallet.currency) } ?? "—")
                    MetricView(label: "现金余额", value: wallet.cash?.int.map { Money.format($0, currency: wallet.currency) } ?? "—")
                }.fwInset()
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
                    Badge(text: risk.title, tone: FWColors.warningText)
                    Text(risk.detail).fwText(.body)
                    Spacer()
                }.fwInset()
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
                    header("币种")
                    header("数量", width: 80)
                    header("成本价", width: 90)
                    header("现价", width: 90)
                    header("盈亏%", width: 80)
                }
                .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.sm)
                Divider()
                ForEach(positions) { position in
                    HStack(spacing: FWSpacing.md) {
                        cell(position.symbol, width: 100)
                        cell(position.currency ?? "—")
                        cell("\(position.quantity?.int ?? 0)", width: 80)
                        cell(position.unitPrice(position.basis), width: 90)
                        cell(position.unitPrice(position.value), width: 90)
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
        Text(title).fwText(.label).foregroundStyle(FWColors.muted)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }

    func cell(_ text: String, width: CGFloat? = nil) -> some View {
        Text(text).fwText(.body).lineLimit(1)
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
                            Text(fill.symbol).fwText(.cardTitle)
                            Text("\(fill.date) · \(fill.side == "buy" ? "买入" : "卖出") \(fill.quantity?.int ?? 0) 股 · \(fill.price)")
                                .fwText(.detail).foregroundStyle(FWColors.quiet)
                        }
                        Spacer()
                        if let pnl = fill.realized?.int {
                            Text(Money.format(pnl, currency: fill.currency))
                                .fwText(.body).foregroundStyle(FWColors.change(Double(pnl)))
                        }
                    }.fwInset()
                }
            }
        })
    }
}
