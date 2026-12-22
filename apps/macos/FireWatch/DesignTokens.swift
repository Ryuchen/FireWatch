import SwiftUI
import AppKit

extension Color {
    init(hex: String, opacity: Double = 1.0) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r, g, b: UInt64
        switch hex.count {
        case 3:
            (r, g, b) = ((int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        default:
            (r, g, b) = (int >> 16, int >> 8 & 0xFF, int & 0xFF)
        }
        self.init(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: opacity)
    }
}

enum FWSpacing {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let xxxl: CGFloat = 32
}

enum FWRadius {
    static let control: CGFloat = 8
    static let card: CGFloat = 16
    static let sheet: CGFloat = 20
    static let pill: CGFloat = 8
}

private func fwDynamicColor(_ lightHex: String, _ darkHex: String, lightAlpha: CGFloat = 1.0, darkAlpha: CGFloat = 1.0) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(fwHex: dark ? darkHex : lightHex, alpha: dark ? darkAlpha : lightAlpha)
    })
}

extension NSColor {
    convenience init(fwHex: String, alpha: CGFloat = 1.0) {
        let cleaned = fwHex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r, g, b: UInt64
        if cleaned.count == 3 {
            (r, g, b) = ((value >> 8) * 17, ((value >> 4) & 0xF) * 17, (value & 0xF) * 17)
        } else {
            (r, g, b) = (value >> 16, (value >> 8) & 0xFF, value & 0xFF)
        }
        self.init(srgbRed: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: alpha)
    }
}

enum FWTheme {
    static let storageKey = "fw-theme"
    static let modes = ["system", "light", "dark"]

    static func normalize(_ raw: String) -> String { modes.contains(raw) ? raw : "system" }

    static func next(_ raw: String) -> String {
        let current = normalize(raw)
        let index = modes.firstIndex(of: current) ?? 0
        return modes[(index + 1) % modes.count]
    }

    static func label(_ raw: String) -> String {
        switch normalize(raw) {
        case "light": return "浅色"
        case "dark": return "深色"
        default: return "跟随系统"
        }
    }

    static func symbol(_ raw: String) -> String {
        switch normalize(raw) {
        case "light": return "sun.max"
        case "dark": return "moon"
        default: return "circle.lefthalf.filled"
        }
    }

    static func colorScheme(_ raw: String) -> ColorScheme? {
        switch normalize(raw) {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    @MainActor static func applyAppKitAppearance(_ raw: String) {
        switch normalize(raw) {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }
}

enum FWColors {
    static let brandInk = Color(hex: "#153d64")
    static let brandBlue = Color(hex: "#0062c7")
    static let signal = Color(hex: "#ffbf5d")

    static let accent = fwDynamicColor("#0062c7", "#51a2ff")
    static let accentHover = fwDynamicColor("#004fa6", "#8ec5ff")
    static let accentInk = fwDynamicColor("#ffffff", "#0a0a0a")
    static let accentText = fwDynamicColor("#0054ab", "#8ec5ff")
    static let accentDim = fwDynamicColor("#eff6ff", "#1f2b38")

    static let canvas = fwDynamicColor("#ffffff", "#0a0a0a")
    static let panel = fwDynamicColor("#ffffff", "#171717")
    static let inset = fwDynamicColor("#f5f5f5", "#262626")
    static let hover = fwDynamicColor("#ebebeb", "#303030")
    static let track = fwDynamicColor("#e5e5e5", "#333333")

    static let border = fwDynamicColor("#e5e5e5", "#ffffff", darkAlpha: 0.10)
    static let lighterBorder = fwDynamicColor("#d4d4d4", "#ffffff", darkAlpha: 0.16)

    static let ink = fwDynamicColor("#0a0a0a", "#fafafa")
    static let muted = fwDynamicColor("#525252", "#a1a1a1")
    static let quiet = fwDynamicColor("#6b6b6b", "#949494")

    static let navSurface = fwDynamicColor("#fafafa", "#171717")
    static let navRaised = fwDynamicColor("#ffffff", "#262626")
    static let navSelected = fwDynamicColor("#eff6ff", "#1f2b38")
    static let navLine = fwDynamicColor("#e5e5e5", "#ffffff", darkAlpha: 0.10)
    static let navHover = fwDynamicColor("#f0f0f0", "#262626")
    static let navMuted = fwDynamicColor("#525252", "#a1a1a1")

    static let up = fwDynamicColor("#d93a55", "#ff7d8c")
    static let down = fwDynamicColor("#119c72", "#7ee8c0")
    static let upText = fwDynamicColor("#b02a40", "#ff7d8c")
    static let downText = fwDynamicColor("#0a7355", "#7ee8c0")
    static let warning = fwDynamicColor("#d6731e", "#ffb26b")
    static let warningText = fwDynamicColor("#9d5312", "#ffb26b")
    static let chart = fwDynamicColor("#0062c7", "#51a2ff")
    static let benchmark = fwDynamicColor("#8660aa", "#c1a6dd")
    static let connected = fwDynamicColor("#187856", "#73cfad")
    static let scrim = fwDynamicColor("#0a0a0a", "#000000", lightAlpha: 0.32, darkAlpha: 0.62)
}

enum FWLayout {
    static let sidebarWidth: CGFloat = 212
    static let rightColumnWidth: CGFloat = 320
    static let contentMaxWidth: CGFloat = 1400
    static let marketPickerWidth: CGFloat = 520
    static let navItemHeight: CGFloat = 36
    static let controlHeight: CGFloat = 32
    static let cardPadding: CGFloat = 16
}

enum FWTypography {
    static let pageTitle = Font.system(size: 22, weight: .semibold, design: .default)
    static let pageSubtitle = Font.system(size: 13, weight: .regular, design: .default)
    static let sectionTitle = Font.system(size: 15, weight: .semibold, design: .default)
    static let cardTitle = Font.system(size: 14, weight: .semibold, design: .default)
    static let cardSubtitle = Font.system(size: 12, weight: .regular, design: .default)
    static let body = Font.system(size: 13, weight: .regular, design: .default)
    static let bodySemibold = Font.system(size: 13, weight: .semibold, design: .default)
    static let caption = Font.system(size: 12, weight: .regular, design: .default)
    static let captionMedium = Font.system(size: 12, weight: .medium, design: .default)
    static let metricValue = Font.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit()
    static let metricLabel = Font.system(size: 11, weight: .medium, design: .default)
}

enum FWShadow {
    static func card<V: View>(_ view: V) -> some View {
        view.shadow(color: Color.black.opacity(0.03), radius: 1.5, x: 0, y: 1)
            .shadow(color: Color.black.opacity(0.05), radius: 10, x: 0, y: 6)
    }
}
