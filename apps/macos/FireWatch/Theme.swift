import SwiftUI

struct GlassPanel<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        content
            .padding(FWLayout.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous)
                .stroke(FWColors.border, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.03), radius: 1.5, x: 0, y: 1)
            .shadow(color: Color.black.opacity(0.04), radius: 10, x: 0, y: 6)
    }
}

struct PageHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xs) {
            Text(title).font(FWTypography.pageTitle).foregroundStyle(FWColors.ink)
            if let subtitle {
                Text(subtitle).font(FWTypography.pageSubtitle).foregroundStyle(FWColors.muted)
            }
        }
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: FWSpacing.sm) {
            Text(title).font(FWTypography.sectionTitle).foregroundStyle(FWColors.ink)
            if let subtitle {
                Spacer()
                Text(subtitle).font(FWTypography.cardSubtitle).foregroundStyle(FWColors.quiet)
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
            Text(label).font(FWTypography.metricLabel).foregroundStyle(FWColors.muted)
            Text(value).font(FWTypography.metricValue).foregroundStyle(tone ?? FWColors.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ErrorBanner: View {
    let text: String
    var retry: (() -> Void)? = nil
    var body: some View {
        HStack(alignment: .center, spacing: FWSpacing.md) {
            FWIcon("lucide-triangle-alert", size: 16).foregroundStyle(FWColors.up)
            Text(text).font(FWTypography.body).foregroundStyle(FWColors.ink).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let retry {
                Button("重试", action: retry)
                    .buttonStyle(FWSecondaryButtonStyle())
                    .controlSize(.small)
            }
        }
        .padding(FWSpacing.md)
        .background(FWColors.up.opacity(0.08), in: RoundedRectangle(cornerRadius: FWRadius.control))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.up.opacity(0.2), lineWidth: 1))
    }
}

struct EmptyState: View {
    let title: String
    let detail: String
    var systemImage = "tray"
    var body: some View {
        VStack(spacing: FWSpacing.md) {
            FWIcon(LucideMapping.lucide(systemImage), size: 26).foregroundStyle(FWColors.quiet)
            Text(title).font(FWTypography.sectionTitle).foregroundStyle(FWColors.ink)
            Text(detail).font(FWTypography.body).foregroundStyle(FWColors.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(FWSpacing.xxl)
    }
}

struct StartupSkeleton: View {
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                RoundedRectangle(cornerRadius: FWRadius.pill).fill(FWColors.track).frame(width: 96, height: 28)
                ForEach(0..<6, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: FWRadius.control).fill(FWColors.track.opacity(0.6)).frame(height: 32)
                }
            }
            .padding(FWSpacing.xl)
            .frame(width: FWLayout.sidebarWidth)
            .background(FWColors.navSurface)
            VStack(spacing: FWSpacing.lg) {
                HStack {
                    RoundedRectangle(cornerRadius: FWRadius.control).fill(FWColors.track).frame(width: 220, height: 32)
                    Spacer()
                    RoundedRectangle(cornerRadius: FWRadius.control).fill(FWColors.track).frame(width: 100, height: 32)
                }
                Text("正在恢复会话并准备工作台…").font(FWTypography.body).foregroundStyle(FWColors.muted)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FWSpacing.md), count: 4), spacing: FWSpacing.md) {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: FWRadius.card).fill(FWColors.track.opacity(0.5)).frame(height: 110)
                    }
                }
                HStack(alignment: .top, spacing: FWSpacing.lg) {
                    VStack(spacing: FWSpacing.md) {
                        ForEach(0..<4, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: FWRadius.control).fill(FWColors.track.opacity(0.5)).frame(height: 44)
                        }
                    }
                    .padding(FWLayout.cardPadding)
                    .frame(maxWidth: .infinity)
                    .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card))
                    VStack(spacing: FWSpacing.md) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: FWRadius.card).fill(FWColors.track.opacity(0.5)).frame(height: 80)
                        }
                    }
                    .frame(width: 240)
                }
            }
            .padding(FWSpacing.xxl)
        }
        .background(FWColors.canvas)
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
            .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.border, lineWidth: 1))
    }

    func fwCard() -> some View {
        padding(FWLayout.cardPadding)
            .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous).stroke(FWColors.border, lineWidth: 1))
    }
}

struct FWPage<Trailing: View, Bar: View, Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var scrolls: Bool = true
    let trailing: Trailing
    let bar: Bar
    let content: Content

    init(title: String, subtitle: String? = nil, scrolls: Bool = true,
         @ViewBuilder trailing: () -> Trailing,
         @ViewBuilder bar: () -> Bar,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.scrolls = scrolls
        self.trailing = trailing()
        self.bar = bar()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            HStack(alignment: .center, spacing: FWSpacing.lg) {
                PageHeader(title: title, subtitle: subtitle)
                    .layoutPriority(1)
                Spacer(minLength: FWSpacing.lg)
                trailing
            }
            bar
            if scrolls {
                ScrollView {
                    VStack(alignment: .leading, spacing: FWSpacing.lg) { content }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, FWSpacing.xxl)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: FWSpacing.lg) { content }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: FWLayout.contentMaxWidth, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

extension FWPage where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, scrolls: Bool = true,
         @ViewBuilder bar: () -> Bar, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, scrolls: scrolls, trailing: { EmptyView() }, bar: bar, content: content)
    }
}

extension FWPage where Bar == EmptyView {
    init(title: String, subtitle: String? = nil, scrolls: Bool = true,
         @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, scrolls: scrolls, trailing: trailing, bar: { EmptyView() }, content: content)
    }
}

extension FWPage where Trailing == EmptyView, Bar == EmptyView {
    init(title: String, subtitle: String? = nil, scrolls: Bool = true,
         @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, scrolls: scrolls, trailing: { EmptyView() }, bar: { EmptyView() }, content: content)
    }
}
