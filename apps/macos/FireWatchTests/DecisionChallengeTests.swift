import XCTest
@testable import FireWatch

@MainActor
final class DecisionChallengeTests: XCTestCase {
    func testScopeMalformedAndInterruptedReview() async throws {
        try await NativeHTTP.$testProtocol.withValue(ModelResponses.self) { try await exerciseChallenge() }
    }

    private func exerciseChallenge() async throws {
        let (api,_,_) = try await clients()
        var plan = samplePlan(.buy)
        plan.reason = "保密理由"
        plan.evidence.append(.init(text: "保密附件", localOnly: true))
        plan.evidence.append(.init(text: "保密笔记"))
        let ref = try await decide(api,.save(id: UUID().uuidString.lowercased(), edit: 0, base: 0, plan: plan, publish: true))
        let path = "/api/model-settings"
        let key = UUID().uuidString
        func approval(_ name: String) async throws -> JSONValue {
            _ = try await api.request(path, method: "PUT", body: .object([
                "provider": .text("custom"), "base_url": .text("https://models.invalid"),
                "model": .text(name), "api_key": .text(key), "label": .text("测试复核")
            ]))
            let route = try await api.reviewRoute()
            return try XCTUnwrap(route)
        }
        func challenge(_ input: JSONValue, index: Int = 0, account: String = "default") -> DecisionChallenge {
            DecisionChallenge(account: account, ref: ref, route: input, selected: [plan.evidence[index].id], objective: .counter)
        }
        let first = try await approval("decision-fake")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(first),as: UTF8.self).contains(key))
        for request in [challenge(first,index: 1), challenge(first,account:"other")] {
            do {
                _ = try await api.research("",symbols:[],history:[],effort:nil,challenge:request) { _ in XCTFail("不应发送") }
                XCTFail("应拒绝本机附件或跨账户引用")
            } catch APIError.http(status: let status,detail:_) { XCTAssertTrue([404,422].contains(status)) }
        }
        var reply = ChatMessage(role:.assistant,text:"")
        reply.localOnly = true
        let records = try await api.research("",symbols:[],history:[],effort:nil,challenge:challenge(first)) { reply.text += $0 }
        reply.complete(with: records)
        XCTAssertEqual(reply.answer?.kind,.inference)
        XCTAssertTrue(reply.text.contains("伪造来源"))
        XCTAssertEqual(reply.citations?.count,1)
        XCTAssertEqual(reply.citations?.first?.kind,.gap)
        XCTAssertFalse(reply.citations?.first?.text.contains("伪造来源") ?? true)
        for name in ["decision-invalid","decision-partial","decision-truncated"] {
            let route = try await approval(name)
            var partial = ChatMessage(role:.assistant,text:"")
            partial.completed = ""
            do {
                _ = try await api.research("",symbols:[],history:[],effort:nil,challenge:challenge(route)) { partial.text += $0 }
                XCTFail("不能把格式错误或中断的回答标为完成")
            } catch APIError.http(status:502,detail:_) {}
            XCTAssertEqual(!partial.text.isEmpty,name != "decision-invalid")
            XCTAssertNil(partial.answer)
        }
        let unavailable = try await approval("offline-unavailable")
        do {
            _ = try await api.research("",symbols:[],history:[],effort:nil,challenge:challenge(unavailable)) { _ in XCTFail("不可用的模型返回了内容") }
            XCTFail("应显示模型服务返回的状态码")
        } catch APIError.http(status:503,detail:let message) {
            XCTAssertTrue(message?.contains("HTTP 503") == true)
            XCTAssertFalse(message?.contains(key) ?? true)
        }
        do {
            _ = try await api.research("",symbols:[],history:[],effort:nil,challenge:challenge(first)) { _ in XCTFail("模型已变更") }
            XCTFail("模型已变更需重新授权")
        } catch APIError.http(status:409,detail:_) {}
        let files = try await files(api)
        XCTAssertEqual(files.first?.edit,1)
        XCTAssertEqual(files.first?.current?.document.budgetCents,120_000)
        XCTAssertTrue(files.first?.links.isEmpty == true)
        XCTAssertNil(files.first?.draft)
    }
}
