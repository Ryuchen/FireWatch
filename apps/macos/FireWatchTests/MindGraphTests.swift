import XCTest
@testable import FireWatch

final class MindGraphTests: XCTestCase {
    func testMindNodeKindLabelsMatchCatalog() {
        XCTAssertEqual(MindNodeKind.stock.label, "标的")
        XCTAssertEqual(MindNodeKind.run.label, "研究问答")
        XCTAssertEqual(MindNodeKind.thesis.label, "研究假设")
        XCTAssertEqual(MindNodeKind.evidence.label, "证据")
        XCTAssertEqual(MindNodeKind.risk.label, "风险")
        XCTAssertEqual(MindNodeKind.check.label, "验证事项")
    }

    func testEngineBuildsNodesFromStocksMessagesAndNotes() {
        let engine = MindGraphEngine(accountID: "test")
        let stocks = [WatchStock(symbol: "sh600519", name: "贵州茅台", sector: "白酒")]
        let messages = [
            ChatMessage(role: .user, text: "分析茅台 sh600519"),
            ChatMessage(role: .assistant, text: "sh600519 核心结论：需求稳健\n风险：批价波动"),
        ]
        let notes = [MindNote(parent: "sh600519", kind: "check", title: "验证渠道库存", status: "open")]
        engine.build(stocks: stocks, messages: messages, notes: notes)

        let nodeIDs = Array(engine.nodes.keys)

        XCTAssertTrue(nodeIDs.contains("stock:sh600519"))
        XCTAssertTrue(nodeIDs.contains(where: { (id: String) in id.hasPrefix("run:") }))
        XCTAssertTrue(nodeIDs.contains(where: { (id: String) in id.hasPrefix("excerpt:") && id.contains(":risk") }))
        XCTAssertTrue(nodeIDs.contains(notes[0].id.uuidString))

        let edges = engine.edges
        XCTAssertTrue(edges.contains(where: { $0.label == "研究标的" }))
        XCTAssertTrue(edges.contains(where: { $0.label == "指出风险" }))
        XCTAssertTrue(edges.contains(where: { $0.label == "关联笔记" }))
    }

    func testLayoutProducesFinitePositionsForAllNodes() {
        let engine = MindGraphEngine(accountID: "test-layout")
        let stocks = (0..<5).map { WatchStock(symbol: "sh60000\($0)", name: "股票\($0)", sector: "测试") }
        let messages = [
            ChatMessage(role: .assistant, text: "研究假设：板块轮动\n关键证据：放量突破"),
        ]
        engine.build(stocks: stocks, messages: messages, notes: [])
        engine.layout()

        XCTAssertEqual(engine.positions.count, engine.nodes.count)
        for (_, point) in engine.positions {
            XCTAssertTrue(point.x.isFinite)
            XCTAssertTrue(point.y.isFinite)
            XCTAssertFalse(point.x.isNaN)
            XCTAssertFalse(point.y.isNaN)
        }
    }

    func testInitialStockCardsDoNotOverlap() {
        let engine = MindGraphEngine(accountID: UUID().uuidString)
        let stocks = (0..<10).map { WatchStock(symbol: "sample\($0)", name: "示例\($0)", sector: "") }
        engine.build(stocks: stocks, messages: [], notes: [])
        engine.layout(size: CGSize(width: 488, height: 628))
        let points = Array(engine.positions.values)
        XCTAssertEqual(Set(points.map(\.x)).count, 2)
        XCTAssertEqual(points.count, stocks.count)
        for (index, point) in points.enumerated() {
            let overlapped = points.dropFirst(index + 1).contains {
                abs(point.x - $0.x) < 240 && abs(point.y - $0.y) < 112
            }
            XCTAssertFalse(overlapped)
        }
    }

    func testNodeDragUsesTotalTranslationAtCurrentScale() {
        var camera = MindCamera()
        camera.zoom(0.5, in: CGSize(width: 820, height: 640))
        camera.move(by: CGSize(width: 80, height: 20))
        let start = MindPoint(x: 12, y: 16)
        XCTAssertEqual(camera.dragged(from: start, translation: CGSize(width: 4, height: 8)), MindPoint(x: 20, y: 32))
        XCTAssertEqual(camera.dragged(from: start, translation: CGSize(width: 40, height: -8)), MindPoint(x: 92, y: 0))
    }

    func testCameraZoomClampsScaleAndAdjustsOffset() {
        var camera = MindCamera()
        let size = CGSize(width: 800, height: 600)
        camera.zoom(2.0, in: size)
        XCTAssertEqual(camera.scale, 2.0, accuracy: 0.001)
        camera.zoom(10.0, in: size)
        XCTAssertEqual(camera.scale, MindCamera.maxScale)
        camera.zoom(0.01, in: size)
        XCTAssertEqual(camera.scale, MindCamera.minScale)
    }

    func testCameraFitCentersBoundingBox() {
        var camera = MindCamera()
        let rect = CGRect(x: -100, y: -100, width: 200, height: 200)
        camera.fit(rect: rect, into: CGSize(width: 800, height: 600), padding: 40)
        XCTAssertGreaterThan(camera.scale, 0)
        XCTAssertTrue(camera.offset.width.isFinite)
        XCTAssertTrue(camera.offset.height.isFinite)
    }

    func testPositionPersistenceRoundTrips() {
        let engine = MindGraphEngine(accountID: "test-persist")
        engine.build(stocks: [WatchStock(symbol: "sh600519", name: "贵州茅台", sector: "白酒")], messages: [], notes: [])
        engine.layout()
        engine.persistPositions()

        let restored = MindGraphEngine(accountID: "test-persist")
        restored.restorePositions()
        XCTAssertEqual(restored.positions, engine.positions)
    }
}
