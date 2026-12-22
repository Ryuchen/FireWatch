import SwiftUI
import AppKit

@main
struct FireWatchApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("吹哨人 · FireWatch") {
            RootView(model: model)
                .frame(minWidth: 1080, minHeight: 720)
                .task { await model.bootstrapBackend(); await model.start() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.stopBackend()
                }
                .tint(FWColors.accent)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1440, height: 900)
    }
}

private struct SidebarGroup {
    let title: String
    let items: [WorkspaceSection]
}

private let sidebarGroups = [
    SidebarGroup(title: "行情", items: [.overview, .stocks]),
    SidebarGroup(title: "研究", items: [.briefs, .research, .mind, .skills]),
    SidebarGroup(title: "模拟与回测", items: [.paper, .portfolio, .allocation, .tracking, .dataSources]),
]

struct RootView: View {
    @ObservedObject var model: AppModel
    @State private var commandPalette = false
    @State private var commandStock: String?

    var body: some View {
        Group {
            switch model.authMode {
            case .loading:
                StartupSkeleton()
            case .login:
                LoginView(model: model)
            case .ready:
                mainSplit
            }
        }
        .background(FWColors.canvas)
    }

    private var mainSplit: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $commandPalette) {
            CommandPaletteView(model: model, isPresented: $commandPalette,
                openStock: { symbol in commandStock = symbol },
                switchSection: { section in model.selected = section })
            .frame(width: 680, height: 480)
        }
        .sheet(isPresented: Binding(get: { commandStock != nil }, set: { if !$0 { commandStock = nil } })) {
            if let symbol = commandStock {
                StockDetailView(model: model, symbol: symbol)
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: FWSpacing.md) {
                FWIcon("lucide-radio-tower", size: 24)
                    .foregroundStyle(FWColors.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("吹哨人").font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink)
                    Text("FIREWATCH").font(.system(size: 10, weight: .medium)).tracking(1.2).foregroundStyle(FWColors.quiet)
                }
            }
            .padding(.horizontal, FWSpacing.lg)
            .padding(.vertical, FWSpacing.xl)

            ScrollView {
                VStack(alignment: .leading, spacing: FWSpacing.lg) {
                    ForEach(sidebarGroups, id: \.title) { group in
                        VStack(alignment: .leading, spacing: FWSpacing.xs) {
                            Text(group.title)
                                .font(FWTypography.captionMedium)
                                .foregroundStyle(FWColors.quiet)
                                .padding(.horizontal, FWSpacing.md)
                            ForEach(group.items) { section in
                                navButton(section)
                            }
                        }
                    }
                }
                .padding(.horizontal, FWSpacing.sm)
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: FWSpacing.md) {
                navButton(.settings)
                Divider().padding(.horizontal, FWSpacing.sm)
                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                    HStack {
                        Text(model.userID != nil ? model.userName : "本机工作区")
                            .font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink)
                        Spacer()
                    }
                    Button(model.userID != nil ? "退出登录" : "登录账户") {
                        Task {
                            if model.userID != nil {
                                await model.signOut()
                            } else {
                                model.requestLogin()
                            }
                        }
                    }
                    .buttonStyle(FWSecondaryButtonStyle())
                    .controlSize(.small)
                }
                .padding(.horizontal, FWSpacing.md)
                VStack(alignment: .leading, spacing: FWSpacing.xs) {
                    Text("当前账户").font(FWTypography.captionMedium).foregroundStyle(FWColors.quiet)
                    FWDropdown(
                        selection: Binding(
                            get: { model.activeAccountID },
                            set: { model.changeAccount($0) }
                        ),
                        options: model.accounts.map { FWDropdownOption(value: $0.id, label: $0.name) },
                        minWidth: 150,
                        arrowEdge: .top
                    )
                    HStack(spacing: FWSpacing.sm) {
                        Circle().fill(model.connected ? FWColors.connected : FWColors.warning)
                            .frame(width: 7, height: 7)
                        Text(model.connected ? "后端已连接" : "后端未连接")
                            .font(FWTypography.caption).foregroundStyle(FWColors.muted)
                    }
                }
                .padding(.horizontal, FWSpacing.md)
            }
            .padding(FWSpacing.md)
        }
        .background(FWColors.navSurface)
        .navigationSplitViewColumnWidth(FWLayout.sidebarWidth)
    }

    private func navButton(_ section: WorkspaceSection) -> some View {
        let selected = model.selected == section
        return Button {
            model.selected = section
        } label: {
            HStack(spacing: FWSpacing.md) {
                FWIcon(section.lucideIcon, size: 16)
                Text(section.title)
            }
            .font(FWTypography.body)
            .foregroundStyle(selected ? FWColors.accent : FWColors.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, FWSpacing.md)
            .padding(.vertical, 9)
            .background(selected ? FWColors.navSelected : Color.clear,
                        in: RoundedRectangle(cornerRadius: FWRadius.control))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(section.title)
        .accessibilityIdentifier("sidebar-\(section.rawValue)")
    }

    private var detail: some View {
        VStack(spacing: FWSpacing.lg) {
            topBar
            if let error = model.errorMessage {
                ErrorBanner(text: error) { Task { await model.refreshSession() } }
            }
            if model.loading {
                StartupSkeleton()
            } else {
                contentView
            }
        }
        .padding(FWSpacing.xl)
        .background(FWColors.canvas)
    }

    private var topBar: some View {
        HStack(spacing: FWSpacing.md) {
            FWSegmentedControl(
                options: Market.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                selection: Binding(get: { model.market }, set: { model.changeMarket($0) })
            )
            .frame(maxWidth: FWLayout.marketPickerWidth)
            Spacer()
            Button { commandPalette = true } label: {
                HStack(spacing: FWSpacing.xs) {
                    FWIcon("lucide-search", size: 13)
                    Text("搜索")
                }
            }
            .buttonStyle(FWSecondaryButtonStyle())
            .keyboardShortcut("k", modifiers: .command)
            Button { model.selected = .research } label: {
                HStack(spacing: FWSpacing.xs) {
                    FWIcon("lucide-message-circle", size: 13)
                    Text("研究助手")
                }
            }
            .buttonStyle(FWSecondaryButtonStyle())
        }
    }

    @ViewBuilder
    private var contentView: some View {
        switch model.selected {
        case .overview: MarketOverviewView(model: model)
        case .stocks: StockPoolView(model: model)
        case .briefs: BriefsView(model: model)
        case .research: ResearchView(model: model)
        case .mind: MindMapView(model: model)
        case .skills: SkillsView(model: model)
        case .paper: PaperView(model: model)
        case .portfolio: BacktestView(model: model)
        case .allocation: PortfolioOptimizationView(model: model)
        case .tracking: TrackingView(model: model)
        case .dataSources: DataSourcesView(model: model)
        case .settings: SettingsView(model: model)
        }
    }
}
