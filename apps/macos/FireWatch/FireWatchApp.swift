import SwiftUI
import AppKit

@main
enum FireWatchEntry {
    @MainActor
    static func main() async throws {
        guard CommandLine.arguments.dropFirst().first == "--verify-workspace" else { return FireWatchApp.main() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID().uuidString.lowercased()
        let model = AppModel(clientID: id)
        await model.openWorkspace(at: directory)
        defer { model.closeWorkspace() }
        guard model.localWorkspaceReady, model.errorMessage == nil else { throw APIError.invalidResponse }
        let path = "/api/research/portfolio-backtests"
        let library = try await model.api.request(path + "/definitions", account: "default")
        guard library["templates"]?.objectValue?.count == 4 else { throw APIError.invalidResponse }
        try await model.paperStore.submitFund(amountCents: 12345, currency: "CNY", account: "default")
        let original = try await model.api.request("/api/paper", account: "default")
        let plan = DecisionPlan(symbol:"sh600017",thesis:"核对样本现金流",reason:"等待披露",counter:"资料不完整",
                                evidence:[.init(text:"离线测试")],due:"2099-12-31")
        let ref = try await model.decisionStore.submit(.save(id:UUID().uuidString.lowercased(),edit:0,base:0,plan:plan,publish:true))
        let second = APIClient(clientID: id)
        try WorkspaceDatabase.prepare(in: directory)
        await second.useWorkspace(NativeWorkspace(database: directory.appendingPathComponent("tracking.sqlite3")))
        let review = DecisionRequest(operation:.review(ref,.init(discipline:.none,result:"继续观察")))
        _ = try await second.request("/api/decisions",method:"POST",body:.encoding(review),account:"default")
        await model.decisionStore.load()
        guard let record = model.decisionStore.files.first, record.ref == ref, record.current?.document.action == .watch,
              record.latestReview(1)?.result == "继续观察", record.links.isEmpty else { throw APIError.invalidResponse }
        let saved = try await second.request("/api/paper", account: "default")
        guard saved == original, saved["wallets"]?.arrayValue?.first?["cash"] == .number(12345) else {
            throw APIError.invalidResponse
        }
        let workspace = NativeWorkspace(database: directory.appendingPathComponent("tracking.sqlite3"))
        let offline = NativeFeed(workspace: workspace) { _ in throw APIError.offline }
        await model.api.useWorkspace(workspace, feed: offline)
        model.messages = [ChatMessage(role: .user, text: "/突破 600017")]
        await model.askResearch()
        guard !model.researchBusy, model.researchError == nil, model.messages.last?.role == .assistant,
              model.messages.last?.text.contains("日线样本不足") == true,
              model.researchEvidence.contains(where: { $0["status"] == .text("unavailable") }) else {
            throw APIError.invalidResponse
        }
        model.messages = [ChatMessage(role: .user, text: "分析 600017")]
        await model.askResearch()
        guard !model.researchBusy, model.researchError != nil, model.messages.count == 1 else { throw APIError.invalidResponse }
        let registration: JSONValue = .object(["username": .text(UUID().uuidString), "password": .text(UUID().uuidString), "broker": .text("本机")])
        _ = try await second.request("/api/identity/register", method: "POST", body: registration)
        let session = try await second.request("/api/identity/session")
        guard let owner = session["user"]?["id"]?.stringValue,
              let account = session["accounts"]?.arrayValue?.first?["id"]?.stringValue else { throw APIError.invalidResponse }
        await second.updateClientID("user:" + owner)
        let personal: [DecisionFile] = try await second.requestCodable("/api/decisions",account:account)
        guard personal.isEmpty else { throw APIError.invalidResponse }
        let csv = Data("request_id,kind,currency,amount\nr1,deposit,CNY,100.01".utf8)
        let file = try StatementFile(csv, csv: true)
        for _ in 0..<2 {
            let value = try await second.request("/api/ledger/" + account + "/import", method: "POST", body: file.body, account: account)
            guard value["snapshot"]?["totals"]?["CNY"]?["cash"] == .number(10001) else { throw APIError.invalidResponse }
        }
        let overview: EvolutionOverviewDTO = try await second.requestCodable("/api/evolution/overview", account: account)
        guard overview.roles.count == 5 else { throw APIError.invalidResponse }
        let report: BriefCreateDTO = try await second.requestCodable("/api/station/briefs", method: "POST",
            body: .object(["market": .text("CN"), "kind": .text("post"), "daily": .bool(false)]), account: account)
        let detail: BriefDetailDTO = try await second.requestCodable("/api/station/briefs/\(report.id)", account: account)
        guard detail.comparison?.status == "missing_plan" else { throw APIError.invalidResponse }
        print("Native workspace verified: isolated startup, strategy catalog, paper balance, offline decision, review after reopen, research, missing provider, identity, ledger replay, roles and post-market brief")
    }
}

struct FireWatchApp: App {
    @StateObject private var model = AppModel()
    @AppStorage("fw-theme") private var themeMode = "system"

