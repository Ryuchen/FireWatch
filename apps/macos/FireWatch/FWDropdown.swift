import SwiftUI

struct FWDropdownOption<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var id: Value { value }
}

struct FWDropdown<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [FWDropdownOption<Value>]
    var placeholder: String = "请选择"
    var minWidth: CGFloat = 120
    var arrowEdge: Edge = .bottom
    var compact: Bool = false
    var fillWidth: Bool = false
    var compactIcon: String? = nil
    @State private var open = false

    private var selectedLabel: String {
        options.first(where: { $0.value == selection })?.label ?? placeholder
    }

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: fillWidth ? 8 : (compact ? 2 : FWSpacing.md)) {
                if !compact {
                    Text(selectedLabel)
                        .font(FWTypography.body)
                        .foregroundStyle(FWColors.ink)
                        .lineLimit(1)
                    if fillWidth { Spacer(minLength: 4) }
                } else if let compactIcon {
                    FWIcon(compactIcon, size: 16)
                        .foregroundStyle(FWColors.navMuted)
                }
                FWIcon("lucide-chevron-down", size: compact ? 10 : (fillWidth ? 14 : 12))
                    .foregroundStyle(FWColors.muted)
            }
            .padding(.horizontal, compact ? 4 : (fillWidth ? 10 : FWSpacing.md))
            .padding(.vertical, 8)
            .fixedSize(horizontal: !fillWidth, vertical: false)
            .frame(minWidth: compact ? 0 : (fillWidth ? 0 : minWidth), minHeight: (fillWidth || compact) ? 36 : nil)
            .frame(maxWidth: fillWidth ? .infinity : nil, alignment: .leading)
            .background(fillWidth ? FWColors.panel : FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.control).stroke(fillWidth ? FWColors.border : FWColors.lighterBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .contentShape(RoundedRectangle(cornerRadius: FWRadius.control))
        .popover(isPresented: $open, arrowEdge: arrowEdge) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(options) { option in
                    let isSelected = option.value == selection
                    Button {
                        selection = option.value
                        open = false
                    } label: {
                        HStack(spacing: FWSpacing.sm) {
                            Text(option.label)
                                .font(FWTypography.body)
                                .foregroundStyle(isSelected ? FWColors.accent : FWColors.ink)
                            Spacer()
                            if isSelected {
                                FWIcon("lucide-check", size: 12)
                                    .foregroundStyle(FWColors.accent)
                            }
                        }
                        .padding(.horizontal, FWSpacing.md)
                        .padding(.vertical, 8)
                        .frame(minWidth: 180, alignment: .leading)
                        .background(isSelected ? FWColors.accentDim : Color.clear,
                                    in: RoundedRectangle(cornerRadius: FWRadius.control - 2))
                        .contentShape(RoundedRectangle(cornerRadius: FWRadius.control - 2))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(FWSpacing.sm)
        }
    }
}
