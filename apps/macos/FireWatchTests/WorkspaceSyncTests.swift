import XCTest
@testable import FireWatch

@MainActor
final class WorkspaceSyncTests: XCTestCase {
    private var suiteDefaults: UserDefaults!
    private var suiteID: String!
    private var standardResearchBackup: [AnyHashable: Any]?

    override func setUp() {
        super.setUp()
        standardResearchBackup = UserDefaults.standard.dictionary(forKey: "native-research-history")
        suiteID = "workspace-sync-test-\(UUID().uuidString)"
        suiteDefaults = UserDefaults(suiteName: suiteID)
        suiteDefaults.removePersistentDomain(forName: suiteID)
    }

    override func tearDown() {
        suiteDefaults.removePersistentDomain(forName: suiteID)
        if let backup = standardResearchBackup {
            UserDefaults.standard.set(backup, forKey: "native-research-history")
        } else {
            UserDefaults.standard.removeObject(forKey: "native-research-history")
        }
        standardResearchBackup = nil
        super.tearDown()
    }

    // ① 首次拉取：服务器无文档但本地有自选 → 自动 PUT 上传到正确路径与 body
    func testFirstPullUploadsLocalWatchlistWhenServerEmpty() async throws {
        let localStocks: [[String: String]] = [["symbol": "sh600519", "name": "贵州茅台", "sector": "白酒"]]
        suiteDefaults.set(try JSONEncoder().encode(localStocks), forKey: "native-local-watchlist")
        var requests: [(method: String, path: String, account: String?, body: JSONValue?)] = []
        let sync = WorkspaceSyncCoordinator(request: { path, method, body, account in
            requests.append((method, path, account, body))
            return .object(["key": .text("watchlist"), "value": .null, "revision": .number(0), "updated_at": .null])
        }, defaults: suiteDefaults)

        await sync.pullAndMigrate(account: "default")
        try? await Task.sleep(for: .milliseconds(450))

        let put = requests.first { $0.method == "PUT" }
        XCTAssertEqual(put?.path, "/api/workspace-docs/watchlist")
        XCTAssertEqual(put?.account, "default")
        let expectedStock = JSONValue.object(["symbol": .text("sh600519"), "name": .text("贵州茅台"), "sector": .text("白酒")])
        XCTAssertEqual(put?.body, .object(["value": .array([expectedStock])]))
    }

    // ② 拉取服务器有文档 → 应用到状态并写本地缓存
    func testPullAppliesServerValueAndWritesCache() async throws {
        var applied: [(String, JSONValue)] = []
        let sync = WorkspaceSyncCoordinator(request: { _, _, _, _ in
            .object(["key": .text("native-research-history"), "value": .array([]), "revision": .number(3), "updated_at": .text("2026-12-24")])
        }, defaults: suiteDefaults)
        sync.onRemoteApplied = { key, value in applied.append((key, value)) }

        await sync.pullAndMigrate(account: "acct-1")

        XCTAssertEqual(applied.count, 2)
        XCTAssertEqual(applied.first?.0, "native-research-history")
        let cached = suiteDefaults.dictionary(forKey: "native-research-history")?["acct-1"] as? Data
        XCTAssertNotNil(cached)
    }

    // ③ 本地修改防抖 PUT body 的 value 是正确 JSON 数组而非转义字符串
    func testScheduleUploadSendsArrayValueNotEscapedString() async throws {
        var bodies: [JSONValue?] = []
        let sync = WorkspaceSyncCoordinator(request: { _, _, body, _ in
            bodies.append(body)
            return .object(["key": .text("k"), "value": .null, "revision": .number(1)])
        }, defaults: suiteDefaults)
        let value: JSONValue = .array([.object(["symbol": .text("sh600000")])])

        await sync.scheduleUpload(key: "native-mind-notes", value: value, account: "acct-1")
        try? await Task.sleep(for: .milliseconds(450))

        XCTAssertEqual(bodies.count, 1)
        XCTAssertEqual(bodies.first, .object(["value": value]))
    }

    // ④ 应用远端 messages 不触发回声 PUT
    func testRemoteResearchApplyDoesNotEchoUpload() async throws {
        var puts: [String] = []
        let sync = WorkspaceSyncCoordinator(request: { path, method, _, _ in
            if method == "PUT" { puts.append(path) }
            return .object(["key": .text("native-research-history"), "value": .null, "revision": .number(0)])
        }, defaults: suiteDefaults)
        let model = AppModel(clientID: "test-echo", workspaceSync: sync)
        let remote = [ChatMessage(role: .user, text: "hello from server")]
        let value = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(remote))

        model.applyRemoteWorkspaceDoc(key: "native-research-history", value: value)

