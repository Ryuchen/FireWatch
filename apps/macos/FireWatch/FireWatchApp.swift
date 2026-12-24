import SwiftUI
import AppKit

@main
struct FireWatchApp: App {
    @StateObject private var model = AppModel()
    @AppStorage("fw-theme") private var themeMode = "system"

    var body: some Scene {
        WindowGroup("吹哨人 · FireWatch") {
            RootView(model: model)
                .environmentObject(model.marketStore)
                .environmentObject(model.paperStore)
                .environmentObject(model.backtestStore)
                .environmentObject(model.trackingStore)
                .environmentObject(model.researchDataStore)
                .environmentObject(model.settingsStore)
                .environmentObject(model.evolutionStore)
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
    SidebarGroup(title: "模拟与回测", items: [.paper, .portfolio, .allocation, .evolution, .tracking, .dataSources]),
]

struct RootView: View {
    @ObservedObject var model: AppModel
    @AppStorage("native-sidebar-compact") private var sidebarCompact = false
    @AppStorage("fw-theme") private var themeMode = "system"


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
        .onChange(of: model.selected) { _, _ in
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

    private var assistantFAB: some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { model.assistantOpen = true }
        } label: {
            HStack(spacing: FWSpacing.sm) {
                FWIcon("lucide-messages-square", size: 16)
                Text("研究助手").font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(FWColors.accentInk)
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(FWColors.accent, in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
            .shadow(color: Color.black.opacity(0.14), radius: 12, x: 0, y: 4)
            .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
        }
        .buttonStyle(.plain)
        .padding(.trailing, 24)
        .padding(.bottom, 24)
        .help("打开研究助手")
        .accessibilityLabel("研究助手")
    }

    private func closeAssistant() {
        withAnimation(.easeOut(duration: 0.2)) { model.assistantOpen = false }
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
        if let route = model.assetRoute {
            MultiAssetDetailView(model: model, route: route)
        } else if let symbol = model.detailSymbol {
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
    @AppStorage("fw-theme") private var themeMode = "system"

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(FWColors.navLine).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                brandHeader
                navScroll
                footerSection
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, sidebarCompact ? 10 : 12)
            .padding(.top, 16)
            .padding(.bottom, 12)
            Rectangle().fill(FWColors.navLine).frame(width: 1)
        }
        .frame(width: sidebarCompact ? 64 : 216)
        .background(FWColors.navSurface)
        .animation(.easeInOut(duration: 0.2), value: sidebarCompact)
    }

    private var brandHeader: some View {
        Group {
            if sidebarCompact {
                VStack(spacing: 8) {
                    brandLogo
                    collapseButton
                }
                .frame(maxWidth: .infinity)
                .frame(height: 68)
            } else {
                HStack(spacing: 10) {
                    brandLogo
                    VStack(alignment: .leading, spacing: 2) {
                        Text("吹哨人").font(.system(size: 16, weight: .bold)).tracking(0.32).foregroundStyle(FWColors.ink)
                        Text("FIREWATCHER").font(.system(size: 9, weight: .semibold)).tracking(1.26).foregroundStyle(FWColors.navMuted)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    collapseButton
                }
                .padding(.horizontal, 10)
                .frame(height: 34.5, alignment: .center)
            }
        }
    }

    private var brandLogo: some View {
        Image("BrandLogo")
            .resizable()
            .renderingMode(.original)
            .aspectRatio(contentMode: .fit)
            .frame(width: 32, height: 32)
    }

    private var collapseButton: some View {
        SidebarBoxButton(icon: "lucide-panel-left", boxSize: 28, boxed: false, helpText: sidebarCompact ? "展开侧栏" : "收起侧栏") {
            sidebarCompact.toggle()
        }
    }

    private var navScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: sidebarCompact ? 16 : 20) {
                ForEach(Array(sidebarGroups.enumerated()), id: \.element.title) { index, group in
                    VStack(alignment: sidebarCompact ? .center : .leading, spacing: sidebarCompact ? 4 : 2) {
                        if sidebarCompact {
                            if index > 0 {
                                Rectangle().fill(FWColors.navLine).frame(width: 28, height: 1).padding(.bottom, 12)
                            }
                        } else {
                            Text(group.title)
                                .font(.system(size: 11, weight: .semibold))
                                .tracking(0.44)
                                .foregroundStyle(FWColors.navMuted)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 6)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(group.items) { section in
                            SidebarNavButton(
                                section: section,
                                selected: model.selected == section && model.detailSymbol == nil,
                                compact: sidebarCompact
                            ) {
                                model.selected = section
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: sidebarCompact ? .center : .leading)
                }
            }
            .padding(.top, 20)
            .padding(.bottom, 12)
        }
    }

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: sidebarCompact ? 8 : 12) {
            identityRow
            accountBlock
            SidebarThemeSegmented(themeMode: $themeMode, compact: sidebarCompact)
            connectionBar
        }
        .padding(.top, 12)
        .overlay(alignment: .top) { Rectangle().fill(FWColors.navLine).frame(height: 1) }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var identityRow: some View {
        Group {
            if sidebarCompact {
                VStack(spacing: 4) {
                    identityButton(compact: true)
                    SidebarBoxButton(icon: "lucide-settings-2", boxSize: 36, boxed: true, selected: model.selected == .settings, helpText: "设置") {
                        openSettings()
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 8) {
                    identityButton(compact: false)
                    SidebarBoxButton(icon: "lucide-settings-2", boxSize: 36, boxed: true, selected: model.selected == .settings, helpText: "设置") {
                        openSettings()
                    }
                }
            }
        }
    }

    private func identityButton(compact: Bool) -> some View {
        Button { openAccountSettings() } label: {
            HStack(spacing: compact ? 0 : 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: FWRadius.control).fill(FWColors.accentDim)
                        .frame(width: compact ? 28 : 32, height: compact ? 28 : 32)
                    FWIcon("lucide-circle-user-round", size: 16).foregroundStyle(FWColors.accentText)
                }
                if !compact {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.userID != nil ? model.userName : "本机工作区")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(FWColors.ink).lineLimit(1)
                        Text(model.userID != nil ? "本机工作区" : "本地访客模式").font(.system(size: 11)).foregroundStyle(FWColors.navMuted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, compact ? 0 : 4)
            .frame(width: compact ? 40 : nil, height: compact ? 36 : 40)
            .frame(maxWidth: compact ? nil : .infinity, alignment: .leading)
            .background(Color.clear, in: RoundedRectangle(cornerRadius: FWRadius.control))
            .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
        }
        .buttonStyle(.plain)
        .help(model.userID != nil ? "\(model.userName) · 账户与登录" : "本机工作区 · 点击登录")
    }

    private var accountBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !sidebarCompact {
                Text("账户管理").font(.system(size: 11, weight: .medium)).foregroundStyle(FWColors.navMuted)
            }
            Group {
                if sidebarCompact {
                    VStack(spacing: 4) {
                        FWDropdown(
                            selection: Binding(get: { model.activeAccountID }, set: { model.changeAccount($0) }),
                            options: model.accounts.map { FWDropdownOption(value: $0.id, label: $0.shortLabel) },
                            arrowEdge: .top,
                            compact: true,
                            compactIcon: "lucide-wallet"
                        )
                        .help("当前账户：\(model.account.name)")
                        manageAccountButton
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    HStack(spacing: 8) {
                        FWDropdown(
                            selection: Binding(get: { model.activeAccountID }, set: { model.changeAccount($0) }),
                            options: model.accounts.map { FWDropdownOption(value: $0.id, label: $0.shortLabel) },
                            arrowEdge: .top,
                            fillWidth: true,
                            boxHeight: 36
                        )
                        manageAccountButton
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var manageAccountButton: some View {
        SidebarBoxButton(icon: "lucide-ellipsis", boxSize: 36, boxed: true, helpText: "管理账户") {
            openAccountSettings()
        }
    }

    private var connectionBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(model.connected ? FWColors.connected : FWColors.warning)
                .frame(width: 6, height: 6)
            if !sidebarCompact {
                Text(model.connected ? "后端已连接" : "后端未连接")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(FWColors.muted).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, sidebarCompact ? 0 : 10)
        .frame(width: sidebarCompact ? 40 : nil, height: 32)
        .frame(maxWidth: sidebarCompact ? nil : .infinity)
        .background(sidebarCompact ? Color.clear : FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
        .help(model.connected ? "后端已连接" : "后端未连接")
    }

    private func openSettings() {
        model.settingsInitialTab = "model"
        model.detailSymbol = nil
        model.selected = .settings
    }

    private func openAccountSettings() {
        model.settingsInitialTab = "account"
        model.detailSymbol = nil
        model.selected = .settings
    }
}

private struct SidebarNavButton: View {
    let section: WorkspaceSection
    let selected: Bool
    let compact: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 0 : 10) {
                FWIcon(section.lucideIcon, size: 16)
                    .foregroundStyle(selected ? FWColors.accent : (hovering ? FWColors.ink : FWColors.navMuted))
                if !compact {
                    Text(section.title)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? FWColors.accentText : (hovering ? FWColors.ink : FWColors.navMuted))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, compact ? 0 : 10)
            .frame(width: compact ? 40 : nil, height: 36)
            .frame(maxWidth: compact ? nil : .infinity, alignment: .leading)
            .background(selected ? FWColors.navSelected : (hovering ? FWColors.navHover : Color.clear),
                        in: RoundedRectangle(cornerRadius: FWRadius.control))
            .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .frame(maxWidth: compact ? .infinity : nil, alignment: .center)
        .help(section.title)
        .accessibilityLabel(section.title)
        .accessibilityIdentifier("sidebar-\(section.rawValue)")
    }
}

private struct SidebarBoxButton: View {
    let icon: String
    var iconSize: CGFloat = 16
    var boxSize: CGFloat = 28
    var boxed = false
    var selected = false
    var helpText = ""
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            FWIcon(icon, size: iconSize)
                .foregroundStyle(iconColor)
                .frame(width: boxSize, height: boxSize)
                .background(backgroundColor, in: RoundedRectangle(cornerRadius: FWRadius.control))
                .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(borderColor, lineWidth: showBorder ? 1 : 0))
                .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(helpText)
        .accessibilityLabel(helpText.isEmpty ? icon : helpText)
    }

    private var iconColor: Color {
        if selected { return FWColors.accentText }
        return hovering ? FWColors.ink : (boxed ? FWColors.muted : FWColors.navMuted)
    }

    private var backgroundColor: Color {
        if selected { return FWColors.accentDim }
        if boxed { return hovering ? FWColors.navHover : FWColors.panel }
        return hovering ? FWColors.navHover : Color.clear
    }

    private var borderColor: Color {
        if selected { return Color.clear }
        return hovering && boxed ? FWColors.lighterBorder : FWColors.border
    }

    private var showBorder: Bool { boxed && !selected }
}

private struct SidebarThemeSegmented: View {
    @Binding var themeMode: String
    let compact: Bool
    @State private var hoveringMode: String?

