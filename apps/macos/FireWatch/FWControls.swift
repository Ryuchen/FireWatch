import SwiftUI

struct FWButtonStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let small = controlSize == .small || controlSize == .mini
        let shape = RoundedRectangle(cornerRadius: FWRadius.control)
        let active = enabled && (configuration.isPressed || hovering)
        let primaryFill = configuration.isPressed ? FWColors.accentDown : (hovering ? FWColors.accentHover : FWColors.accent)
        let background = primary ? primaryFill
            : (active ? FWColors.hover : FWColors.canvas)
        configuration.label
            .fwText(.label)
            .lineLimit(1)
            .foregroundStyle(enabled ? (primary ? FWColors.accentInk : FWColors.muted) : FWColors.disabledText)
            .padding(.horizontal, small ? FWSpacing.sm : FWSpacing.md)
            .frame(minHeight: small ? 28 : FWLayout.controlHeight)
            .background(enabled ? background : FWColors.disabledBg, in: shape)
            .overlay(shape.strokeBorder(primary && enabled ? Color.clear : FWColors.lighterBorder))
            .contentShape(shape)
            .fwFocusRing(focused)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.14), value: hovering)
    }
}

extension ButtonStyle where Self == FWButtonStyle {
    static var fwPrimary: Self { Self(primary: true) }
    static var fwSecondary: Self { Self(primary: false) }
}

struct FWSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: FWSpacing.md) {
                configuration.label
                    .fwText(.cardTitle)
                    .foregroundStyle(enabled ? FWColors.ink : FWColors.quiet)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Capsule()
                    .fill(configuration.isOn ? FWColors.accent : FWColors.switchOff)
                    .frame(width: 36, height: 20)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 14, height: 14).padding(3)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: configuration.isOn)
            }
            .frame(minHeight: FWLayout.controlHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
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
    @FocusState private var focused: Value?
    @State private var hovered: Value?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let selected = selection == option.value
                Button { selection = option.value } label: {
                    Text(option.label)
                        .fwText(.label)
                        .lineLimit(1)
                        .foregroundStyle(selected ? FWColors.ink : FWColors.muted)
                        .padding(.horizontal, FWSpacing.sm)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .background(selected ? FWColors.selectedTab : (hovered == option.value ? FWColors.hover : Color.clear),
                                    in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? FWColors.border : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focused, equals: option.value)
                .fwFocusRing(focused == option.value)
                .onHover { inside in hovered = inside ? option.value : nil }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 3)
        .frame(height: FWLayout.controlHeight)
        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
        .animation(.easeOut(duration: 0.14), value: selection)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .home, .end]) { key in
            guard let current = options.firstIndex(where: { $0.value == (focused ?? selection) }) else { return .ignored }
            let next: Int
            switch key.key {
            case .home: next = 0
            case .end: next = options.count - 1
            default: next = (current + (key.key == .leftArrow ? -1 : 1) + options.count) % options.count
            }
            focused = options[next].value
            selection = options[next].value
            return .handled
        }
    }
}

extension View {
    func fwFocusRing(_ focused: Bool) -> some View {
        focusEffectDisabled()
            .overlay(RoundedRectangle(cornerRadius: FWRadius.control)
                .strokeBorder(focused ? FWColors.focus : Color.clear, lineWidth: 2)
                .allowsHitTesting(false))
    }
}
