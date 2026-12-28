import SwiftUI

struct EvoBadge: View {
    let text: String
    var tone: String = "muted"

    private var color: Color {
        switch tone {
        case "accent": FWColors.accentText
        case "down": FWColors.downText
        case "warning": FWColors.warningText
        case "up": FWColors.upText
        default: FWColors.muted
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).fwText(.label).lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: FWRadius.pill, style: .continuous))
        .foregroundStyle(color)
    }
}

struct EvoRoleEffortPicker: View {
    @State private var selection: String
    let onChange: (String) -> Void

    init(effort: String, onChange: @escaping (String) -> Void) {
        _selection = State(initialValue: effort)
        self.onChange = onChange
    }

    var body: some View {
        FWDropdown(
            selection: $selection,
            options: [
                FWDropdownOption(value: "", label: "默认强度"),
                FWDropdownOption(value: "low", label: "low"),
                FWDropdownOption(value: "medium", label: "medium"),
                FWDropdownOption(value: "high", label: "high"),
            ],
            minWidth: 108
        )
        .onChange(of: selection) { _, value in onChange(value) }
    }
}