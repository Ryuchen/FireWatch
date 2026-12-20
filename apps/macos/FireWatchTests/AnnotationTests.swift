import XCTest
@testable import FireWatch

final class AnnotationTests: XCTestCase {
    let store = AnnotationStore()

    override func setUp() {
        super.setUp()
        store.removeAll(for: "test-account")
    }

    override func tearDown() {
        store.removeAll(for: "test-account")
        super.tearDown()
    }

    func testValidatesPoint() {
        XCTAssertTrue(AnnotationStore.validPoint(AnnotationPoint(time: "2024-01-02", price: 10)))
        XCTAssertTrue(AnnotationStore.validPoint(AnnotationPoint(time: "2024-01-02T09:30:00", price: 0)))
        XCTAssertFalse(AnnotationStore.validPoint(AnnotationPoint(time: "2024-1-2", price: 10)))
        XCTAssertFalse(AnnotationStore.validPoint(AnnotationPoint(time: "2024-01-02", price: -1)))
    }

    func testShapeValidation() {
        let a = AnnotationPoint(time: "2024-01-01", price: 10)
        let b = AnnotationPoint(time: "2024-01-02", price: 12)
        XCTAssertNotNil(AnnotationStore.shape(kind: .line, start: a, end: b))
        XCTAssertNotNil(AnnotationStore.shape(kind: .rectangle, start: a, end: b))
        XCTAssertNil(AnnotationStore.shape(kind: .rectangle, start: a, end: a))
        XCTAssertNil(AnnotationStore.shape(kind: .line, start: a, end: a))
    }

    func testStoreRoundTrip() {
        let annotation = ChartAnnotation(kind: .line, start: AnnotationPoint(time: "2024-01-01", price: 10), end: AnnotationPoint(time: "2024-01-02", price: 12))
        store.add(annotation, account: "test-account", symbol: "sh600519", period: "day", adjustment: "qfq")
        let loaded = store.annotations(account: "test-account", symbol: "sh600519", period: "day", adjustment: "qfq")
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].kind, .line)
        XCTAssertEqual(loaded[0].start.price, 10)

        var otherMarket = store.annotations(account: "test-account", symbol: "sh600519", period: "day", adjustment: "raw")
        XCTAssertTrue(otherMarket.isEmpty)
        otherMarket = store.annotations(account: "other", symbol: "sh600519", period: "day", adjustment: "qfq")
        XCTAssertTrue(otherMarket.isEmpty)
    }

    func testDeleteAndClear() {
        let a = ChartAnnotation(kind: .rectangle, start: AnnotationPoint(time: "2024-01-01", price: 10), end: AnnotationPoint(time: "2024-01-02", price: 12))
        let b = ChartAnnotation(kind: .line, start: AnnotationPoint(time: "2024-01-03", price: 11), end: AnnotationPoint(time: "2024-01-04", price: 13))
        store.add(a, account: "test-account", symbol: "sh600519", period: "day", adjustment: "qfq")
        store.add(b, account: "test-account", symbol: "sh600519", period: "day", adjustment: "qfq")
        store.delete(id: a.id, account: "test-account", symbol: "sh600519", period: "day", adjustment: "qfq")
        XCTAssertEqual(store.annotations(account: "test-account", symbol: "sh600519", period: "day", adjustment: "qfq").count, 1)
        store.save([], account: "test-account", symbol: "sh600519", period: "day", adjustment: "qfq")
        XCTAssertTrue(store.annotations(account: "test-account", symbol: "sh600519", period: "day", adjustment: "qfq").isEmpty)
    }

    func testHitDetection() {
        let shapes = [
            ChartAnnotation(kind: .line, start: AnnotationPoint(time: "2024-01-01", price: 10), end: AnnotationPoint(time: "2024-01-02", price: 10)),
            ChartAnnotation(kind: .rectangle, start: AnnotationPoint(time: "2024-01-03", price: 9), end: AnnotationPoint(time: "2024-01-04", price: 11)),
        ]
        let project: (String, Double) -> CGPoint = { time, price in
            let day = Int(time.suffix(2)) ?? 0
            return CGPoint(x: CGFloat(day * 10), y: CGFloat(100 - price * 5))
        }
        let lineHit = AnnotationStore.hit(shapes: shapes, selected: nil, x: 15, y: 50, project: project)
        XCTAssertEqual(lineHit?.index, 0)
        let rectHit = AnnotationStore.hit(shapes: shapes, selected: nil, x: 35, y: 50, project: project)
        XCTAssertEqual(rectHit?.index, 1)
        let miss = AnnotationStore.hit(shapes: shapes, selected: nil, x: 5, y: 5, project: project, tolerance: 2)
        XCTAssertNil(miss)
    }
}
