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
    static let control: CGFloat = 6
    static let card: CGFloat = 8
    static let sheet: CGFloat = 12
    static let pill: CGFloat = 6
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
    static let accentDown = fwDynamicColor("#393e9c", "#4b50ba")
    static let switchOff = fwDynamicColor("#7a7f8b", "#6e7280")
    static let focus = fwDynamicColor("#5054bd", "#a7acff")
    static let disabledText = fwDynamicColor("#5b606d", "#b0b2be")
    static let disabledBg = fwDynamicColor("#edeef2", "#303137")
    static let fieldLine = fwDynamicColor("#808490", "#868996")
    static let research = fwDynamicColor("#255dac", "#98c5ff")
    static let researchBg = fwDynamicColor("#ebf4ff", "#1e324e")
    static let errorText = fwDynamicColor("#a9253b", "#ff99a3")
    static let errorBg = fwDynamicColor("#fff0f2", "#43272c")
    static let series3 = fwDynamicColor("#187c86", "#68cfdb")
    static let series4 = fwDynamicColor("#8660aa", "#c1a6dd")

    static let accent = fwDynamicColor("#5054bd", "#5e62cc")
    static let accentHover = fwDynamicColor("#454aae", "#6064cd")
    static let accentInk = Color.white
    static let accentText = fwDynamicColor("#494db1", "#b7baff")
    static let accentDim = fwDynamicColor("#ecedff", "#303457")

    static let canvas = fwDynamicColor("#ffffff", "#18191c")
    static let panel = fwDynamicColor("#ffffff", "#25262b")
    static let inset = fwDynamicColor("#f5f6f8", "#222328")
    static let hover = fwDynamicColor("#eeeff2", "#2c2d34")
    static let track = fwDynamicColor("#e4e5eb", "#383a43")
    static let border = fwDynamicColor("#e5e7eb", "#303137")
    static let lighterBorder = fwDynamicColor("#d4d7de", "#41434b")

    static let ink = fwDynamicColor("#202128", "#e9e9ed")
    static let muted = fwDynamicColor("#474b55", "#c7c8d0")
    static let quiet = fwDynamicColor("#646874", "#a0a2ae")

    static let navSurface = fwDynamicColor("#f8f9fb", "#121316")
    static let navSelected = fwDynamicColor("#e7e8ee", "#303137")
    static let navLine = border
    static let navMuted = muted
    static let selectedTab = fwDynamicColor("#ffffff", "#36373e")

    static let up = fwDynamicColor("#d83b50", "#ff808c")
    static let down = fwDynamicColor("#11936a", "#55d4ae")
    static let upText = fwDynamicColor("#b32842", "#ff8b97")
    static let downText = fwDynamicColor("#087252", "#6cdcb6")
    static let warning = fwDynamicColor("#bf6618", "#ffb26b")
    static let warningText = fwDynamicColor("#88480e", "#ffb978")
    static let chart = fwDynamicColor("#585dbc", "#a5a9ff")
    static func change(_ value: Double?) -> Color {
        guard let value, value.isFinite else { return quiet }
        return value > 0 ? upText : (value < 0 ? downText : ink)
    }

    static let benchmark = fwDynamicColor("#94600d", "#f3c075")
    static let connected = fwDynamicColor("#12694e", "#7ed9b5")
    static let scrim = fwDynamicColor("#0a0a0a", "#000000", lightAlpha: 0.32, darkAlpha: 0.62)
}

enum FWLayout {
    static let sidebarWidth: CGFloat = 208
    static let rightColumnWidth: CGFloat = 320
    static let contentMaxWidth: CGFloat = 1400
    static let navItemHeight: CGFloat = 36
    static let controlHeight: CGFloat = 32
    static let cardPadding: CGFloat = 16
}

extension Bundle {
    static var fireWatch: Bundle {
        #if SWIFT_PACKAGE
        .module
        #else
        .main
        #endif
    }
}

struct FWTypography {
    private static let register: Void = {
        for face in ["MiSans-Regular", "MiSans-Medium", "MiSans-Semibold"] {
            guard let url = Bundle.fireWatch.url(forResource: face, withExtension: "ttf") else {
                NSLog("找不到字体资源 %@", face)
                continue
            }
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error),
               let failure = error?.takeRetainedValue(),
               CFErrorGetCode(failure) != CTFontManagerError.alreadyRegistered.rawValue {
                NSLog("字体注册失败 %@ %@", face, failure.localizedDescription)
            }
        }
    }()

    static func face(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        _ = register
        let suffix = weight == .semibold ? "Semibold" : (weight == .medium ? "Medium" : "Regular")
        return NSFont(name: "MiSans-\(suffix)", size: size) ?? .systemFont(ofSize: size, weight: weight)
    }

    let font: Font
    let lineHeight: CGFloat
    let extraLeading: CGFloat

    private init(_ size: CGFloat, _ height: CGFloat, _ weight: NSFont.Weight = .regular, code: Bool = false) {
        let face = code ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : Self.face(size, weight)
        lineHeight = height
        font = Font(face)
        extraLeading = max(0, height - NSLayoutManager().defaultLineHeight(for: face))
    }

    static let pageTitle = FWTypography(18, 26, .semibold)
    static let sectionTitle = FWTypography(16, 24, .semibold)
    static let cardTitle = FWTypography(14, 22, .medium)
    static let body = FWTypography(14, 22)
    static let label = FWTypography(13, 20, .medium)
    static let detail = FWTypography(13, 20)
    static let caption = FWTypography(12, 18)
    static let code = FWTypography(13, 20, code: true)
}

extension View {
    nonisolated func fwText(_ style: FWTypography) -> some View {
        font(style.font).lineSpacing(style.extraLeading)
    }
}
