import SwiftUI
import XCTest
@testable import FireWatch

final class FWTableTests: XCTestCase {
    @MainActor
    func testSortableMarketHeadersUseUnderlyingValues() throws {
        let model = AppModel(clientID: "test-sort")
        let equity = EquityIndexObservatoryView(model: model, sharedStamp: false)
        func check<Row>(_ columns: [FWTableColumn<Row>]) {
            for column in columns where column.sortType != nil {
                XCTAssertNotNil(column.sortValue, column.id)
            }
        }
        check(equity.watchlistColumns)
        check(equity.boardColumns)
        check(equity.boardMemberColumns)
        for type in ["etf", "futures"] {
            check(AssetListTabView(model: model, assetClass: type, categories: [], tabLabel: type).columns)
        }
        check(CommodityObservatoryView(model: model).columns)
        let crypto = CryptoObservatoryView(model: model).columns
        check(crypto)
        let row = try JSONDecoder().decode(AssetListRowDTO.self, from: Data(#"{"symbol":"A","price":0.0042}"#.utf8))
        guard case .number(let raw) = crypto.first(where: { $0.id == "price" })?.sortValue?(row) else {
            return XCTFail("最新价缺少可比较的数值")
        }
        XCTAssertEqual(raw, 0.0042)
    }

    @MainActor
    func testLoadingPlaceholderFitsNarrowTwoColumnTable() {
        let columns: [FWTableColumn<FWTableJSONRow>] = [
            .text("name", "证券", width: .fixed(150), { $0.id }),
            .number("price", "报价", width: .fixed(90), { $0.id })
        ]
        let table = FWDataTable(columns: columns, rows: [], loading: true)
        let view = NSHostingView(rootView: table.frame(width: 240))
        let size = view.fittingSize
        XCTAssertEqual(size.width, 240, accuracy: 1)
        XCTAssertGreaterThan(size.height, 160)
    }

    func testNextTableContainerWidthConvergesUnderJitter() {
        var width: CGFloat = 0
        width = nextTableContainerWidth(previous: width, candidate: 1118.4)
        XCTAssertEqual(width, 1118, accuracy: 0.001)
        for candidate in [1118.6, 1118.2, 1117.7, 1118.5, 1117.8] {
            let next = nextTableContainerWidth(previous: width, candidate: candidate)
            XCTAssertEqual(next, width, accuracy: 0.001)
            width = next
        }
        XCTAssertEqual(nextTableContainerWidth(previous: width, candidate: .nan), width)
        XCTAssertEqual(nextTableContainerWidth(previous: width, candidate: 1200), 1200, accuracy: 0.001)
    }
    func testResolveColumnWidthsKeepsFixedAndDistributesFlexByWeight() {
        let specs = [
            FWTableColumnSpec(id: "a", title: "A", width: .fixed(100), alignment: .leading),
            FWTableColumnSpec(id: "b", title: "B", width: .flex(min: 50, weight: 2), alignment: .trailing),
            FWTableColumnSpec(id: "c", title: "C", width: .flex(min: 50, weight: 1), alignment: .leading),
        ]
        let widths = resolveTableColumnWidths(specs: specs, availableWidth: 400)
        XCTAssertEqual(widths[0], 100, accuracy: 0.01)
        // Reserved fixed(100) + minimums(50+50) = 200; remaining 200 split 2:1 → 133.33 / 66.67 on top of the minimums.
        XCTAssertEqual(widths[1], 183.33, accuracy: 0.01)
        XCTAssertEqual(widths[2], 116.67, accuracy: 0.01)
    }

    func testResolveColumnWidthsKeepsMinimumsWhenSpaceIsInsufficient() {
        let specs = [
            FWTableColumnSpec(id: "a", title: "A", width: .fixed(300), alignment: .leading),
            FWTableColumnSpec(id: "b", title: "B", width: .flex(min: 200, weight: 1), alignment: .leading),
        ]
        let widths = resolveTableColumnWidths(specs: specs, availableWidth: 100)
        XCTAssertEqual(widths[0], 300, accuracy: 0.01)
        XCTAssertEqual(widths[1], 200, accuracy: 0.01)
        XCTAssertEqual(tableMinimumWidth(specs: specs), 500, accuracy: 0.01)
        XCTAssertEqual(resolveTableColumnWidths(specs: specs, availableWidth: 100).reduce(0, +), tableMinimumWidth(specs: specs), accuracy: 0.01)
    }

    func testNextSortStateCyclesThroughThreeStates() {
        let textColumn = FWTableColumnSpec(id: "name", title: "名称", width: .flex(min: 100), alignment: .leading)
        let numberColumn = FWTableColumnSpec(id: "price", title: "价格", width: .flex(min: 100), alignment: .trailing)
        // First click on a new column uses the type's default direction.
        XCTAssertEqual(nextTableSortState(currentKey: nil, currentAscending: true, column: textColumn, sortType: .text).key, "name")
        XCTAssertEqual(nextTableSortState(currentKey: nil, currentAscending: true, column: textColumn, sortType: .text).ascending, true)
        XCTAssertEqual(nextTableSortState(currentKey: nil, currentAscending: true, column: numberColumn, sortType: .number).ascending, false)
        // Second click on the same column flips direction.
        XCTAssertEqual(nextTableSortState(currentKey: "name", currentAscending: true, column: textColumn, sortType: .text).ascending, false)
        // Third click clears sorting.
        XCTAssertNil(nextTableSortState(currentKey: "name", currentAscending: false, column: textColumn, sortType: .text).key)
    }

    func testCompareSortValuesPutsMissingLastInBothDirections() {
        let missing = FWTableSortValue.none
        let text = FWTableSortValue.text("abc")
        XCTAssertEqual(compareTableSortValues(missing, text, ascending: true), .orderedDescending)
        XCTAssertEqual(compareTableSortValues(text, missing, ascending: true), .orderedAscending)
        XCTAssertEqual(compareTableSortValues(missing, text, ascending: false), .orderedDescending)
        XCTAssertEqual(compareTableSortValues(text, missing, ascending: false), .orderedAscending)
        XCTAssertEqual(compareTableSortValues(missing, missing, ascending: false), .orderedSame)
    }

    func testCompareSortValuesHandlesNumbersAndEquality() {
        XCTAssertEqual(compareTableSortValues(.number(1), .number(2), ascending: true), .orderedAscending)
        XCTAssertEqual(compareTableSortValues(.number(2), .number(1), ascending: true), .orderedDescending)
        XCTAssertEqual(compareTableSortValues(.number(1), .number(2), ascending: false), .orderedDescending)
        XCTAssertEqual(compareTableSortValues(.number(1), .number(1), ascending: false), .orderedSame)
    }

    func testSortArrowOpacitiesReflectDirection() {
        let asc = sortArrowOpacities(sortKey: "price", currentColumnKey: "price", ascending: true)
        XCTAssertEqual(asc.0, 1.0); XCTAssertEqual(asc.1, 0.2); XCTAssertEqual(asc.2, true)
        let desc = sortArrowOpacities(sortKey: "price", currentColumnKey: "price", ascending: false)
        XCTAssertEqual(desc.0, 0.2); XCTAssertEqual(desc.1, 1.0); XCTAssertEqual(desc.2, true)
        let none = sortArrowOpacities(sortKey: nil, currentColumnKey: "price", ascending: true)
        XCTAssertEqual(none.0, 1.0); XCTAssertEqual(none.1, 1.0); XCTAssertEqual(none.2, false)
        let other = sortArrowOpacities(sortKey: "name", currentColumnKey: "price", ascending: true)
        XCTAssertEqual(other.0, 1.0); XCTAssertEqual(other.1, 1.0); XCTAssertEqual(other.2, false)
    }

    func testSortedTableRowsIsStableForEqualValues() {
        struct Item: Identifiable { let id: Int; let score: Double }
        let rows = [Item(id: 1, score: 5), Item(id: 2, score: 5), Item(id: 3, score: 9), Item(id: 4, score: 5)]
        let sorted = sortedTableRows(rows, sortKey: "score", ascending: true) { .number($0.score) }
        XCTAssertEqual(sorted.map(\.id), [1, 2, 4, 3])
        let unsorted = sortedTableRows(rows, sortKey: nil, ascending: true) { .number($0.score) }
        XCTAssertEqual(unsorted.map(\.id), [1, 2, 3, 4])
    }

    func testJSONTableColumnsRenderSignedToneFromNumber() {
        let columns = fwJSONTableColumns([(key: "delta", title: "变动", numeric: true, signed: true)])
        XCTAssertEqual(columns.count, 1)
        XCTAssertEqual(columns.first?.id, "delta")
        XCTAssertEqual(columns.first?.alignment, .trailing)
    }
}
