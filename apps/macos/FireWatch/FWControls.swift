import SwiftUI

struct FWPrimaryButtonStyle: ButtonStyle {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let small = controlSize == .small || controlSize == .mini
        let horizontal: CGFloat = small ? FWSpacing.sm : FWSpacing.md
        let vertical: CGFloat = small ? 4 : 8
        return configuration.label
            .font(FWTypography.bodySemibold)
            .foregroundStyle(FWColors.accentInk)
            .padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .background(
                RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
                    .fill(fillColor(configuration))
            )
            .overlay(
                RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
                    .stroke(FWColors.lighterBorder, lineWidth: 0.5)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
    }

    private func fillColor(_ configuration: Configuration) -> Color {
        if configuration.isPressed { return FWColors.accentHover }
        return FWColors.accent
    }
}

struct FWSecondaryButtonStyle: ButtonStyle {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let small = controlSize == .small || controlSize == .mini
        let horizontal: CGFloat = small ? FWSpacing.sm : FWSpacing.md
        let vertical: CGFloat = small ? 4 : 6
        let bg = configuration.isPressed ? FWColors.track.opacity(0.6) : FWColors.navRaised
        return configuration.label
            .font(FWTypography.body)
            .foregroundStyle(FWColors.ink)
            .padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .background(
                RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
                    .fill(bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
                    .stroke(FWColors.lighterBorder, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
    }
}

struct FWSegmentedOption<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var id: Value { value }
}

struct FWSegmentedControl<Value: Hashable>: View {
    let options: [FWSegmentedOption<Value>]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let selected = selection == option.value
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { selection = option.value }
                } label: {
                    Text(option.label)
                        .font(FWTypography.body)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(selected ? FWColors.accentText : FWColors.ink)
                        .padding(.horizontal, FWSpacing.md)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(
                            selected ? FWColors.panel : Color.clear,
                            in: RoundedRectangle(cornerRadius: FWRadius.control - 2, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: FWRadius.control - 2, style: .continuous)
                                .stroke(selected ? FWColors.border : Color.clear, lineWidth: 1)
                        )
                        .shadow(color: selected ? Color.black.opacity(0.06) : Color.clear, radius: 2, x: 0, y: 1)
                        .contentShape(RoundedRectangle(cornerRadius: FWRadius.control - 2))
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
            }
        }
        .padding(4)
        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(FWColors.border, lineWidth: 1))
    }
}

extension View {
    func fwPrimaryButton() -> some View { buttonStyle(FWPrimaryButtonStyle()) }
    func fwSecondaryButton() -> some View { buttonStyle(FWSecondaryButtonStyle()) }
}
