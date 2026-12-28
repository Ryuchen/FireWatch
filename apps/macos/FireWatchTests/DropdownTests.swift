import XCTest
@testable import FireWatch

final class DropdownTests: XCTestCase {
    func testSelectedLabelMatchesOrUsesPlaceholder() {
        let opts = [FWDropdownOption(value: "a", label: "甲策略"), FWDropdownOption(value: "b", label: "乙策略")]
        XCTAssertEqual(dropdownSelectedLabel(selection: "b", options: opts, placeholder: "请选择"), "乙策略")
        XCTAssertEqual(dropdownSelectedLabel(selection: "missing", options: opts, placeholder: "请选择"), "请选择")
    }

    func testNextIndexWrapsInBothDirections() {
        XCTAssertEqual(dropdownNextIndex(current: 2, delta: 1, count: 3), 0)
        XCTAssertEqual(dropdownNextIndex(current: 0, delta: -1, count: 3), 2)
        XCTAssertEqual(dropdownNextIndex(current: 1, delta: -1, count: 3), 0)
        XCTAssertEqual(dropdownNextIndex(current: 0, delta: 1, count: 0), 0)
    }

    func testPopoverWidthRespectsMinMax() {
        // Narrow trigger (120) with short label expands at least to 160px (10rem).
        let narrow = dropdownPopoverWidth(triggerWidth: 120, maxTextWidth: 40, viewportWidth: 1440)
        XCTAssertEqual(narrow, 160, accuracy: 0.01)
        // Trigger 260 with moderate label stays >= trigger width.
        let mid = dropdownPopoverWidth(triggerWidth: 260, maxTextWidth: 80, viewportWidth: 1440)
        XCTAssertGreaterThanOrEqual(mid, 260)
        // Very long option text is capped at max(480, triggerWidth) = 480 on 120 trigger.
        let wideContent = dropdownPopoverWidth(triggerWidth: 120, maxTextWidth: 2000, viewportWidth: 1440)
        XCTAssertEqual(wideContent, 480, accuracy: 0.01)
        // Wide trigger (>480) never produces narrower popover than trigger.
        let wideTrigger = dropdownPopoverWidth(triggerWidth: 620, maxTextWidth: 40, viewportWidth: 1440)
        XCTAssertGreaterThanOrEqual(wideTrigger, 620)
    }

    func testRowHeightMinimum32AndMultilineExpansion() {
        XCTAssertEqual(dropdownRowHeight(label: "甲", maxTextWidth: 200), 32, accuracy: 0.01)
        XCTAssertEqual(dropdownRowHeight(label: "策略 A\n参数 2026", maxTextWidth: 200), 52, accuracy: 0.01)
        let longText = String(repeating: "很长的中文策略参数标签", count: 6)
        XCTAssertGreaterThan(dropdownRowHeight(label: longText, maxTextWidth: 120), 32)
    }

    func testPopoverIncludesFourPointsOfPaddingAndScrollsLongLists() {
        let labels = ["人民币", "港币", "美元"]
        XCTAssertEqual(dropdownPopoverHeight(labels: labels, maxTextWidth: 160, viewportHeight: 900), 104)
        XCTAssertLessThanOrEqual(dropdownPopoverHeight(labels: Array(repeating: "选项", count: 50),
                                                       maxTextWidth: 160, viewportHeight: 600), 348)
    }

    func testPanelOriginBelowFlipAboveAndHorizontalClamp() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let card = CGSize(width: 200, height: 200)
        let normal = dropdownPanelOrigin(anchor: CGRect(x: 100, y: 500, width: 200, height: 38), cardSize: card, visibleFrame: visible, preferAbove: false)
        XCTAssertEqual(normal.x, 100, accuracy: 0.01)
        XCTAssertEqual(normal.y, 292, accuracy: 0.01) // 500 - 8 gap - 200 card height

        let nearBottom = dropdownPanelOrigin(anchor: CGRect(x: 100, y: 40, width: 200, height: 38), cardSize: card, visibleFrame: visible, preferAbove: false)
        XCTAssertEqual(nearBottom.y, 86, accuracy: 0.01) // flipped above: 40 + 38 + 8

        let preferAbove = dropdownPanelOrigin(anchor: CGRect(x: 100, y: 500, width: 200, height: 38), cardSize: card, visibleFrame: visible, preferAbove: true)
        XCTAssertEqual(preferAbove.y, 546, accuracy: 0.01)

        let nearRight = dropdownPanelOrigin(anchor: CGRect(x: 1300, y: 500, width: 100, height: 38), cardSize: card, visibleFrame: visible, preferAbove: false)
        XCTAssertEqual(nearRight.x, 1440 - 200 - 8, accuracy: 0.01)

        let nearLeft = dropdownPanelOrigin(anchor: CGRect(x: 2, y: 500, width: 100, height: 38), cardSize: card, visibleFrame: visible, preferAbove: false)
        XCTAssertEqual(nearLeft.x, 8, accuracy: 0.01)
    }
}
