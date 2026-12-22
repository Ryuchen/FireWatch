import SwiftUI
import XCTest
@testable import FireWatch

final class ThemeTests: XCTestCase {
    func testThemeModeCycleAndLabels() {
        XCTAssertEqual(FWTheme.normalize("invalid"), "system")
        XCTAssertEqual(FWTheme.next("system"), "light")
        XCTAssertEqual(FWTheme.next("light"), "dark")
        XCTAssertEqual(FWTheme.next("dark"), "system")
        XCTAssertEqual(FWTheme.label("light"), "浅色")
        XCTAssertEqual(FWTheme.label("dark"), "深色")
        XCTAssertEqual(FWTheme.label("system"), "跟随系统")
    }

    func testPreferredColorSchemeMapping() {
        XCTAssertEqual(FWTheme.colorScheme("light"), .light)
        XCTAssertEqual(FWTheme.colorScheme("dark"), .dark)
        XCTAssertNil(FWTheme.colorScheme("system"))
        XCTAssertNil(FWTheme.colorScheme("other"))
    }

    func testDynamicPaletteResolvesDistinctLightAndDarkValues() {
        let light = NSAppearance(named: .aqua)!
        let dark = NSAppearance(named: .darkAqua)!

        let resolve: (Color, NSAppearance) -> String = { color, appearance in
            var out: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                out = NSColor(color).usingColorSpace(.sRGB)
            }
            guard let c = out else { return "missing" }
            let r = Int((c.redComponent * 255).rounded())
            let g = Int((c.greenComponent * 255).rounded())
            let b = Int((c.blueComponent * 255).rounded())
            return String(format: "#%02x%02x%02x", r, g, b)
        }

        XCTAssertEqual(resolve(FWColors.canvas, light), "#ffffff")
        XCTAssertEqual(resolve(FWColors.canvas, dark), "#0a0a0a")
        XCTAssertEqual(resolve(FWColors.panel, light), "#ffffff")
        XCTAssertEqual(resolve(FWColors.panel, dark), "#171717")
        XCTAssertEqual(resolve(FWColors.ink, light), "#0a0a0a")
        XCTAssertEqual(resolve(FWColors.ink, dark), "#fafafa")
    }
}
