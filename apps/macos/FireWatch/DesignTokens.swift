import SwiftUI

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
    static let card: CGFloat = 14
    static let sheet: CGFloat = 20
    static let pill: CGFloat = 6
}

enum FWColors {
    static let brandInk = Color(hex: "#153d64")
    static let brandBlue = Color(hex: "#0062c7")
    static let accent = Color(hex: "#0062c7")
    static let accentHover = Color(hex: "#004fa6")
    static let accentDim = Color(hex: "#e5effc")

    static let canvas = Color(hex: "#edf1f6")
    static let panel = Color.white.opacity(0.88)
    static let inset = Color(hex: "#f4f7fb").opacity(0.92)
    static let hover = Color(hex: "#e2e9f1")
    static let track = Color(hex: "#d3dae4")

    static let border = Color(hex: "#97a5b6").opacity(0.22)
    static let lighterBorder = Color(hex: "#8292a5").opacity(0.42)

    static let ink = Color(hex: "#191e26")
    static let muted = Color(hex: "#4e5867")
    static let quiet = Color(hex: "#687587")

    static let navSurface = Color(hex: "#ebf0f6").opacity(0.85)
    static let navRaised = Color.white.opacity(0.7)
    static let navSelected = Color(hex: "#d4e2f5")
    static let navLine = Color(hex: "#97a5b6").opacity(0.22)

    static let up = Color(hex: "#d93a55")
    static let down = Color(hex: "#119c72")
    static let signal = Color(hex: "#ffbf5d")
    static let chart = Color(hex: "#2775ca")
    static let benchmark = Color(hex: "#8660aa")
    static let warning = Color(hex: "#d6731e")
    static let connected = Color(hex: "#187856")
}

enum FWLayout {
    static let sidebarWidth: CGFloat = 212
    static let rightColumnWidth: CGFloat = 320
    static let contentMaxWidth: CGFloat = 1400
    static let marketPickerWidth: CGFloat = 520
    static let navItemHeight: CGFloat = 36
    static let controlHeight: CGFloat = 32
    static let cardPadding: CGFloat = 18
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
