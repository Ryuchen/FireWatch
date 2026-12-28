import SwiftUI
import XCTest
@testable import FireWatch

final class ThemeTests: XCTestCase {
    func testBundledTypeFacesMatchTheNativeTextStyles() throws {
        for face in ["MiSans-Regular", "MiSans-Medium", "MiSans-Semibold"] {
            let url = try XCTUnwrap(Bundle.fireWatch.url(forResource: face, withExtension: "ttf"))
            let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]
            let descriptor = try XCTUnwrap(descriptors?.first)
            XCTAssertEqual(CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String, face)
        }
        XCTAssertEqual(FWTypography.face(14).fontName, "MiSans-Regular")
        XCTAssertEqual(FWTypography.face(14, .medium).fontName, "MiSans-Medium")
        XCTAssertEqual(FWTypography.face(18, .semibold).fontName, "MiSans-Semibold")
    }

    @MainActor func testMixedScriptBaselineSpacing() {
        for (style, height) in [(FWTypography.pageTitle, 26), (.sectionTitle, 24), (.cardTitle, 22),
                                (.body, 22), (.label, 20), (.detail, 20), (.caption, 18), (.code, 20)] {
            func measured(_ lines: Int) -> CGFloat {
                let text = Array(repeating: "行情 FireWatch 2026 · 80% gj", count: lines).joined(separator: "\n")
                return NSHostingView(rootView: Text(text).fwText(style).fixedSize()).fittingSize.height
            }
            XCTAssertEqual(measured(4) - measured(1), CGFloat(3 * height), accuracy: 0.5)
        }
    }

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
        XCTAssertEqual(resolve(FWColors.canvas, dark), "#18191c")
        XCTAssertEqual(resolve(FWColors.panel, light), "#ffffff")
        XCTAssertEqual(resolve(FWColors.panel, dark), "#25262b")
        XCTAssertEqual(resolve(FWColors.ink, light), "#202128")
        XCTAssertEqual(resolve(FWColors.ink, dark), "#e9e9ed")
        XCTAssertEqual(resolve(FWColors.navSurface, dark), "#121316")
        XCTAssertEqual(resolve(FWColors.muted, light), "#474b55")
        XCTAssertEqual(resolve(FWColors.muted, dark), "#c7c8d0")
        XCTAssertEqual(resolve(FWColors.quiet, light), "#646874")
        XCTAssertEqual(resolve(FWColors.quiet, dark), "#a0a2ae")
    }
}