    var body: some Scene {
        WindowGroup("吹哨人 · FireWatch") {
            RootView(model: model)
                .preferredColorScheme(FWTheme.colorScheme(themeMode))
                .frame(minWidth: 1080, minHeight: 720)
                .task {
                    await model.bootstrapWorkspace()
                    if model.localWorkspaceReady { await model.start() }
                    else { model.loading = false }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.closeWorkspace()
                }
                .fwText(.body)
                .foregroundStyle(FWColors.ink)
                .toggleStyle(FWSwitchStyle())
                .tint(FWColors.accent)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于吹哨人") {
                    if let version = Bundle.main.object(forInfoDictionaryKey: "FireWatchDisplayVersion") as? String {
                        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: version, .version: ""])
                    } else {
                        NSApp.orderFrontStandardAboutPanel(nil)
                    }
                }
            }
        }
    }
}

struct RootView: View {
    @SceneStorage("native-section") private var lastPage = WorkspaceSection.today.rawValue
    @ObservedObject var model: AppModel
    @AppStorage("native-sidebar-compact") private var sidebarCompact = false
    @State private var assistantDraft = ResearchDraft()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("fw-theme") private var themeMode = "system"

    var body: some View {
        Group {
            switch model.authMode {
            case .loading:
                if let message = model.errorMessage, !model.localWorkspaceReady {
                    ErrorBanner(text: message).padding()
                } else {
                    StartupSkeleton()
                }
            case .login:
                LoginView(model: model)
            case .ready:
                mainSplit
                    .id(model.decisionStore.session)
                    .environmentObject(model)
                    .environmentObject(model.marketStore)
                    .environmentObject(model.paperStore)
                    .environmentObject(model.backtestStore)
                    .environmentObject(model.trackingStore)
                    .environmentObject(model.researchDataStore)
                    .environmentObject(model.settingsStore)
                    .environmentObject(model.evolutionStore)
                    .environmentObject(model.decisionStore)
                    .task(id: model.decisionStore.session) { await model.decisionStore.watch() }
            }
        }
        .background(FWColors.canvas)
        .onAppear {
            FWTheme.applyAppKitAppearance(themeMode)
            if model.selected == .today { model.selected = WorkspaceSection(rawValue: lastPage) ?? .today }
        }
        .onChange(of: model.userID) { assistantDraft = ResearchDraft() }
        .onChange(of: model.activeAccountID) { assistantDraft = ResearchDraft(accountID: model.activeAccountID) }
        .onChange(of: themeMode) { _, next in FWTheme.applyAppKitAppearance(next) }
    }

