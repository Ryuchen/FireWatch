import XCTest
@testable import FireWatch

final class EvolutionTests: XCTestCase {
    func testDisplayCodeUpperAndCapsuleMerge() {
        XCTAssertEqual(displayCodeUpper("sh600037"), "600037.SH")
        XCTAssertEqual(displayCodeUpper("SH600037"), "600037.SH")
        XCTAssertEqual(displayCodeUpper("SZ000001"), "000001.SZ")
        let merged = mergeCapsuleItems(existing: [StockCapsuleItem(symbol: "sh600037", name: "歌华有线")], incoming: [StockCapsuleItem(symbol: "SH600037", name: "歌华有线"), StockCapsuleItem(symbol: "sz000001", name: "平安银行")])
        XCTAssertEqual(merged.count, 2)
        let campaign = try? JSONDecoder().decode(CampaignDetailBodyDTO.self, from: Data(#"{"symbols":["sh600037"],"names":{"sh600037":"歌华有线"}}"#.utf8))
        XCTAssertEqual(evoUniverseCapsules(campaign: campaign).first?.label, "歌华有线 · 600037.SH")
    }

    func testFormatPctDistinguishesZeroFromMissing() {
        XCTAssertEqual(evoFormatPct(0), "0.00%")
        XCTAssertEqual(evoFormatPct(nil), "—")
        XCTAssertEqual(evoFormatPct(3.456), "3.46%")
        XCTAssertEqual(evoFormatPct(.infinity), "—")
    }

    func testStatusAndModeMetadataMatchBackendValues() {
        XCTAssertEqual(evoCampaignStatusMeta("running").label, "进化中")
        XCTAssertEqual(evoHypothesisStatusMeta(status: "gate_passed", paperStrategyID: "p1").label, "已部署模拟")
        XCTAssertEqual(evoHypothesisStatusMeta(status: "critic_rejected", paperStrategyID: nil).tone, "warning")
        XCTAssertEqual(evoModeMeta("react_ai").label, "AI 驱动 · ReAct")
        XCTAssertEqual(evoModeMeta("model_required").label, "需配置模型")
        XCTAssertEqual(evoRoleTraceLabel("validator"), "回测验证器")
        XCTAssertEqual(evoTraceKindLabel("tool_call"), "调用工具")
        XCTAssertEqual(evoFailureModeLabel("insufficient_trades"), "样本外交易不足")
        XCTAssertEqual(evoStageLabel("validation"), "回测与稳健性验证")
    }

    func testUniverseNamesUsesResolvedChineseNames() {
        let campaign = try? JSONDecoder().decode(CampaignDetailBodyDTO.self, from: Data(#"{"symbols":["sh600519","sz000001"],"names":{"sh600519":"贵州茅台","sz000001":"平安银行"}}"#.utf8))
        XCTAssertEqual(evoUniverseNames(campaign: campaign), "贵州茅台、平安银行")
        XCTAssertEqual(evoUniverseNames(campaign: nil), "—")
    }

    func testGateSummaryShowsErrorReasonAndPassCount() {
        let ok = try? JSONDecoder().decode(HypothesisRunDTO.self, from: Data(#"{"status":"done","gate":{"passed":true,"checks":[{"passed":true}]}}"#.utf8))
        XCTAssertEqual(evoGateSummary(ok), "通过 1/1 项硬门控")
        let bad = try? JSONDecoder().decode(HypothesisRunDTO.self, from: Data(#"{"status":"error","metrics":{"error":"行情待补齐"}}"#.utf8))
        XCTAssertEqual(evoGateSummary(bad), "验证异常：行情待补齐")
    }

    func testCampaignRatioAndSpecChips() {
        XCTAssertEqual(evoCampaignRatio(done: 5, max: 3), 1.0)
        XCTAssertEqual(evoCampaignRatio(done: 1, max: 3), 1.0 / 3.0, accuracy: 0.0001)
        let spec = try? JSONDecoder().decode(JSONValue.self, from: Data(#"{"strategy":{"template":"ma_cross","parameters":{"fast":10,"slow":30}},"rules":{"hold_sessions":8,"position_pct":12},"variant":"top"}"#.utf8))
        let chips = evoSpecChips(spec)
        XCTAssertEqual(chips.first, "EMA 趋势交叉")
        XCTAssertTrue(chips.contains("fast=10 slow=30"))
        XCTAssertTrue(chips.contains("持有8日"))
    }
}
