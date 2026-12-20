import SwiftUI

@main
struct FireWatchApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("吹哨人 · FireWatch") {
            RootView(model: model)
                .frame(minWidth: 1080, minHeight: 720)
                .task { await model.start() }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1440, height: 900)
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    @State private var commandPalette = false
    @State private var commandStock: String?

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                HStack(spacing: FWSpacing.md) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.title2)
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                        Text("吹哨人").font(FWTypography.bodySemibold)
                        Text("FIREWATCH").font(FWTypography.caption).tracking(1.4).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, FWSpacing.md)
                .padding(.bottom, FWSpacing.lg)

                ForEach(WorkspaceSection.allCases) { section in
                    Button {
                        model.selected = section
                    } label: {
                        Label(section.title, systemImage: section.icon)
                            .font(FWTypography.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, FWSpacing.md)
                            .padding(.vertical, FWSpacing.sm)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(model.selected == section ? Color.accentColor : .primary)
                    .background(model.selected == section ? Color.accentColor.opacity(0.13) : .clear,
                                in: RoundedRectangle(cornerRadius: FWRadius.control))
                    .accessibilityLabel(section.title)
                    .accessibilityIdentifier("sidebar-\(section.rawValue)")
                }
                Spacer()
                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                    Text("当前账户").font(FWTypography.captionMedium).foregroundStyle(.secondary)
                    Picker("当前账户", selection: $model.activeAccountID) {
                        ForEach(model.accounts) { account in
                            Text(account.name).tag(account.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: model.activeAccountID) { _, id in model.changeAccount(id) }
                    HStack(spacing: FWSpacing.sm) {
                        Circle().fill(model.connected ? .green : .orange).frame(width: FWSpacing.sm, height: FWSpacing.sm)
                        Text(model.connected ? "后端已连接" : "后端未连接")
                            .font(FWTypography.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(FWSpacing.md)
            }
            .padding(FWSpacing.md)
            .background(.regularMaterial)
            .navigationSplitViewColumnWidth(FWLayout.sidebarWidth)
        } detail: {
            VStack(spacing: FWSpacing.xl) {
                HStack(spacing: FWSpacing.md) {
                    Picker("市场", selection: $model.market) {
                        ForEach(Market.allCases) { market in
                            Text(market.title).tag(market)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: FWLayout.marketPickerWidth)
                    .onChange(of: model.market) { _, market in model.changeMarket(market) }
                    Spacer()
                    HStack(spacing: FWSpacing.sm) {
                        Button("搜索", systemImage: "magnifyingglass") { commandPalette = true }
                            .buttonStyle(.bordered)
                            .keyboardShortcut("k", modifiers: .command)
                        Button("研究助手", systemImage: "message") { model.selected = .research }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(.horizontal, FWSpacing.xs)
                if let error = model.errorMessage {
                    ErrorBanner(text: error) { Task { await model.refreshSession() } }
                }
                if model.loading {
                    StartupSkeleton()
                } else {
                    switch model.selected {
                    case .overview: MarketOverviewView(model: model)
                    case .stocks: StockPoolView(model: model)
                    case .briefs: BriefsView(model: model)
                    case .research: ResearchView(model: model)
                    case .mind: MindMapView(model: model)
                    case .skills: SkillsView(model: model)
                    case .paper: PaperView(model: model)
                    case .portfolio: BacktestView(model: model)
                    case .tracking: TrackingView(model: model)
                    case .dataSources: DataSourcesView(model: model)
                    case .settings: SettingsView(model: model)
                    }
                }
            }
            .padding(FWSpacing.xxl)
            .background(Color(nsColor: .windowBackgroundColor))
        }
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
}
