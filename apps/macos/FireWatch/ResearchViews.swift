import SwiftUI
import AppKit

struct BriefsView: View {
    @ObservedObject var model: AppModel
    @State private var history: [JSONValue] = []
    @State private var report: JSONValue?
    @State private var schedule: JSONValue?
    @State private var sectors: [String] = []
    @State private var board = ""
    @State private var daily = true
    @State private var useModel = false
    @State private var planDay = ""
    @State private var scheduled = false
    @State private var pre = "08:30"
    @State private var post = "15:30"
    @State private var loading = true
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?

    var body: some View {
        FWPage(
            title: "计划与复盘",
            subtitle: "交易日快照 · 数据与模型分开标注",
            trailing: {
                Button { Task { await load() } } label: {
                    HStack(spacing: FWSpacing.xs) {
                        FWIcon("lucide-refresh-cw", size: 13)
                        Text(loading ? "刷新中…" : "刷新")
                    }
                }
                .buttonStyle(FWSecondaryButtonStyle())
                .disabled(loading)
            },
            content: {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                if let status { StatusMessage(text: status) }
                if loading && history.isEmpty { BriefsSkeletonView() }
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
                            if busy { ProgressView().controlSize(.small) }
                        }.disabled(busy)
                    }
                }
                if model.market == .CN {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            SectionHeader(title: "定时报告", subtitle: "下次盘前 \(schedule?["next_at"]?["pre"]?.stringValue ?? "—") · 盘后 \(schedule?["next_at"]?["post"]?.stringValue ?? "—")")
                            Toggle("按交易日自动生成", isOn: $scheduled)
                            HStack(alignment: .bottom, spacing: FWSpacing.lg) {
                                FWField("盘前时间") { TextField("08:30", text: $pre).textFieldStyle(GlassTextFieldStyle()) }.frame(width: 140)
                                FWField("盘后时间") { TextField("15:30", text: $post).textFieldStyle(GlassTextFieldStyle()) }.frame(width: 140)
                                Button("保存定时") { Task { await saveSchedule() } }.buttonStyle(FWSecondaryButtonStyle()).disabled(busy || (scheduled && !daily))
                            }
                            if scheduled && !daily { Text("开启定时报告需要启用日 K 线。").font(FWTypography.caption).foregroundStyle(FWColors.warningText) }
                        }
                    }
                }
                HStack(alignment: .top, spacing: FWSpacing.lg) {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "报告历史")
                            if history.isEmpty && !loading {
                                EmptyState(title: "还没有观测报告", detail: "先选择样本并生成盘前计划或盘后复盘。", systemImage: "calendar")
                            } else {
                                ForEach(Array(history.enumerated()), id: \.offset) { _, item in
                                    Button { Task { await open(item) } } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                                Text(RecordText.value(item["kind"], key: "kind")).font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink)
                                                Text("\(item["session_day"]?.stringValue ?? "交易日待确认") · \(item["origin"]?.stringValue == "scheduled" ? "定时" : "手动")")
                                                    .font(FWTypography.caption).foregroundStyle(FWColors.muted)
                                            }
                                            Spacer()
                                            Text(item["created_at"]?.stringValue ?? "").font(FWTypography.caption).foregroundStyle(FWColors.quiet)
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).padding(.vertical, FWSpacing.sm)
                                    Divider().overlay(FWColors.navLine)
                                }
                            }
                        }
                    }.frame(width: 300, alignment: .leading)
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.lg) {
                            if let report {
                                BriefReportHeader(report: report)
                                BriefModelView(report: report)
                                if let comparison = report["comparison"]?.objectValue {
                                    BriefComparisonView(comparison: comparison)
                                }
                                BriefObservationsView(report: report)
                                BriefPortfolioView(report: report)
                                BriefTradesView(report: report)
                                let conditions = report["conditions"]?.arrayValue ?? []
                                if !conditions.isEmpty {
                                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                        Text("次日观察条件").font(FWTypography.sectionTitle).foregroundStyle(FWColors.ink)
                                        ConditionsTableView(conditions: conditions)
                                    }
                                }
                                DisclosureGroup("报告完整字段") { RecordInspector(value: report) }.tint(.secondary)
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

    func load() async {
        loading = true; error = nil
        do {
            async let reports = model.api.request("/api/station/briefs?market=\(model.market.rawValue)", account: model.activeAccountID)
            async let catalog = model.api.request("/api/research-catalog")
            history = try await reports.arrayValue ?? []
            sectors = try await catalog["sectors"]?.objectValue?.keys.sorted() ?? []
            if model.market == .CN {
                schedule = try await model.api.request("/api/station/schedule", account: model.activeAccountID)
                scheduled = schedule?["enabled"]?.boolValue ?? false
                pre = schedule?["times"]?["pre"]?.stringValue ?? "08:30"
                post = schedule?["times"]?["post"]?.stringValue ?? "15:30"
                daily = schedule?["scope"]?["daily"]?.boolValue ?? true
            }
        } catch { self.error = error.fireWatchMessage }
        loading = false
    }

    func open(_ item: JSONValue) async {
        guard let id = item["id"]?.intValue else { report = item; return }
        error = nil
        do { report = try await model.api.request("/api/station/briefs/\(id)", account: model.activeAccountID) }
        catch { self.error = error.fireWatchMessage }
    }

    func generate(_ kind: String) async {
        busy = true; error = nil; status = nil
        var fields = ["kind": JSONValue.text(kind), "boards": .array(board.isEmpty ? sectors.map(JSONValue.text) : [.text(board)]),
                      "watch": .array(model.account.stocks.map { .text($0.symbol) }), "daily": .boolean(daily), "model": .boolean(useModel),
                      "market": .text(model.market.rawValue)]
        if !planDay.isEmpty { fields["plan_day"] = .text(planDay) }
        do {
            report = try await model.api.request("/api/station/briefs", method: "POST", body: .object(fields), account: model.activeAccountID, timeout: 120)
            status = "报告已保存到当前账户。"
            await load()
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }

    func saveSchedule() async {
        busy = true; error = nil; status = nil
        let body = JSONValue.object(["enabled": .boolean(scheduled), "pre": .text(pre), "post": .text(post),
            "boards": .array(board.isEmpty ? sectors.map(JSONValue.text) : [.text(board)]),
            "watch": .array(model.account.stocks.map { .text($0.symbol) }), "daily": .boolean(daily)])
        do {
            schedule = try await model.api.request("/api/station/schedule", method: "PUT", body: body, account: model.activeAccountID)
            status = "交易日定时已保存。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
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

private struct AssistantPortfolio: Identifiable, Equatable {
    let id: String
    let name: String
    let stocks: [WatchStock]
}

struct ResearchAssistantDrawer: View {
    @ObservedObject var model: AppModel
    let onClose: () -> Void
    @State private var draft = ""
    @State private var reportsOpen = false
    @State private var paramsOpen = false
    @State private var toolsOpen = false
    @State private var modelOpen = false
    @State private var fieldOpen: String?
    @State private var tab = "chat"
    @State private var wide = false
    @FocusState private var draftFocused: Bool

    @State private var scopeAccountID = ""
    @State private var scopeValue = "account"
    @AppStorage("fw-reasoning-effort") private var reasoningEffort = ""
    @State private var portfolios: [AssistantPortfolio] = []
    @State private var modelOptions: [FWDropdownOption<String>] = []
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

    private var scopeOptions: [FWDropdownOption<String>] {
        var items = [FWDropdownOption(value: "account", label: "自选池 · \(scopeAccount.name)")]
        items += scopeAccount.stocks.map { FWDropdownOption(value: "stock:\($0.symbol)", label: "个股 · \($0.name)") }
        items += portfolios.map { FWDropdownOption(value: "group:\($0.id)", label: "组合 · \($0.name)") }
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
            return "\(group.name)"
        }
        return resolvedSymbols.isEmpty ? "可输入股票" : "\(min(resolvedSymbols.count, 6)) 只标的 / 次"
    }

    private var editorHeight: CGFloat {
        let lines = draft.components(separatedBy: "\n").count
        return min(120, max(40, CGFloat(lines) * 22 + 18))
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

                Button { modelOpen.toggle() } label: {
                    HStack(spacing: 4) {
                        Text(selectedModelLabel)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(FWColors.muted)
                            .lineLimit(1)
                        FWIcon("lucide-chevron-down", size: 12)
                            .foregroundStyle(FWColors.quiet)
                    }
                    .padding(.horizontal, 4)
                    .frame(height: 28)
                    .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("切换研究模型")
                .disabled(modelSwitching)
                .frame(maxWidth: 210, alignment: .trailing)
                .popover(isPresented: $modelOpen, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        if modelOptions.isEmpty {
                            Text("未配置可用模型").font(.system(size: 12)).foregroundStyle(FWColors.muted).padding(10)
                        } else {
                            ForEach(modelOptions) { opt in
                                Button {
                                    modelOpen = false
                                    switchModel(opt.value)
                                } label: {
                                    HStack(spacing: 8) {
                                        Text(opt.label).font(.system(size: 12)).foregroundStyle(opt.value == selectedModelID ? FWColors.accentText : FWColors.ink).lineLimit(1)
                                        Spacer(minLength: 8)
                                        if opt.value == selectedModelID { FWIcon("lucide-check", size: 12).foregroundStyle(FWColors.accent) }
                                    }
                                    .padding(.horizontal, 10).frame(minWidth: 230, minHeight: 30, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(6)
                    .background(FWColors.panel)
                }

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

    private var selectedModelLabel: String {
        modelOptions.first(where: { $0.value == selectedModelID })?.label ?? "读取模型…"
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
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(FWColors.muted)
            Button {
                fieldOpen = fieldOpen == title ? nil : title
            } label: {
                HStack(spacing: 6) {
                    Text(currentLabel).font(.system(size: 12, weight: .medium)).foregroundStyle(FWColors.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    FWIcon("lucide-chevron-down", size: 12).foregroundStyle(FWColors.muted)
                }
                .padding(.horizontal, 8)
                .frame(height: 32)
                .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(fieldOpen == title ? FWColors.accent : FWColors.border, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
            }
            .buttonStyle(.plain)
            if fieldOpen == title {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(options) { opt in
                        Button {
                            onSelect(opt.value)
                            fieldOpen = nil
                        } label: {
                            HStack {
                                Text(opt.label).font(.system(size: 12)).foregroundStyle(opt.value == selected ? FWColors.accentText : FWColors.ink).lineLimit(1)
                                Spacer(minLength: 8)
                                if opt.value == selected { FWIcon("lucide-check", size: 12).foregroundStyle(FWColors.accent) }
                            }
                            .padding(.horizontal, 8).frame(minHeight: 28).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .frame(maxHeight: 180)
                .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.control))
                .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.border, lineWidth: 1))
            }
        }
    }

    private var currentAccountLabel: String {
        let acct = scopeAccount
        return acct.broker.isEmpty ? acct.name : "\(acct.name) · \(acct.broker)"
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
                            Text(item["title"]?.stringValue ?? item["symbol"]?.stringValue ?? item["kind"]?.stringValue ?? "研究证据")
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
        do {
            let result = try await model.api.request("/api/identity/portfolios", account: accountKey)
            guard scopeAccountID == accountKey else { return }
            portfolios = (result["portfolios"]?.arrayValue ?? []).compactMap { group in
                guard let id = group["id"]?.stringValue, let name = group["name"]?.stringValue else { return nil }
                let stocks = (group["stocks"]?.arrayValue ?? []).compactMap { row -> WatchStock? in
                    guard let symbol = row["symbol"]?.stringValue else { return nil }
                    return WatchStock(symbol: symbol, name: row["name"]?.stringValue ?? symbol, sector: row["sector"]?.stringValue ?? "")
                }
                return AssistantPortfolio(id: id, name: name, stocks: stocks)
            }
        } catch {
            portfolios = []
        }
        if !scopeOptions.contains(where: { $0.value == scopeValue }) {
            scopeValue = "account"
        }
    }

    private func loadModels() async {
        do {
            let data = try await model.api.request("/api/model-settings")
            let active = data["active"]?.stringValue ?? ""
            let providers = data["providers"]?.arrayValue ?? []
            let usable = providers.filter { row in
                let saved = row["saved_url"]?.stringValue ?? ""
                let modelID = row["model"]?.stringValue ?? ""
                let needsKey = row["requires_key"]?.boolValue ?? false
                let hasKey = row["has_key"]?.boolValue ?? false
                return !saved.isEmpty && !modelID.isEmpty && (!needsKey || hasKey)
            }
            modelOptions = usable.compactMap { row -> FWDropdownOption<String>? in
                guard let id = row["id"]?.stringValue else { return nil }
                let name = row["name"]?.stringValue ?? id
                let modelID = row["model"]?.stringValue ?? ""
                return FWDropdownOption(value: id, label: "\(name) · \(modelID)")
            }
            selectedModelID = modelOptions.contains(where: { $0.value == active }) ? active : (modelOptions.first?.value ?? "")
        } catch {
            modelOptions = []
        }
    }

    private func switchModel(_ provider: String) {
        guard !modelSwitching else { return }
        modelSwitching = true
        let encoded = provider.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? provider
        Task {
            defer { modelSwitching = false }
            do {
                _ = try await model.api.request("/api/model-settings/active/\(encoded)", method: "PUT")
                await loadModels()
            } catch {
                model.errorMessage = "模型切换失败，请检查连接后重试。"
            }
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
    @Binding var draft: String
    @Environment(\.dismiss) private var dismiss
    @State private var reports: [ResearchReport] = []
    @State private var institutions: [String] = []
    @State private var query = ""
    @State private var institution = ""
    @State private var offset = 0
    @State private var total = 0
    @State private var loading = false
    @State private var error: String?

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
        loading = true; error = nil
        let path = "/api/research-index?q=\(query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")&institution=\(institution.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")&limit=10&offset=\(start)"
        do {
            let value = try await model.api.request(path)
            reports = value["items"]?.arrayValue?.compactMap(ResearchReport.init(value:)) ?? []
            institutions = value["institutions"]?.arrayValue?.compactMap(\.stringValue) ?? []
            total = value["total"]?.intValue ?? reports.count; offset = start
        } catch { self.error = error.fireWatchMessage }
        loading = false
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
    @State private var skills: [Skill] = []
    @State private var catalog: [JSONValue] = []
    @State private var selected: Skill?
    @State private var importer = false
    @State private var source = ""
    @State private var query = ""
    @State private var filter: SkillFilter = .all
    @State private var loading = true
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?

    var builtInIDs: Set<String> { Set(catalog.compactMap { $0["id"]?.stringValue }) }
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
        loading = true; error = nil
        do {
            async let library = model.api.request("/api/agent/skills")
            async let research = model.api.request("/api/research-catalog")
            skills = try await library.arrayValue?.compactMap(Skill.init(value:)) ?? []
            catalog = try await research["skills"]?.arrayValue ?? []
            if let selected { self.selected = skills.first(where: { $0.id == selected.id }) }
        } catch { self.error = error.fireWatchMessage }
        loading = false
    }
    func open(_ skill: Skill) async {
        do { selected = Skill(value: try await model.api.request("/api/agent/skills/\(skill.id)")) ?? skill }
        catch { self.error = error.fireWatchMessage }
    }
    func toggle(_ skill: Skill, enabled: Bool) async {
        busy = true; error = nil
        do { _ = try await model.api.request("/api/agent/skills/\(skill.id)", method: "PUT", body: .object(["enabled": .boolean(enabled)])); status = enabled ? "技能已启用。" : "技能已停用。"; await load() }
        catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func remove(_ skill: Skill) async {
        busy = true
        do { _ = try await model.api.request("/api/agent/skills/\(skill.id)", method: "DELETE"); selected = nil; status = "技能已删除。"; await load() }
        catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func importSkill() async {
        busy = true; error = nil
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = text.hasPrefix("http") ? JSONValue.object(["url": .text(text)]) : .object(["text": .text(text)])
        do { _ = try await model.api.request("/api/agent/skills", method: "POST", body: body); source = ""; importer = false; status = "技能已导入，请核对说明后启用。"; await load() }
        catch { self.error = error.fireWatchMessage }
        busy = false
    }
}

struct ConditionsTableView: View {
    let conditions: [JSONValue]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: FWSpacing.md) {
                header("证券代码", width: 100)
                header("条件")
                header("观察价", width: 80)
                header("实际值", width: 80)
                header("状态", width: 100)
            }
            .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
            Divider()
            ForEach(Array(conditions.enumerated()), id: \.offset) { _, row in
                HStack(spacing: FWSpacing.md) {
                    cell(row["symbol"]?.stringValue ?? "—", width: 100)
                    cell(row["reason"]?.stringValue ?? "—")
                    cell(row["level"]?.displayText ?? "—", width: 80)
                    cell(row["actual"]?.displayText ?? "—", width: 80)
                    HStack {
                        if let status = row["status"]?.stringValue {
                            Badge(text: status, tone: tone(for: status))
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

    func tone(for status: String) -> Color {
        switch status {
        case "盘中触达", "量能达标": .green
        case "跟踪中", "等待当日报价", "延时快照": .orange
        case "数据不足", "非计划交易日": .red
        default: .secondary
        }
    }
}

// MARK: - Brief report structured views

private struct BriefReportHeader: View {
    let report: JSONValue

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            HStack {
                Text(reportTitle).font(FWTypography.pageTitle)
                Spacer()
                if report["origin"]?.stringValue == "scheduled" {
                    Badge(text: "定时生成", tone: .blue)
                } else {
                    Badge(text: "手动生成", tone: .secondary)
                }
            }
            Text("\(report["session_day"]?.stringValue ?? "交易日待确认") · 生成于 \(report["generated_at"]?.stringValue ?? "—")")
                .font(.callout).foregroundStyle(.secondary)
            let metrics = headerMetrics
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: FWSpacing.md)], spacing: FWSpacing.md) {
                ForEach(Array(metrics.enumerated()), id: \.offset) { _, item in
                    MetricView(label: item.label, value: item.value)
                }
            }
        }
    }

    var reportTitle: String {
        switch report["kind"]?.stringValue {
        case "pre": return "盘前观察计划"
        case "post": return "盘后复盘"
        default: return "观测报告"
        }
    }

    var headerMetrics: [(label: String, value: String)] {
        var result: [(String, String)] = []
        if let marketDates = report["market_dates"]?.objectValue {
            for (currency, value) in marketDates.sorted(by: { $0.key < $1.key }) {
                result.append(("\(currency) 收盘", value["date"]?.stringValue ?? "暂无数据"))
            }
        }
        let observations = report["observations"]?.arrayValue ?? []
        let watchCount = report["watch_count"]?.intValue ?? observations.filter { $0["watch"]?.boolValue == true }.count
        let aligned = observations.filter { $0["watch"]?.boolValue == true && $0["aligned"]?.boolValue == true }.count
        let holdingCount = report["holding_count"]?.intValue ?? (report["positions"]?.arrayValue?.count ?? 0)
        result.append(("自选行情覆盖", "\(aligned)/\(watchCount)"))
        result.append(("模拟持仓", "\(holdingCount) 只"))
        return result
    }
}

private struct BriefModelView: View {
    let report: JSONValue

    var body: some View {
        guard let model = report["model"]?.objectValue else { return AnyView(EmptyView()) }
        let status = model["status"]?.stringValue ?? "off"
        if status == "done", let text = model["text"]?.stringValue, !text.isEmpty {
            return AnyView(VStack(alignment: .leading, spacing: FWSpacing.sm) {
                Label("模型解读", systemImage: "sparkles").font(.headline)
                Text(text).font(.callout).textSelection(.enabled)
            }.glassInset())
        }
        if status != "off" && status != "done" {
            return AnyView(Text(modelStatusText(status)).font(.callout).foregroundStyle(.secondary))
        }
        return AnyView(EmptyView())
    }

    func modelStatusText(_ status: String) -> String {
        switch status {
        case "no_data": return "本次没有可供模型补充的公开行情。"
        case "unconfigured": return "当前没有可用的模型配置。本次报告使用本地计算。"
        case "unavailable": return "模型解读暂不可用。本次报告使用本地计算。"
        default: return "模型解读状态：\(status)"
        }
    }
}

private struct BriefComparisonView: View {
    let comparison: [String: JSONValue]

    var checks: [JSONValue] { comparison["checks"]?.arrayValue ?? [] }

    var body: some View {
        if comparison["status"]?.stringValue == "missing_plan" {
            AnyView(Text(comparison["session_day"]?.stringValue == nil ? "缺少可对照的市场收盘交易日。" : "该交易日没有可对照的开市前计划。")
                .font(.callout).foregroundStyle(.secondary))
        } else {
            let triggered = checks.filter { $0["status"]?.stringValue == "triggered" }.count
            let follow = checks.filter { $0["status"]?.stringValue == "follow" }.count
            let unverified = checks.filter { $0["status"]?.stringValue == "unverified" }.count
            AnyView(VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "对照盘前计划", subtitle: "盘前计划生成于 \(comparison["plan_time"]?.stringValue ?? "—")")
                HStack {
                    MetricView(label: "已触发", value: String(triggered))
                    MetricView(label: "待跟踪", value: String(follow))
                    MetricView(label: "未核实", value: String(unverified))
                }
                if !checks.isEmpty {
                    ConditionsTableView(conditions: checks)
                }
            })
        }
    }
}

private struct BriefObservationsView: View {
    let report: JSONValue

    var observations: [JSONValue] { report["observations"]?.arrayValue ?? [] }

    var body: some View {
        guard !observations.isEmpty else { return AnyView(EmptyView()) }
        return AnyView(VStack(alignment: .leading, spacing: FWSpacing.lg) {
            SectionHeader(title: report["kind"]?.stringValue == "pre" ? "下一交易时段观察项" : "收盘结论",
                          subtitle: "按交易市场的最新可得收盘日对齐 · 日线采用不复权价格")
            ForEach(Array(observations.enumerated()), id: \.offset) { _, row in
                observationCard(row)
            }
        })
    }

    func observationCard(_ row: JSONValue) -> some View {
        let symbol = row["symbol"]?.stringValue ?? "—"
        let groups = groups(for: row)
        let aligned = row["aligned"]?.boolValue ?? false
        let rangeLow = row["range_low"]?.doubleValue
        let rangeHigh = row["range_high"]?.doubleValue
        let close = row["close"]?.doubleValue
        let range = rangeLow != nil && rangeHigh != nil
        let crossed = range && close != nil && (close! > rangeHigh! || close! < rangeLow!)
        let direction = (close ?? 0) > (rangeHigh ?? 0) ? "上沿" : "下沿"
        return VStack(alignment: .leading, spacing: FWSpacing.sm) {
            HStack {
                VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                    Text(symbol).font(.headline)
                    Text(row["symbol"]?.stringValue ?? "").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                HStack(spacing: FWSpacing.xs) {
                    ForEach(groups, id: \.self) { Badge(text: $0) }
                }
            }
            if !aligned {
                Text(row["date"]?.stringValue == nil ? "暂无可用收盘数据，待核对。" : "收盘日期与市场报告日不同，等待可比行情。")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                HStack {
                    MetricView(label: "收盘价", value: row["close"]?.displayText ?? "—")
                    MetricView(label: "涨跌幅", value: RecordText.value(row["change_pct"], key: "change_pct"))
                    if let volumeRatio = row["volume_ratio"]?.doubleValue {
                        MetricView(label: "量能/20日中位数", value: String(format: "%.2f 倍", volumeRatio))
                    }
                }
                Text(analysis(row: row, crossed: crossed, direction: direction, range: range, rangeLow: rangeLow, rangeHigh: rangeHigh))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.glassInset()
    }

    func groups(for row: JSONValue) -> [String] {
        var result: [String] = []
        if row["held"]?.boolValue == true { result.append("持仓") }
        if row["watch"]?.boolValue == true { result.append("自选") }
        if let boards = row["boards"]?.arrayValue {
            for board in boards { if let name = board.stringValue { result.append(name) } }
        }
        return result
    }

    func analysis(row: JSONValue, crossed: Bool, direction: String, range: Bool, rangeLow: Double?, rangeHigh: Double?) -> String {
        let kind = row["kind"]?.stringValue ?? report["kind"]?.stringValue ?? "pre"
        let limits: String
        if let low = rangeLow, let high = rangeHigh {
            limits = "前 20 个交易日区间 \(String(format: "%.2f", low)) – \(String(format: "%.2f", high))"
        } else {
            limits = "前 20 日行情不足"
        }
        if kind == "pre" {
            return (crossed ? "复核收盘能否维持在区间\(direction)之外，并核对成交量。" : "观察价格接近区间边界时的收盘位置和量能。") + " \(limits)。"
        } else {
            return (crossed ? "收盘已越过区间\(direction)。" : (range ? "收盘位于此前区间内。" : "")) + " \(limits)。"
        }
    }
}

private struct BriefPortfolioView: View {
    let report: JSONValue

    var wallets: [JSONValue] { report["wallets"]?.arrayValue ?? [] }
    var risks: [JSONValue] { report["risks"]?.arrayValue ?? [] }
    var positions: [JSONValue] { report["positions"]?.arrayValue ?? [] }

    var body: some View {
        guard !wallets.isEmpty || !risks.isEmpty || !positions.isEmpty else { return AnyView(EmptyView()) }
        return AnyView(VStack(alignment: .leading, spacing: FWSpacing.lg) {
            SectionHeader(title: "模拟持仓与风险", subtitle: "金额按币种分列")
            if wallets.isEmpty {
                Text("生成这份报告时，账户尚未设置模拟资金。").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(Array(wallets.enumerated()), id: \.offset) { _, wallet in
                    walletCard(wallet)
                }
            }
            if !risks.isEmpty {
                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                    ForEach(Array(risks.enumerated()), id: \.offset) { _, risk in
                        riskRow(risk)
                    }
                }
            } else if !positions.isEmpty {
                Text("本次未触发集中度、成本浮亏和数据缺口观察规则。").font(.callout).foregroundStyle(.secondary)
            }
            if !positions.isEmpty {
                DisclosureGroup("逐股盈亏与仓重（\(positions.count)/\(report["holding_count"]?.intValue ?? positions.count)）") {
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        ForEach(Array(positions.enumerated()), id: \.offset) { _, position in
                            positionRow(position)
                        }
                    }.padding(.top, FWSpacing.md)
                }
            }
        })
    }

    func walletCard(_ wallet: JSONValue) -> some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            Text("\(wallet["currency"]?.stringValue ?? "—") 模拟账本").font(.headline)
            HStack {
                MetricView(label: "合计权益", value: RecordText.value(wallet["equity"], key: "equity", currency: wallet["currency"]?.stringValue))
                MetricView(label: "累计已实现", value: RecordText.value(wallet["realized"], key: "realized", currency: wallet["currency"]?.stringValue))
                MetricView(label: "浮动盈亏", value: RecordText.value(wallet["unrealized"], key: "unrealized", currency: wallet["currency"]?.stringValue))
                MetricView(label: "总盈亏", value: RecordText.value(wallet["total_return"], key: "total_return", currency: wallet["currency"]?.stringValue))
            }
            Text([wallet["date"]?.stringValue, "估值 \(wallet["priced"]?.intValue ?? 0)/\(wallet["positions"]?.intValue ?? 0)"].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }.glassInset()
    }

    func riskRow(_ risk: JSONValue) -> some View {
        HStack(spacing: FWSpacing.sm) {
            Badge(text: riskLabel(risk), tone: .orange)
            Text(riskMessage(risk)).font(.callout)
            Spacer()
        }.glassInset()
    }

    func positionRow(_ position: JSONValue) -> some View {
        VStack(alignment: .leading, spacing: FWSpacing.xs) {
            HStack {
                Text(position["symbol"]?.stringValue ?? "—").font(.headline)
                Spacer()
                Text("\(position["currency"]?.stringValue ?? "—")").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                MetricView(label: "持仓市值", value: RecordText.value(position["value"], key: "value", currency: position["currency"]?.stringValue))
                MetricView(label: "浮动盈亏", value: RecordText.value(position["unrealized"], key: "unrealized", currency: position["currency"]?.stringValue))
                MetricView(label: "成本回报", value: RecordText.value(position["return_pct"], key: "return_pct"))
                MetricView(label: "同币种仓重", value: position["weight_pct"]?.doubleValue.map { String(format: "%.2f%%", $0) } ?? "—")
            }
            Text("\(position["quantity"]?.intValue ?? 0) 股 · 成本 \(RecordText.value(position["basis"], key: "basis", currency: position["currency"]?.stringValue))")
                .font(.caption).foregroundStyle(.secondary)
        }.glassInset()
    }

    func riskLabel(_ risk: JSONValue) -> String {
        switch risk["code"]?.stringValue {
        case "coverage": return "估值不完整"
        case "daily_gap": return "行情缺口"
        case "concentration": return "集中度"
        case "drawdown": return "成本浮亏"
        default: return "风险"
        }
    }

    func riskMessage(_ risk: JSONValue) -> String {
        let code = risk["code"]?.stringValue ?? ""
        let currency = risk["currency"]?.stringValue ?? "—"
        let symbol = risk["symbol"]?.stringValue ?? ""
        let name = risk["name"]?.stringValue ?? symbol
        let missing = risk["missing"]?.intValue ?? 0
        let count = risk["count"]?.intValue ?? 0
        let pct = risk["pct"]?.doubleValue ?? 0
        switch code {
        case "coverage": return "\(currency) 缺少 \(missing)/\(count) 只持仓的同日收盘。该币种总权益与浮动盈亏暂缺。"
        case "daily_gap": return "\(currency) 有 \(missing)/\(count) 只已估值的持仓缺少可比上一日收盘。"
        case "concentration": return "\(name) 占 \(currency) 持仓市值 \(String(format: "%.2f", pct))%，达到 40% 集中度观察线。"
        case "drawdown": return "\(name) 较模拟成本浮亏 \(String(format: "%.2f", -pct))%，达到 8% 亏损观察线。"
        default: return risk["message"]?.stringValue ?? "风险项"
        }
    }
}

private struct BriefTradesView: View {
    let report: JSONValue

    var fills: [JSONValue] { report["fills"]?.arrayValue ?? [] }

    var body: some View {
        guard !fills.isEmpty else { return AnyView(EmptyView()) }
        return AnyView(VStack(alignment: .leading, spacing: FWSpacing.lg) {
            SectionHeader(title: "近期模拟成交")
            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                ForEach(Array(fills.enumerated()), id: \.offset) { _, fill in
                    HStack(spacing: FWSpacing.sm) {
                        VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                            Text(fill["symbol"]?.stringValue ?? "—").font(.headline)
                            Text("\(fill["filled_at"]?.stringValue ?? "") · \(fill["side"]?.stringValue == "buy" ? "买入" : "卖出") \(fill["quantity"]?.intValue ?? 0) 股 · \(fill["price"]?.displayText ?? "—") \(fill["currency"]?.stringValue ?? "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let realized = fill["realized"]?.intValue {
                            Text(RecordText.value(fill["realized"], key: "realized", currency: fill["currency"]?.stringValue))
                                .font(.callout).foregroundStyle(realized >= 0 ? .green : .red)
                        }
                    }.glassInset()
                }
            }
        })
    }
}