    private var mainSplit: some View {
        HStack(spacing: 0) {
            sidebar
            detail
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(model.assistantOpen)
        .accessibilityHidden(model.assistantOpen)
        .overlay(alignment: .trailing) {
            ZStack(alignment: .trailing) {
                if model.assistantOpen {
                    FWColors.scrim.opacity(0.7)
                        .ignoresSafeArea(.container, edges: .top)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: closeAssistant)
                        .transition(.opacity)
                    ResearchAssistantDrawer(model: model, draft: $assistantDraft, onClose: closeAssistant)
                        .transition(reduceMotion ? .identity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .allowsHitTesting(model.assistantOpen)
        }
        .onChange(of: model.selected) { _, next in
            lastPage = next.rawValue
            model.detailSymbol = nil
            model.assetRoute = nil
        }
        .onChange(of: model.detailSymbol) { _, next in
            if next != nil { model.assetRoute = nil }
        }
        .onChange(of: model.assetRoute) { _, next in
            if next != nil { model.detailSymbol = nil }
        }
    }

    private func closeAssistant() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { model.assistantOpen = false }
    }

    private var sidebar: some View {
        AppSidebar(model: model, sidebarCompact: $sidebarCompact)
    }

    private var detail: some View {
        VStack(spacing: FWSpacing.lg) {
            if let error = model.errorMessage {
                ErrorBanner(text: error) { Task { await model.refreshSession() } }
            }
            if model.loading {
                LoadingBlock(rows: 6)
            } else {
                contentView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, FWSpacing.xxl)
        .padding(.top, FWSpacing.md)
        .padding(.bottom, FWSpacing.lg)
        .background(FWColors.canvas)
    }

    @ViewBuilder
    private var contentView: some View {
        if let route = model.assetRoute {
            MultiAssetDetailView(model: model, route: route)
        } else if let symbol = model.detailSymbol {
            StockDetailView(model: model, symbol: symbol, onClose: { model.detailSymbol = nil })
        } else {
            if model.selected.tabs.count > 1 {
                FWSegmentedControl(options: model.selected.tabs.map { .init(value: $0, label: $0.title) }, selection: $model.selected)
                    .frame(maxWidth: 440, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            switch model.selected {
            case .today: DecisionToday()
            case .reviews: DecisionReviewWorkspace()
            case .statements:
                FWPage(title: "券商台账", subtitle: "成交与资金按对账单单独核算") {
                    if model.userID != nil {
                        StatementView(account: model.activeAccountID, label: model.account.shortLabel, api: model.api)
                    } else {
                        EmptyState(title: "登录后可导入券商流水", detail: "本机访客仍可使用模拟盘与决策复盘。")
                    }
                }
            case .decisions: DecisionWorkspace()
            case .overview: MarketOverviewView(model: model)
            case .stocks: StockPoolView(model: model)
            case .briefs: BriefsView(model: model)
            case .research: DecisionResearchIndex()
            case .mind: MindMapView(model: model)
            case .skills: SkillsView(model: model)
            case .paper: PaperView(model: model)
            case .portfolio: BacktestView(model: model).id(model.activeAccountID)
            case .allocation: PortfolioOptimizationView(model: model)
            case .evolution: EvolutionView(model: model)
            case .tracking: TrackingView(model: model)
            case .dataSources: DataSourcesView(model: model)
            case .settings: SettingsView(model: model, initialSection: model.settingsInitialTab).id(model.settingsInitialTab)
            }
        }
    }
}


private struct AppSidebar: View {
    @ObservedObject var model: AppModel
    @Binding var sidebarCompact: Bool
    @State private var shortWindow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedSection: WorkspaceSection?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brandHeader
            ScrollView {
                VStack(alignment: .leading, spacing: shortWindow ? FWSpacing.sm : FWSpacing.lg) {
                    VStack(alignment: .leading, spacing: shortWindow ? 0 : 2) {
                        ForEach(WorkspaceSection.groups.compactMap(\.first).filter { $0 != .settings }) { section in
                            navigation(section)
                        }
                    }
                    navigation(.research, assistant: true)
                }
                .padding(.vertical, shortWindow ? FWSpacing.xs : FWSpacing.md)
            }
            .scrollIndicators(.hidden)
            footer
        }
        .padding(.horizontal, sidebarCompact ? FWSpacing.sm : FWSpacing.md)
        .padding(.bottom, FWSpacing.md)
        .frame(width: sidebarCompact ? 64 : FWLayout.sidebarWidth)
        .background(FWColors.navSurface)
        .onChange(of: model.assistantOpen) { _, open in
            if !open { focusedSection = .research }
        }
        .onGeometryChange(for: Bool.self) { $0.size.height < 808 } action: { shortWindow = $0 }
        .overlay(alignment: .trailing) { Rectangle().fill(FWColors.navLine).frame(width: 1) }
    }

    private var brandHeader: some View {
        HStack(spacing: FWSpacing.sm) {
            if !sidebarCompact {
                Image("BrandLogo", bundle: .fireWatch).resizable().frame(width: 28, height: 28)
                Text("FireWatch").fwText(.sectionTitle)
                Spacer(minLength: 0)
            }
            iconButton("lucide-panel-left", sidebarCompact ? "展开侧栏" : "收起侧栏") {
                sidebarCompact.toggle()
            }
        }
        .padding(.leading, sidebarCompact ? 0 : FWSpacing.sm)
        .frame(maxWidth: .infinity)
        .frame(height: shortWindow ? 44 : 52)
    }

    private func navigation(_ section: WorkspaceSection, assistant: Bool = false) -> some View {
        let title = assistant ? "研究助手" : section.sidebarTitle
        let selected = assistant ? model.assistantOpen : model.selected.tabs.first == section
        return Button {
            if assistant {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { model.assistantOpen = true }
            } else {
                if section == .settings { model.settingsInitialTab = "model" }
                model.assetRoute = nil
                model.detailSymbol = nil
                model.selected = section
            }
        } label: {
            HStack(spacing: FWSpacing.sm) {
                FWIcon(assistant ? "lucide-messages-square" : section.lucideIcon, size: 16)
                    .foregroundStyle(selected ? FWColors.accentText : FWColors.navMuted)
                if !sidebarCompact {
                    Text(title)
                        .fwText(selected ? .cardTitle : .body)
                        .foregroundStyle(selected ? FWColors.ink : FWColors.muted)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, sidebarCompact ? 0 : FWSpacing.md)
            .frame(maxWidth: .infinity, minHeight: FWLayout.navItemHeight)
            .background(selected ? FWColors.navSelected : .clear, in: RoundedRectangle(cornerRadius: FWRadius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .focused($focusedSection, equals: section)
        .accessibilityIdentifier(assistant ? "sidebar-assistant" : "sidebar-\(section.rawValue)")
    }

    private var footer: some View {
        let layout = sidebarCompact ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        return VStack(spacing: FWSpacing.sm) {
            identity
            layout {
                FWDropdown(
                    selection: Binding(get: { model.activeAccountID }, set: { model.changeAccount($0) }),
                    options: model.accounts.map { FWDropdownOption(value: $0.id, label: $0.shortLabel) },
                    arrowEdge: .top,
                    compact: sidebarCompact,
                    fillWidth: !sidebarCompact,
                    compactIcon: "lucide-wallet",
                    allowsHover: false
                )
                .accessibilityLabel("当前账户")
                .help("当前账户：\(model.account.name)")
                if !sidebarCompact { iconButton("lucide-ellipsis", "管理账户", action: openAccountSettings) }
            }
            layout {
                navigation(.settings)
                FWThemePicker(compact: sidebarCompact)
            }
        }
        .padding(.top, FWSpacing.md)
        .overlay(alignment: .top) { Rectangle().fill(FWColors.navLine).frame(height: 1) }
    }

    private var identity: some View {
        let user = model.userID == nil ? "本机工作区" : model.userName
        let ready = model.localWorkspaceReady
        let status = ready ? "本机存储就绪" : "本机存储未就绪"
        return Button(action: openAccountSettings) {
            HStack(spacing: FWSpacing.sm) {
                FWIcon("lucide-circle-user-round", size: 18)
                    .foregroundStyle(FWColors.muted)
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(ready ? FWColors.connected : FWColors.warning)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(FWColors.navSurface, lineWidth: 1))
                    }
                if !sidebarCompact {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(user).fwText(.cardTitle)
                        Text(status).fwText(.detail).foregroundStyle(FWColors.quiet)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, sidebarCompact ? 0 : FWSpacing.sm)
            .frame(maxWidth: .infinity, minHeight: FWLayout.navItemHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(user) · \(status) · 账户与登录")
        .accessibilityLabel("\(user)，\(status)，账户与登录")
    }

    private func iconButton(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            FWIcon(icon, size: 16)
                .foregroundStyle(FWColors.muted)
                .frame(width: 28, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private func openAccountSettings() {
        model.settingsInitialTab = "account"
        model.detailSymbol = nil
        model.assetRoute = nil
        model.selected = .settings
    }
}

struct FWThemePicker: View {
    var compact = false
    @AppStorage("fw-theme") private var themeMode = "system"

    var body: some View {
        let layout = compact ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            ForEach(["light", "dark", "system"], id: \.self) { mode in
                let selected = FWTheme.normalize(themeMode) == mode
                Button { themeMode = mode } label: {
                    FWIcon(mode == "light" ? "lucide-sun" : (mode == "dark" ? "lucide-moon" : "lucide-monitor"), size: 14)
                        .foregroundStyle(selected ? FWColors.ink : FWColors.quiet)
                        .frame(width: 26, height: 26)
                        .background(selected ? FWColors.selectedTab : .clear, in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? FWColors.border : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(FWTheme.label(mode))
                .accessibilityLabel(FWTheme.label(mode))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
    }
}
