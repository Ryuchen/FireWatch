import SwiftUI

struct DataSourcesView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xl) {
            SectionHeader(title: "数据源", subtitle: "\(model.providers.count) 个已接入")

            if model.providersLoading {
                LoadingBlock(rows: 6)
            } else if model.providers.isEmpty {
                EmptyState(title: "暂无数据源", detail: "请确认后端服务已启动，或点击重试刷新列表。", systemImage: "antenna.radiowaves.left.and.right")
            } else {
                providerGrid
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await model.loadProviders() }
    }

    private var providerGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: FWSpacing.lg)], spacing: FWSpacing.lg) {
                ForEach(model.providers) { provider in
                    ProviderCard(provider: provider)
                }
            }
            .padding(FWSpacing.sm)
        }
    }
}

struct ProviderCard: View {
    let provider: Provider

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                HStack(alignment: .firstTextBaseline) {
                    Text(provider.name)
                        .font(.headline)
                    Spacer()
                    if provider.official {
                        Label("官方", systemImage: "checkmark.shield")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: FWSpacing.sm) {
                    Badge(text: provider.license)
                    if provider.requiresKey {
                        Badge(text: "需 API Key", tone: .orange)
                    } else {
                        Badge(text: "免费", tone: .green)
                    }
                }

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                    ForEach(provider.capabilities) { capability in
                        HStack(alignment: .top, spacing: FWSpacing.sm) {
                            Image(systemName: capabilityIcon(capability.name))
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(capabilityLabel(capability.name))
                                    .font(.callout.weight(.medium))
                                Text("市场: \(capability.markets.joined(separator: ", "))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                }

                if provider.requiresKey {
                    HStack(spacing: FWSpacing.sm) {
                        Image(systemName: "key.fill")
                            .font(.caption)
                        Text("需在环境变量或后端配置对应密钥")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(FWSpacing.sm)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: FWRadius.control))
                }
            }
        }
    }

    private func capabilityIcon(_ name: String) -> String {
        switch name {
        case "quote": "chart.line.uptrend.xyaxis"
        case "bars": "chart.bar"
        case "intraday": "clock.arrow.circlepath"
        case "fundamentals": "doc.text"
        case "disclosures": "newspaper"
        case "pool": "list.bullet.rectangle"
        case "constituents": "person.3"
        default: "circle.grid.2x2"
        }
    }

    private func capabilityLabel(_ name: String) -> String {
        switch name {
        case "quote": "实时报价"
        case "bars": "历史 K 线"
        case "intraday": "分时数据"
        case "fundamentals": "基本面"
        case "disclosures": "公告披露"
        case "pool": "涨跌池"
        case "constituents": "指数成分"
        default: name
        }
    }
}

struct Badge: View {
    let text: String
    var tone: Color? = nil

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, FWSpacing.sm)
            .padding(.vertical, 4)
            .background((tone ?? Color.primary).opacity(0.1), in: Capsule())
            .foregroundStyle(tone ?? .primary)
    }
}