        XCTAssertEqual(model.messages, remote)
        XCTAssertEqual(model.researchAccountID, model.activeAccountID)
        try? await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(puts.isEmpty)
        let cached = UserDefaults.standard.dictionary(forKey: "native-research-history")?[model.activeAccountID] as? Data
        XCTAssertNotNil(cached)
    }

    // ⑤ 离线 PUT 失败时本地缓存保留且不崩溃，并静默重试一次
    func testUploadFailureKeepsLocalCacheAndRetriesOnce() async throws {
        suiteDefaults.set(Data("[1,2,3]".utf8), forKey: "native-local-watchlist")
        let failingSync = WorkspaceSyncCoordinator(request: { _, _, _, _ in throw APIError.offline }, defaults: suiteDefaults)
        await failingSync.performUpload(key: "watchlist", value: .array([.number(1)]), account: "default", attempt: 2, token: UUID())
        XCTAssertTrue(failingSync.pendingUploads.isEmpty)
        XCTAssertNotNil(suiteDefaults.data(forKey: "native-local-watchlist"))

        var attempts = 0
        let retrySync = WorkspaceSyncCoordinator(request: { _, _, _, _ in
            attempts += 1
            if attempts == 1 { throw APIError.offline }
            return .object(["key": .text("k"), "value": .null, "revision": .number(1)])
        }, defaults: suiteDefaults)
        await retrySync.scheduleUpload(key: "native-mind-notes", value: .array([]), account: "acct-1")
        try? await Task.sleep(for: .milliseconds(2600))
        XCTAssertEqual(attempts, 2)
    }

    // ⑥ 访客 "default" 账户用 "watchlist"，非 "default" 账户不上传 watchlist
    func testWatchlistOnlyForDefaultAccount() async throws {
        var paths: [String] = []
        let sync = WorkspaceSyncCoordinator(request: { path, _, _, _ in
            paths.append(path)
            return .object(["key": .text("k"), "value": .null, "revision": .number(0)])
        }, defaults: suiteDefaults)

        await sync.pullAndMigrate(account: "default")
        XCTAssertTrue(paths.contains("/api/workspace-docs/watchlist"))

        paths.removeAll()
        await sync.pullAndMigrate(account: "acct-9")
        XCTAssertFalse(paths.contains("/api/workspace-docs/watchlist"))
    }

    func testAnnotationDocKeyHexEncoding() {
        let key = WorkspaceSyncCoordinator.annotationDocKey(account: "default", symbol: "sh600519", period: "day", adjustment: "qfq")
        let raw = "default|sh600519|day|qfq"
        let expectedHex = Array(raw.utf8).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(key, "native-annot-\(expectedHex)")
        XCTAssertNotNil(key.range(of: "^[A-Za-z0-9_.:-]{1,160}$", options: .regularExpression))
    }

    func testPullSkipsApplyWhenLocalUploadPending() async throws {
        var appliedKeys: [String] = []
        let sync = WorkspaceSyncCoordinator(request: { _, _, _, _ in
            .object(["key": .text("native-research-history"), "value": .array([.object(["role": .text("user"), "text": .text("remote")])]), "revision": .number(5)])
        }, defaults: suiteDefaults)
        sync.onRemoteApplied = { key, _ in appliedKeys.append(key) }

        await sync.scheduleUpload(key: "native-research-history", value: .array([]), account: "acct-1")
        await sync.pullAndMigrate(account: "acct-1")

        XCTAssertFalse(appliedKeys.contains("native-research-history"))
    }

    func testCancelledDebounceForOneAccountDoesNotBlockOtherAccountPull() async throws {
        let sync = WorkspaceSyncCoordinator(request: { _, _, _, _ in
            .object(["key": .text("native-research-history"), "value": .null, "revision": .number(0)])
        }, defaults: suiteDefaults)

        await sync.scheduleUpload(key: "native-research-history", value: .array([]), account: "acct-A")
        await sync.scheduleUpload(key: "native-research-history", value: .array([]), account: "acct-B")

        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(sync.isPending("native-research-history", account: "acct-A"))
        XCTAssertFalse(sync.isPending("native-research-history", account: "acct-B"))
    }

    func testBootstrapLoopbackProbeOnlyInDebugWithoutExplicitURL() {
        XCTAssertTrue(AppModel.shouldProbeLoopbackDevBackend(environment: [:], debugBuild: true))
        XCTAssertFalse(AppModel.shouldProbeLoopbackDevBackend(environment: [:], debugBuild: false))
        XCTAssertFalse(AppModel.shouldProbeLoopbackDevBackend(environment: ["FIREWATCH_URL": "http://127.0.0.1:8765"], debugBuild: true))
    }

    func testAnnotationRemoteEmptyVsMissingSemantics() async throws {
        let presentEmpty = WorkspaceSyncCoordinator(request: { _, _, _, _ in
            .object(["key": .text("k"), "value": .array([]), "revision": .number(2)])
        }, defaults: suiteDefaults)
        let remote = try await presentEmpty.pullAnnotation(account: "default", symbol: "sh600519", period: "day", adjustment: "qfq")
        XCTAssertEqual(remote, [])

        let missing = WorkspaceSyncCoordinator(request: { _, method, _, _ in
            XCTAssertEqual(method, "GET")
            return .object(["key": .text("k"), "value": .null, "revision": .number(0)])
        }, defaults: suiteDefaults)
        let absent = try await missing.pullAnnotation(account: "acct-test", symbol: "sh600519", period: "day", adjustment: "qfq")
        XCTAssertNil(absent)
    }
}