import SwiftUI

struct GlassPanel<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        content
            .padding(FWSpacing.lg)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.06), radius: 16, x: 0, y: 8)
    }
}

struct PageHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xxs) {
            Text(title).font(FWTypography.pageTitle)
            if let subtitle {
                Text(subtitle).font(FWTypography.pageSubtitle).foregroundStyle(.secondary)
            }
        }
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: FWSpacing.sm) {
            Text(title).font(FWTypography.cardTitle)
            if let subtitle {
                Spacer()
                Text(subtitle).font(FWTypography.cardSubtitle).foregroundStyle(.secondary)
            }
        }
    }
}

struct MetricView: View {
    let label: String
    let value: String
    var tone: Color? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xs) {
            Text(label).font(FWTypography.metricLabel).foregroundStyle(.secondary)
            Text(value).font(FWTypography.metricValue).foregroundStyle(tone ?? .primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ErrorBanner: View {
    let text: String
    var retry: (() -> Void)? = nil
    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let retry { Button("重试", action: retry).buttonStyle(.bordered) }
        }
        .padding(FWSpacing.md)
        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: FWRadius.control))
        .foregroundStyle(.red)
    }
}

struct EmptyState: View {
    let title: String
    let detail: String
    var systemImage = "tray"
    var body: some View {
        VStack(spacing: FWSpacing.md) {
            Image(systemName: systemImage).font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(FWSpacing.xxxl)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: FWRadius.card))
    }
}

struct StartupSkeleton: View {
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                RoundedRectangle(cornerRadius: FWRadius.control).fill(.quaternary).frame(width: 96, height: 28)
                ForEach(0..<6, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: FWRadius.control).fill(.quaternary).frame(height: 36)
                }
            }
            .padding(FWSpacing.xxl)
            .frame(width: 204)
            .background(.regularMaterial)
            VStack(spacing: FWSpacing.xxl) {
                HStack {
                    RoundedRectangle(cornerRadius: FWRadius.control).fill(.quaternary).frame(width: 240, height: 36)
                    Spacer()
                    RoundedRectangle(cornerRadius: FWRadius.control).fill(.quaternary).frame(width: 112, height: 36)
                }
                Text("正在恢复会话并准备工作台…").foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 6), spacing: FWSpacing.md) {
                    ForEach(0..<6, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: FWRadius.control).fill(.quaternary).frame(height: 128)
                    }
                }
                HStack(alignment: .top, spacing: FWSpacing.xxl) {
                    VStack(spacing: FWSpacing.xl) {
                        RoundedRectangle(cornerRadius: FWRadius.control).fill(.quaternary).frame(width: 180, height: 24)
                        ForEach(0..<4, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: FWRadius.control).fill(.quaternary).frame(height: 48)
                        }
                    }
                    .padding(FWSpacing.xxl)
                    .frame(maxWidth: .infinity)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: FWRadius.card))
                    VStack(spacing: FWSpacing.lg) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: FWRadius.card).fill(.quaternary).frame(height: 96)
                        }
                    }
                    .frame(width: 240)
                }
            }
            .padding(FWSpacing.xxl)
        }
    }
}

struct SymbolText: View {
    let symbol: String
    var body: some View {
        Text(symbol.replacingOccurrences(of: "sh", with: "").replacingOccurrences(of: "sz", with: "")
            .replacingOccurrences(of: "bj", with: ""))
            .monospacedDigit()
    }
}

extension View {
    func glassInset() -> some View {
        padding(FWSpacing.md)
            .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: FWRadius.control))
    }
}