    private let options: [(value: String, icon: String, label: String)] = [
        ("light", "lucide-sun", "浅色"),
        ("dark", "lucide-moon", "深色"),
        ("system", "lucide-monitor", "系统"),
    ]

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 2) { buttons }
            } else {
                HStack(spacing: 2) { buttons }
            }
        }
        .padding(2)
        .frame(width: compact ? 40 : nil, height: compact ? nil : 36)
        .frame(maxWidth: compact ? nil : .infinity)
        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.border, lineWidth: 1))
    }

    private var buttons: some View {
        ForEach(options, id: \.value) { option in
            let selected = FWTheme.normalize(themeMode) == option.value
            Button { themeMode = option.value } label: {
                HStack(spacing: compact ? 0 : 4) {
                    FWIcon(option.icon, size: 14)
                    if !compact {
                        Text(option.label).lineLimit(1)
                    }
                }
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? FWColors.accentText : (hoveringMode == option.value ? FWColors.ink : FWColors.muted))
                .frame(width: compact ? 34 : nil, height: compact ? 28 : 30)
                .frame(maxWidth: compact ? nil : .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(selected ? FWColors.panel : (hoveringMode == option.value ? FWColors.navHover : Color.clear))
                )
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? FWColors.border : Color.clear, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .onHover { hovering in hoveringMode = hovering ? option.value : nil }
            .help(option.value == "system" ? "跟随系统" : option.label)
            .accessibilityLabel(option.value == "system" ? "跟随系统" : option.label)
        }
    }
}
