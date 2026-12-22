import SwiftUI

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
}

enum FWColors {
    static let up = Color(red: 0.85, green: 0.23, blue: 0.33)
    static let down = Color(red: 0.07, green: 0.61, blue: 0.45)
    static let signal = Color(red: 1, green: 0.75, blue: 0.36)
    static let chart = Color(red: 0.15, green: 0.46, blue: 0.79)
    static let benchmark = Color(red: 0.53, green: 0.38, blue: 0.67)
}

enum FWLayout {
    static let sidebarWidth: CGFloat = 204
    static let rightColumnWidth: CGFloat = 320
    static let contentMaxWidth: CGFloat = 1200
    static let marketPickerWidth: CGFloat = 520
}

enum FWTypography {
    static let pageTitle = Font.system(size: 22, weight: .semibold, design: .default)
    static let pageSubtitle = Font.system(size: 13, weight: .regular, design: .default)
    static let cardTitle = Font.system(size: 15, weight: .semibold, design: .default)
    static let cardSubtitle = Font.system(size: 11, weight: .regular, design: .default)
    static let body = Font.system(size: 13, weight: .regular, design: .default)
    static let bodySemibold = Font.system(size: 13, weight: .semibold, design: .default)
    static let caption = Font.system(size: 11, weight: .regular, design: .default)
    static let captionMedium = Font.system(size: 11, weight: .medium, design: .default)
    static let metricValue = Font.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit()
    static let metricLabel = Font.system(size: 11, weight: .medium, design: .default)
}
