import SwiftUI

struct FWSection<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, FWLayout.cardPadding)
            .overlay(alignment: .top) { FWDivider() }
    }
}

struct FWDivider: View {
    var body: some View {
        Rectangle().fill(FWColors.border).frame(height: 1).accessibilityHidden(true)
    }
}

struct PageHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xs) {
            Text(title).fwText(.pageTitle).foregroundStyle(FWColors.ink)
                .frame(minHeight: 26, alignment: .leading)
            if let subtitle {
                Text(subtitle).fwText(.detail).foregroundStyle(FWColors.quiet)
            }
        }
    }
}

struct FWDialogHeader: View {
    let title: String
    var subtitle: String? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(alignment: .top, spacing: FWSpacing.md) {
            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                Text(title).fwText(.sectionTitle)
                    .frame(minHeight: 28).foregroundStyle(FWColors.ink)
                if let subtitle {
                    Text(subtitle).fwText(.detail).foregroundStyle(FWColors.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button { dismiss() } label: {
                FWIcon("lucide-x", size: 16)
                    .foregroundStyle(FWColors.muted)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭").accessibilityLabel("关闭")
            .keyboardShortcut(.cancelAction)
        }
    }
}

extension View {
    func fwDialog(width: CGFloat = 420) -> some View {
        padding(FWSpacing.xl)
            .frame(width: width, alignment: .leading)
            .fwText(.body)
            .foregroundStyle(FWColors.ink)
            .background(FWColors.panel)
            .presentationBackground(FWColors.panel)
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: FWSpacing.sm) {
            Text(title).fwText(.sectionTitle).foregroundStyle(FWColors.ink)
                .frame(minHeight: 24, alignment: .leading).layoutPriority(1)
            if let subtitle {
                Spacer()
                Text(subtitle).fwText(.detail).foregroundStyle(FWColors.quiet)
            }
        }
    }
}

struct FWSummary: View {
    let icon: String
    let title: String
    let value: String
    let note: String
    var tone: Color = FWColors.muted

    var body: some View {
        FWSection {
            HStack(spacing: FWSpacing.sm) {
                Text(title).fwText(.label).foregroundStyle(FWColors.muted)
                Spacer(minLength: 0)
                FWIcon(icon, size: 16).foregroundStyle(tone)
            }
            Text(value).fwText(.pageTitle).monospacedDigit().foregroundStyle(FWColors.ink).lineLimit(1)
            Text(note).fwText(.detail).foregroundStyle(FWColors.quiet).lineLimit(2)
        }
    }
}

struct MetricView: View {
    let label: String
    let value: String
    var tone: Color? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.xs) {
            Text(label).fwText(.label).foregroundStyle(FWColors.muted)
            Text(value).fwText(.pageTitle).monospacedDigit().foregroundStyle(tone ?? FWColors.ink)
                .lineLimit(1).help(value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ErrorBanner: View {
    let text: String
    var retry: (() -> Void)? = nil
    var body: some View {
        HStack(alignment: .center, spacing: FWSpacing.md) {
            FWIcon("lucide-triangle-alert", size: 16).foregroundStyle(FWColors.errorText)
            Text(text).fwText(.detail).foregroundStyle(FWColors.errorText).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let retry {
                Button("重试", action: retry)
                    .buttonStyle(.fwSecondary)
                    .controlSize(.small)
            }
        }
        .padding(FWSpacing.md)
        .background(FWColors.errorBg, in: RoundedRectangle(cornerRadius: FWRadius.control))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.errorText.opacity(0.2), lineWidth: 1))
    }
}

struct EmptyState: View {
    let title: String
    let detail: String
    var systemImage = "tray"
    var body: some View {
        VStack(spacing: FWSpacing.md) {
            FWIcon(LucideMapping.lucide(systemImage), size: 26).foregroundStyle(FWColors.quiet)
            Text(title).fwText(.sectionTitle).foregroundStyle(FWColors.ink)
                .frame(minHeight: 24, alignment: .leading).layoutPriority(1)
            Text(detail).fwText(.detail).foregroundStyle(FWColors.quiet)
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
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(FWColors.navSurface)
            VStack(spacing: FWSpacing.lg) {
                HStack {
                    RoundedRectangle(cornerRadius: FWRadius.control).fill(FWColors.track).frame(width: 220, height: 32)
                    Spacer()
                    RoundedRectangle(cornerRadius: FWRadius.control).fill(FWColors.track).frame(width: 100, height: 32)
                }
                Text("正在恢复会话并准备工作台…").fwText(.detail).foregroundStyle(FWColors.quiet)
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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
    func fwInset() -> some View {
        padding(FWSpacing.md)
            .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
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
            .frame(minHeight: 44)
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
