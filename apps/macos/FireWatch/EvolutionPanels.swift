import SwiftUI

struct EvoPanel<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous).stroke(FWColors.border, lineWidth: 1))
    }
}

struct EvoSummaryCard: View {
    let icon: String
    let title: String
    let value: String
    let note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12)).foregroundStyle(FWColors.muted)
                Spacer(minLength: 0)
                FWIcon(icon, size: 16).foregroundStyle(FWColors.accent)
            }
            .frame(height: 16)
            Text(value).font(.system(size: 24, weight: .semibold)).monospacedDigit().foregroundStyle(FWColors.ink).lineLimit(1)
            Text(note).font(.system(size: 12)).foregroundStyle(FWColors.quiet).lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous).stroke(FWColors.border, lineWidth: 1))
    }
}

struct EvoBadge: View {
    let text: String
    var tone: String = "muted"

    private var color: Color {
        switch tone {
        case "accent": FWColors.accent
        case "down": FWColors.down
        case "warning": FWColors.warning
        case "up": FWColors.up
        default: FWColors.muted
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1)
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