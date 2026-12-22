import SwiftUI
import AppKit

@main
struct FireWatchApp: App {
    @StateObject private var model = AppModel()
    @AppStorage("fw-theme") private var themeMode = "system"

    var body: some Scene {
        WindowGroup("吹哨人 · FireWatch") {
            RootView(model: model)
                .preferredColorScheme(FWTheme.colorScheme(themeMode))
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
    SidebarGroup(title: "研究", items: [.briefs, .mind, .skills]),
    SidebarGroup(title: "模拟与回测", items: [.paper, .portfolio, .allocation, .tracking, .dataSources]),
]

struct RootView: View {
    @ObservedObject var model: AppModel
    @AppStorage("native-sidebar-compact") private var sidebarCompact = false
    @AppStorage("fw-theme") private var themeMode = "system"

    private let expandedWidth: CGFloat = 212
    private let compactWidth: CGFloat = 64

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
        .onAppear { FWTheme.applyAppKitAppearance(themeMode) }
        .onChange(of: themeMode) { _, next in FWTheme.applyAppKitAppearance(next) }
    }

    private var mainSplit: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(FWColors.navLine)
                .frame(width: 1)
            detail
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            if !model.assistantOpen { assistantFAB }
        }
        .overlay(alignment: .trailing) {
            ZStack(alignment: .trailing) {
                if model.assistantOpen {
                    Color.black.opacity(0.12)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: closeAssistant)
                        .transition(.opacity)
                    ResearchAssistantDrawer(model: model, onClose: closeAssistant)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .allowsHitTesting(model.assistantOpen)
        }
        .onChange(of: model.selected) { _, _ in model.detailSymbol = nil }
    }

    private var assistantFAB: some View {
        Button {
            withAnimation(.easeOut(duration: 0.24)) { model.assistantOpen = true }
        } label: {
            HStack(spacing: FWSpacing.sm) {
                FWIcon("lucide-message-circle", size: 16)
                Text("研究助手").font(FWTypography.bodySemibold)
            }
            .foregroundStyle(FWColors.accentInk)
            .padding(.horizontal, FWSpacing.lg)
            .padding(.vertical, FWSpacing.md)
            .background(FWColors.accent, in: Capsule())
            .shadow(color: Color.black.opacity(0.14), radius: 12, x: 0, y: 4)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.trailing, FWSpacing.xxl)
        .padding(.bottom, FWSpacing.xxl)
        .help("打开研究助手")
        .accessibilityLabel("研究助手")
    }

