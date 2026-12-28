import XCTest
@testable import FireWatch

final class NativeStoreTests: XCTestCase {

    override func setUp() {
        super.setUp()
        StubSharedBox.shared.reset()
    }

    // MARK: - FlexibleInt / FlexibleDouble decoding

    func testFlexibleIntDecodesNumbersNullAndStrings() throws {
        struct Payload: Decodable { let count: FlexibleInt }
        let decoder = JSONDecoder()

        let fromInt = try decoder.decode(Payload.self, from: Data(#"{"count":42}"#.utf8))
        XCTAssertEqual(fromInt.count.value, 42)

        let fromNull = try decoder.decode(Payload.self, from: Data(#"{"count":null}"#.utf8))
        XCTAssertNil(fromNull.count.value)

        let fromString = try decoder.decode(Payload.self, from: Data(#"{"count":" 7 "}"#.utf8))
        XCTAssertEqual(fromString.count.value, 7)

        let fromDouble = try decoder.decode(Payload.self, from: Data(#"{"count":3.9}"#.utf8))
        XCTAssertEqual(fromDouble.count.value, 3)

        let fromGarbage = try decoder.decode(Payload.self, from: Data(#"{"count":"abc"}"#.utf8))
        XCTAssertNil(fromGarbage.count.value)
    }

    func testFlexibleDoubleDecodesNumbersNullAndStrings() throws {
        struct Payload: Decodable { let ratio: FlexibleDouble }
        let decoder = JSONDecoder()

        let fromDouble = try decoder.decode(Payload.self, from: Data(#"{"ratio":0.25}"#.utf8))
        XCTAssertEqual(fromDouble.ratio.value, 0.25)

        let fromInt = try decoder.decode(Payload.self, from: Data(#"{"ratio":3}"#.utf8))
        XCTAssertEqual(fromInt.ratio.value, 3.0)

        let fromNull = try decoder.decode(Payload.self, from: Data(#"{"ratio":null}"#.utf8))
        XCTAssertNil(fromNull.ratio.value)

        let fromString = try decoder.decode(Payload.self, from: Data(#"{"ratio":"1.5"}"#.utf8))
        XCTAssertEqual(fromString.ratio.value, 1.5)

        let fromGarbage = try decoder.decode(Payload.self, from: Data(#"{"ratio":"n/a"}"#.utf8))
        XCTAssertNil(fromGarbage.ratio.value)
    }

    func testLiveCatalogAndBriefListEnvelopeDecoding() throws {
        let catalogJSON = #"{"sectors":{"PCB":[{"symbol":"sh600001","name":"样本"}],"半导体":[{"symbol":"sh600002"}]},"sources":{},"skills":[{"id":"s1","name":"选股"}],"source_profiles":[{"id":"tencent","name":"腾讯财经"}]}"#
        let catalog = try JSONDecoder().decode(CatalogDTO.self, from: Data(catalogJSON.utf8))
        XCTAssertEqual(catalog.sectorNames, ["PCB", "半导体"])
        XCTAssertEqual(catalog.skills.first?.id, "s1")
        XCTAssertEqual(catalog.sourceProfiles?.first?.id, "tencent")

        let briefsJSON = #"{"reports":[{"id":12,"kind":"pre","session_day":"2026-12-24","origin":"schedule","created_at":"2026-12-24T08:30:00+08:00"}],"before":null}"#
        let page = try JSONDecoder().decode(BriefListResponseDTO.self, from: Data(briefsJSON.utf8))
        XCTAssertEqual(page.reports.first?.id, 12)
        XCTAssertEqual(page.reports.first?.kindLabel, "盘前计划")
        XCTAssertNil(page.before)
    }

    // MARK: - EvolutionStore offline state flow

    @MainActor
    func testSavingConnectionUsesTheSaveEndpointAndKeepsExistingStateOnFailure() async {
        let stub = StubAPIClient()
        let store = SettingsStore(apiProvider: { stub.client })
        await store.saveModel(provider: "ollama", baseURL: "http://localhost:11434", model: "demo",
                              apiKey: nil, clearKey: false, label: nil)
        XCTAssertNil(store.error)
        XCTAssertNotNil(store.status)
        XCTAssertEqual(store.modelSettings?.providers.first?.model, "demo")

        stub.failNext = true
        await store.saveModel(provider: "ollama", baseURL: "http://localhost:11434", model: "changed",
                              apiKey: nil, clearKey: false, label: nil)
        XCTAssertNil(store.status)
        XCTAssertNotNil(store.error)
        XCTAssertEqual(store.modelSettings?.providers.first?.model, "demo")
        XCTAssertFalse(store.busy)
    }

    @MainActor
    func testEvolutionStoreLoadOverviewSuccessAndFailure() async {
        let stub = StubAPIClient()
        let store = EvolutionStore(apiProvider: { stub.client })

        await store.loadOverview()
        XCTAssertNotNil(store.overview)
        XCTAssertEqual(store.overview?.roles.count, 2)
        XCTAssertNil(store.error)
        XCTAssertFalse(store.loading)

        stub.failNext = true
        await store.loadOverview()
        XCTAssertNotNil(store.overview)
        XCTAssertEqual(store.error, APIError.http(status: 500, detail: nil).message)
        XCTAssertFalse(store.loading)
    }

    @MainActor
    func testEvolutionStoreSelectCampaignClearsTraceAndLoadsDetail() async {
        let stub = StubAPIClient()
        let store = EvolutionStore(apiProvider: { stub.client })
        store.traceDetail = TraceDetailDTO(error: nil, trace: [])

        await store.selectCampaign(id: "c2")
        XCTAssertEqual(store.selectedCampaignID, "c2")
        XCTAssertNil(store.traceDetail)
        XCTAssertEqual(store.detail?.campaign.goal, "测试目标")
    }

    // MARK: - BacktestStore offline state flow

    @MainActor
    func testBacktestStoreLoadLibraryPopulatesStrongTypes() async {
        let stub = StubAPIClient()
        let store = BacktestStore(apiProvider: { stub.client })

        await store.loadLibrary(account: "acct-1")
        XCTAssertEqual(store.history.count, 1)
        XCTAssertEqual(store.history.first?.id, "run-1")
        XCTAssertEqual(store.versions.count, 1)
        XCTAssertEqual(store.factors.count, 1)
        XCTAssertNil(store.error)
        XCTAssertFalse(store.loading)
    }

    @MainActor
    func testBacktestStoreCreateRunFailureSetsChineseErrorAndClearsBusy() async {
        let stub = StubAPIClient()
        stub.failNext = true
        let store = BacktestStore(apiProvider: { stub.client })

        await store.createRun(body: .object([:]), account: "acct-1")
        XCTAssertNil(store.run)
        XCTAssertEqual(store.error, APIError.http(status: 500, detail: nil).message)
        XCTAssertFalse(store.busy)
    }

    // MARK: - AppModel api replacement routes stores to the new instance

    @MainActor
    func testStoresFollowReplacedAPIInstance() async {
        let model = AppModel(clientID: "test-client")
        let original = model.api

        let replacement = StubAPIClient(host: "replacement.local")
        model.api = replacement.client

        await model.evolutionStore.loadOverview()
        await model.backtestStore.loadLibrary(account: "acct-1")

        XCTAssertEqual(replacement.requestHosts, ["replacement.local", "replacement.local", "replacement.local"])
        XCTAssertFalse(original === model.api)
        XCTAssertNotNil(model.evolutionStore.overview)
        XCTAssertEqual(model.backtestStore.history.count, 1)
    }
}

// MARK: - Stub transport

private final class StubSharedBox: @unchecked Sendable {
    static let shared = StubSharedBox()
    private let lock = NSLock()
    private var _failNext = false
    private var _requestHosts: [String] = []

    func reset() {
        lock.lock(); defer { lock.unlock() }
        _failNext = false
        _requestHosts = []
    }

    var failNext: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _failNext }
        set { lock.lock(); _failNext = newValue; lock.unlock() }
    }

    var requestHosts: [String] {
        lock.lock(); defer { lock.unlock() }; return _requestHosts
    }

    func recordAndConsumeFail(host: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        _requestHosts.append(host)
        if _failNext {
            _failNext = false
            return true
        }
        return false
    }
}

private final class StubAPIClient {
    let client: APIClient
    var failNext: Bool {
        get { StubSharedBox.shared.failNext }
        set { StubSharedBox.shared.failNext = newValue }
    }
    var requestHosts: [String] { StubSharedBox.shared.requestHosts }

    init(host: String = "stub.local") {
        client = APIClient(clientID:"test") { path,method,_,_ in
            if StubSharedBox.shared.recordAndConsumeFail(host:host) {
                throw APIError.http(status:500,detail:nil)
            }
            switch path {
            case "/api/model-settings" where method == "PUT":
                return Data(#"{"active":"ollama","providers":[{"id":"ollama","model":"demo"}]}"#.utf8)
            case "/api/evolution/overview":
                return Data(#"{"campaigns":[],"roles":[{"id":"r1","name":"研究员","description":"负责假设生成","effective_mode":"react_ai","reasoning_effort":"medium"},{"id":"r2","name":"验证员","description":"负责回测验证","effective_mode":"model_required","reasoning_effort":"high"}]}"#.utf8)
            case "/api/evolution/campaigns/c2":
                return Data(#"{"campaign":{"goal":"测试目标","status":"running","stage":"validation","start":"2025-01-01","end":"2025-06-30","completed_generations":2,"config":{},"summary":"进行中","symbols":["sh600519"],"names":{"sh600519":"贵州茅台"}},"hypotheses":[],"traces":[],"memories":[],"summary_counts":{"total":3,"gate_passed":1,"deployed":0,"critic_rejected":1,"failed":1}}"#.utf8)
            case "/api/research/portfolio-backtests":
                return Data(#"[{"id":"run-1","label":"基线","strategy_label":"放量突破","start":"2025-01-01","end":"2025-06-30"}]"#.utf8)
            case "/api/research/portfolio-backtests/definitions":
                return Data(#"{"versions":[{"id":"v1","revision":1,"name":"默认","spec":{"strategy":{"template":"breakout","parameters":{}},"variant":"top","entry_day":"daily"}}],"defaults":{"template":"breakout"},"templates":{},"factor_catalog":[{"label":"动量","group":"价格","description":"20日动量"}]}"#.utf8)
            default:
                return Data("{}".utf8)
            }
        }
    }
}