    private func closeAssistant() {
        withAnimation(.easeOut(duration: 0.2)) { model.assistantOpen = false }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            brandHeader
            scrollableNav
            bottomSection
        }
        .frame(width: sidebarCompact ? compactWidth : expandedWidth)
        .background(FWColors.navSurface)
        .animation(.easeInOut(duration: 0.2), value: sidebarCompact)
    }

    private var brandHeader: some View {
        Group {
            if sidebarCompact {
                VStack(spacing: FWSpacing.sm) {
                    Image("BrandLogo").resizable().renderingMode(.original).aspectRatio(contentMode: .fit).frame(width: 32, height: 32)
                    Button { sidebarCompact = false } label: {
                        FWIcon("lucide-chevrons-right", size: 13)
                            .foregroundStyle(FWColors.muted)
                            .frame(width: 28, height: 24)
                            .background(FWColors.navRaised, in: RoundedRectangle(cornerRadius: FWRadius.control))
                            .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
                    }
                    .buttonStyle(.plain)
                    .help("展开侧边栏")
                }
            } else {
                HStack(spacing: FWSpacing.md) {
                    Image("BrandLogo").resizable().renderingMode(.original).aspectRatio(contentMode: .fit).frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                        Text("吹哨人").font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink)
                        Text("FIREWATCHER").font(.system(size: 9, weight: .medium)).tracking(1.2).foregroundStyle(FWColors.quiet)
                    }
                    Spacer(minLength: 0)
                    Button { sidebarCompact = true } label: {
                        FWIcon("lucide-chevrons-left", size: 14)
                            .foregroundStyle(FWColors.muted)
                            .frame(width: 28, height: 28)
                            .background(FWColors.navRaised, in: RoundedRectangle(cornerRadius: FWRadius.control))
                            .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
                    }
                    .buttonStyle(.plain)
                    .help("收起侧边栏")
                }
            }
        }
        .padding(.horizontal, sidebarCompact ? 0 : FWSpacing.md)
        .padding(.vertical, sidebarCompact ? FWSpacing.md : 0)
        .frame(height: sidebarCompact ? 86 : 64)
        .frame(maxWidth: .infinity, alignment: sidebarCompact ? .center : .leading)
    }

    private var scrollableNav: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: sidebarCompact ? FWSpacing.lg : FWSpacing.xl) {
                ForEach(Array(sidebarGroups.enumerated()), id: \.element.title) { index, group in
                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                        if sidebarCompact {
                            if index > 0 {
                                Rectangle()
                                    .fill(FWColors.navLine)
                                    .frame(width: 28, height: 1)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.bottom, FWSpacing.xs)
                            }
                        } else {
                            Text(group.title)
                                .font(FWTypography.captionMedium)
                                .foregroundStyle(FWColors.quiet)
                                .padding(.horizontal, FWSpacing.md)
                                .padding(.bottom, FWSpacing.xs)
                        }
                        ForEach(group.items) { section in
                            navButton(section)
                        }
                    }
                }
            }
            .padding(.horizontal, sidebarCompact ? FWSpacing.sm : FWSpacing.sm)
            .padding(.top, FWSpacing.sm)
            .padding(.bottom, FWSpacing.lg)
        }
    }

    private var bottomSection: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            if sidebarCompact {
                VStack(spacing: FWSpacing.sm) { navButton(.settings); themeToggleButton }
            } else {
                HStack(spacing: FWSpacing.sm) { navButton(.settings); themeToggleButton }
            }
            Rectangle()
                .fill(FWColors.navLine)
                .frame(height: 1)
            if sidebarCompact {
                VStack(spacing: FWSpacing.md) {
                    userAvatarAction
                    FWDropdown(
                        selection: Binding(
                            get: { model.activeAccountID },
                            set: { model.changeAccount($0) }
                        ),
                        options: model.accounts.map { FWDropdownOption(value: $0.id, label: $0.name) },
                        arrowEdge: .top,
                        compact: true
                    )
                    .help("当前账户：\(model.account.name)")
                    connectionBadge
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    HStack(spacing: FWSpacing.md) {
                        ZStack {
                            Circle().fill(FWColors.accentDim)
                            FWIcon("lucide-user", size: 15).foregroundStyle(FWColors.accent)
                        }
                        .frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.userID != nil ? model.userName : "本机工作区")
                                .font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    Button {
                        Task {
                            if model.userID != nil {
                                await model.signOut()
                            } else {
                                model.requestLogin()
                            }
                        }
                    } label: {
                        Text(model.userID != nil ? "退出登录" : "登录账户")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FWSecondaryButtonStyle())

                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                        Text("当前账户").font(FWTypography.captionMedium).foregroundStyle(FWColors.quiet)
                        FWDropdown(
                            selection: Binding(
                                get: { model.activeAccountID },
                                set: { model.changeAccount($0) }
                            ),
                            options: model.accounts.map { FWDropdownOption(value: $0.id, label: $0.name) },
                            minWidth: 160,
                            arrowEdge: .top
                        )
                        .fixedSize(horizontal: false, vertical: false)
                    }
                    connectionBadge
                }
            }
        }
        .padding(sidebarCompact ? FWSpacing.sm : FWSpacing.md)
    }

    private var themeToggleButton: some View {
        Button {
            themeMode = FWTheme.next(themeMode)
        } label: {
            Image(systemName: FWTheme.symbol(themeMode))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(FWColors.ink)
                .frame(width: 32, height: 32)
                .background(FWColors.navRaised, in: RoundedRectangle(cornerRadius: FWRadius.control))
                .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.border, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
        }
        .buttonStyle(.plain)
        .help("主题：\(FWTheme.label(themeMode))，点击切换为\(FWTheme.label(FWTheme.next(themeMode)))")
        .accessibilityLabel("切换主题")
    }

    private var userAvatarAction: some View {
        Button {
            Task {
                if model.userID != nil {
                    await model.signOut()
                } else {
                    model.requestLogin()
                }
            }
        } label: {
            ZStack {
                Circle().fill(FWColors.accentDim)
                FWIcon("lucide-user", size: 16).foregroundStyle(FWColors.accent)
            }
            .frame(width: 32, height: 32)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(model.userID != nil ? "\(model.userName) · 点击退出登录" : "登录账户")
    }

    private var connectionBadge: some View {
        let color = model.connected ? FWColors.connected : FWColors.warning
        let textColor = model.connected ? FWColors.connected : FWColors.warningText
        return HStack(spacing: FWSpacing.sm) {
            Circle().fill(color).frame(width: 7, height: 7)
            if !sidebarCompact {
                Text(model.connected ? "后端已连接" : "后端未连接")
                    .font(FWTypography.caption).foregroundStyle(textColor)
            }
        }
        .padding(.horizontal, sidebarCompact ? 4 : FWSpacing.sm)
        .padding(.vertical, 6)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: FWRadius.pill))
        .frame(maxWidth: sidebarCompact ? nil : .infinity, alignment: .center)
        .help(model.connected ? "后端已连接" : "后端未连接")
    }

    private func navButton(_ section: WorkspaceSection) -> some View {
        let selected = model.selected == section && model.detailSymbol == nil
        return Button {
            model.selected = section
        } label: {
            HStack(spacing: FWSpacing.md) {
                FWIcon(section.lucideIcon, size: 17)
                if !sidebarCompact {
                    Text(section.title)
                    Spacer(minLength: 0)
                }
            }
            .font(FWTypography.body)
            .foregroundStyle(selected ? FWColors.accentText : FWColors.ink)
            .frame(maxWidth: .infinity, alignment: sidebarCompact ? .center : .leading)
            .padding(.horizontal, sidebarCompact ? 0 : FWSpacing.md)
            .padding(.vertical, 10)
            .background(selected ? FWColors.navSelected : Color.clear,
                        in: RoundedRectangle(cornerRadius: FWRadius.control))
            .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
        }
        .buttonStyle(.plain)
        .help(section.title)
        .accessibilityLabel(section.title)
        .accessibilityIdentifier("sidebar-\(section.rawValue)")
    }

    private var detail: some View {
        VStack(spacing: FWSpacing.lg) {
            if let error = model.errorMessage {
                ErrorBanner(text: error) { Task { await model.refreshSession() } }
            }
            if model.loading {
                StartupSkeleton()
            } else {
                contentView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(FWSpacing.xl)
        .background(FWColors.canvas)
    }

    @ViewBuilder
    private var contentView: some View {
        if let symbol = model.detailSymbol {
            StockDetailView(model: model, symbol: symbol, onClose: { model.detailSymbol = nil })
        } else {
            switch model.selected {
            case .overview: MarketOverviewView(model: model)
            case .stocks: StockPoolView(model: model)
            case .briefs: BriefsView(model: model)
            case .research: MarketOverviewView(model: model)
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
}
