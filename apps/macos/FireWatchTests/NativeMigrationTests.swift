import XCTest
import SQLite3
@testable import FireWatch

final class NativeMigrationTests: XCTestCase {
    private func versionOne() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: home) }
        let path = home.appendingPathComponent("tracking.sqlite3")
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "tracking-v1", withExtension: "sql", subdirectory: "Fixtures"))
        var handle: OpaquePointer?
        guard sqlite3_open(path.path, &handle) == SQLITE_OK else { throw APIError.offline }
        defer { sqlite3_close(handle) }
        let sql = try String(contentsOf: fixture, encoding: .utf8)
        XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
        return home
    }

    @MainActor
    func testDecisionUpgradePreservesVersionOneAndMarket() async throws {
        let home = try versionOne()
        let file = home.appendingPathComponent("tracking.sqlite3")
        let db = try WorkspaceDatabase(file: file, write: true)
        try db.rows("INSERT INTO users VALUES('u','fixture','fixture',x'01',x'02')")
        try db.rows("INSERT INTO brokerage_accounts(id,user,name,broker) VALUES('a','u','账户','测试')")
        try db.rows("INSERT INTO brokerage_watch VALUES('a','sh600017','样本','行业')")
        try db.rows("INSERT INTO workspace_documents VALUES('user:u','a','native-research-history','[]',3,'2026-01-01')")
        try db.rows("INSERT INTO paper_wallets(client,account,currency,initial,cash) VALUES('user:u','a','CNY',200000,99500)")
        try db.rows("INSERT INTO paper_positions VALUES('user:u','a','CNY','sh600017',100,100500)")
        try db.rows("""
            INSERT INTO paper_fills VALUES(1,'request','user:u','a','CNY','sh600017','buy',100,'10',500,100000,NULL,
                                          '2026-01-05T09:31:00+08:00','原记录','manual',NULL)
            """)
        let (api,_,source) = try await clients()
        let owner = await api.clientID
        let body = try JSONDecoder().decode(JSONValue.self,from:Data(contentsOf:source.appendingPathComponent("sample.json")))
        let base = "/api/research/portfolio-backtests"
        let result = try await api.request(base,method:"POST",body:body,account:"default")
        let run = try XCTUnwrap(result["id"]?.stringValue)
        let from = try WorkspaceDatabase(file:source.appendingPathComponent("tracking.sqlite3"),write:false)
        let blobs = try from.runBlobs([owner,"default",run])
        try db.rows("INSERT INTO portfolio_runs VALUES(?,?,'default','2026-01-01','测试',?,?,?5,?6,NULL)",
                    [run,owner,try XCTUnwrap(result["start"]?.stringValue),try XCTUnwrap(result["end"]?.stringValue)],blobs:[blobs.0,blobs.1])
        let tables = ["brokerage_accounts","brokerage_watch","workspace_documents","paper_wallets","paper_positions","paper_fills"]
        let prior = try tables.map { try db.rows("SELECT * FROM " + $0) }
        try WorkspaceDatabase.prepare(in: home, upgrade: true)
        try WorkspaceDatabase.prepare(in: home, upgrade: true)
        XCTAssertEqual(try tables.map { try db.rows("SELECT * FROM " + $0) }, prior)
        XCTAssertEqual(try db.rows("PRAGMA user_version").first?["user_version"], .number(2))
        XCTAssertEqual(try db.rows("SELECT version FROM schema_migrations ORDER BY version").count, 2)
        XCTAssertTrue(try db.rows("SELECT * FROM decisions").isEmpty)
        let market = try WorkspaceDatabase(file: home.appendingPathComponent("market.sqlite3"), write: false)
        XCTAssertEqual(try market.rows("PRAGMA user_version").first?["user_version"], .number(0))
        let backups = try FileManager.default.contentsOfDirectory(atPath: home.path).filter { $0.hasPrefix("BeforeUpgrade-") }
        XCTAssertEqual(backups.count, 1)
        let backup = try WorkspaceDatabase(file: home.appendingPathComponent(XCTUnwrap(backups.first)).appendingPathComponent("tracking.sqlite3"), write: false)
        XCTAssertEqual(try backup.rows("PRAGMA user_version").first?["user_version"], .number(1))
        XCTAssertEqual(try tables.map { try backup.rows("SELECT * FROM " + $0) }, prior)
        for copy in [backup,db] {
            let saved = try copy.runBlobs([owner,"default",run])
            XCTAssertEqual(saved.0,blobs.0)
            XCTAssertEqual(saved.1,blobs.1)
        }
        let (upgraded,_) = await windows(home,id:owner)
        let replay = try await upgraded.request(base+"/"+run+"/verify",method:"POST",body:.object([:]),account:"default")
        XCTAssertEqual(replay["verified"],.bool(true))
        let fresh = home.appendingPathComponent("new")
        try WorkspaceDatabase.prepare(in: fresh)
        let current = try WorkspaceDatabase(file: fresh.appendingPathComponent("tracking.sqlite3"), write: false)
        let schema = "SELECT name,sql FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%' ORDER BY name"
        XCTAssertEqual(try db.rows(schema), try current.rows(schema))
    }

    func testIncompleteVersionOneIsNotPatchedAsLegacy() throws {
        let home = try versionOne()
        let db = try WorkspaceDatabase(file:home.appendingPathComponent("tracking.sqlite3"),write:true)
        try db.rows("ALTER TABLE portfolio_runs DROP COLUMN strategy_label")
        XCTAssertThrowsError(try WorkspaceDatabase.prepare(in:home,upgrade:true))
        XCTAssertEqual(try db.rows("PRAGMA user_version").first?["user_version"],.number(1))
        XCTAssertTrue(try db.rows("SELECT 1 FROM pragma_table_info('portfolio_runs') WHERE name='strategy_label'").isEmpty)
        XCTAssertTrue(try db.rows("SELECT 1 FROM sqlite_schema WHERE name='decisions'").isEmpty)
    }

    func testInterruptedDecisionUpgradeRetainsOriginal() throws {
        let home = try versionOne()
        let db = try WorkspaceDatabase(file: home.appendingPathComponent("tracking.sqlite3"), write: true)
        try db.rows("PRAGMA foreign_keys=OFF")
        try db.rows("INSERT INTO sessions(token,user,expires) VALUES(x'00','missing',1)")
        XCTAssertThrowsError(try WorkspaceDatabase.prepare(in: home, upgrade: true))
        XCTAssertEqual(try db.rows("PRAGMA user_version").first?["user_version"], .number(1))
        XCTAssertTrue(try db.rows("SELECT name FROM sqlite_schema WHERE name='decisions'").isEmpty)
        XCTAssertEqual(try db.rows("SELECT user FROM sessions").first?["user"], .text("missing"))
        try db.rows("INSERT INTO users VALUES('missing','fixture','fixture',x'01',x'02')")
        try WorkspaceDatabase.prepare(in:home,upgrade:true)
        XCTAssertEqual(try db.rows("PRAGMA user_version").first?["user_version"],.number(2))
        XCTAssertEqual(try db.rows("SELECT user FROM sessions").first?["user"],.text("missing"))
    }

    @MainActor
    func testCleanInstallAndRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID().uuidString.lowercased()
        let model = AppModel(clientID: id)
        defer { model.closeWorkspace() }
        await model.openWorkspace(at: directory)
        let store = PaperStore(apiProvider: { model.api })
        try await store.submitFund(amountCents: 100_000, currency: "CNY", account: "default")
        let funds = try await model.api.request("/api/paper/chain", account: "default")
        try WorkspaceDatabase.prepare(in: directory)
        let another = APIClient(clientID: id)

        let file = directory.appendingPathComponent("tracking.sqlite3")
        await another.useWorkspace(NativeWorkspace(database: file))
        let reopened = try await another.request("/api/paper/chain", account: "default")
        XCTAssertEqual(reopened, funds)
        let library = try await another.request("/api/research/portfolio-backtests/definitions", account: "default")
        XCTAssertEqual(library["templates"]?.objectValue?.count, 4)
        let agent = try await another.request("/api/agent/prompt")
        XCTAssertEqual(agent["blocks"]?.arrayValue?.count, 5)
        let readOnly = try WorkspaceDatabase(file: file, write: false)
        XCTAssertThrowsError(try readOnly.rows("DELETE FROM schema_migrations"))
        let db = try WorkspaceDatabase(file: file, write: true)
        let future = WorkspaceDatabase.trackingVersion + 1
        try db.rows("PRAGMA user_version=\(future)")
        XCTAssertThrowsError(try WorkspaceDatabase.prepare(in: directory))
        XCTAssertEqual(try db.rows("PRAGMA user_version").first?["user_version"], .number(Double(future)))
    }

    func testOldBaselineUpgradesOnceWithBackupAndRollback() throws {
        let home = try versionOne()
        let db = try WorkspaceDatabase(file:home.appendingPathComponent("tracking.sqlite3"),write:true)
        try db.rows("INSERT INTO agent_settings(singleton,revision,prompt) VALUES(1,4,'test')")
        for (name,column) in [("agent_settings","name"),("portfolio_runs","strategy_label"),("ledger_fee_rules","cny_buy_schedule"),
                              ("evolution_campaigns","names"),("paper_strategy_lots","last_fill_id")] {
            try db.rows("ALTER TABLE "+name+" DROP COLUMN "+column)
        }
        try db.rows("DROP TABLE schema_migrations")
        try db.rows("DROP TABLE ledger_audits")
        try db.rows("PRAGMA user_version=0")
        try db.rows("CREATE TABLE community_skills AS SELECT id,name,summary,version,source,license,compatibility,instructions,enabled FROM scoped_community_skills")
        try db.rows("INSERT INTO community_skills VALUES('custom','name','s','1',NULL,'MIT','','test',0)")
        try WorkspaceDatabase.prepare(in:home,upgrade:true)
        try WorkspaceDatabase.prepare(in:home,upgrade:true)
        XCTAssertEqual(try db.rows("SELECT revision,prompt,name FROM agent_settings"),
                       [["revision":.number(4),"prompt":.text("test"),"name":.text("FireWatch Agent")]])
        XCTAssertEqual(try db.rows("SELECT owner,id FROM scoped_community_skills"),[["owner":.text(""),"id":.text("custom")]])
        XCTAssertEqual(try db.rows("SELECT id FROM legacy_community_skills"),[["id":.text("custom")]])
        let backups = try FileManager.default.contentsOfDirectory(at:home,includingPropertiesForKeys:nil).filter { $0.lastPathComponent.hasPrefix("BeforeUpgrade-") }
        XCTAssertEqual(backups.count,1)
        let old = try WorkspaceDatabase(file:XCTUnwrap(backups.first).appendingPathComponent("tracking.sqlite3"),write:false)
        XCTAssertEqual(try old.rows("PRAGMA user_version").first?["user_version"],.number(0))
        XCTAssertEqual(try old.rows("SELECT prompt FROM agent_settings").first?["prompt"],.text("test"))
        try db.rows("ALTER TABLE agent_settings DROP COLUMN name")
        try db.rows("ALTER TABLE users RENAME COLUMN login TO unknown_field")
        XCTAssertThrowsError(try WorkspaceDatabase.prepare(in:home,upgrade:true))
        XCTAssertTrue(try db.rows("SELECT 1 FROM pragma_table_info('agent_settings') WHERE name='name'").isEmpty)
        XCTAssertEqual(try db.rows("SELECT prompt FROM agent_settings").first?["prompt"],.text("test"))
    }

    func testSeededAndFreshWorkspaceSchema() throws {
        let home = try fixture()
        let directory = home.appendingPathComponent("fresh")
        try WorkspaceDatabase.prepare(in: directory)
        let workspace = NativeWorkspace(database: directory.appendingPathComponent("tracking.sqlite3"))
        let owner = "00000000-0000-4000-9000-000000000002"
        _ = try workspace.execute(.paper(.fund), method: "POST",
            body: .object(["initial": .text("123.45"), "currency": .text("CNY")]),
            account: "default", client: owner, token: nil)
        for file in ["tracking.sqlite3", "market.sqlite3"] {
            func schema(at base: URL) throws -> [[String: JSONValue]] {
                let db = try WorkspaceDatabase(file: base.appendingPathComponent(file), write: false)
                return try db.rows("SELECT name,sql FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%' ORDER BY name")
            }
            XCTAssertEqual(try schema(at: home), try schema(at: directory))
        }
    }

    func testTickerValidation() throws {
        for (original, expected) in [" 600519.ss ": "sh600519", "700.hk": "0700.HK", "920001": "bj920001",
                                     "000001": "sz000001", "SH000001": "sh000001", "aapl": "AAPL", "hscei.hk": "HSCEI.HK",
                                     "FUT:IF2603": "FUT:IF2603", "crypto:btc": "CRYPTO:BTC", "7203.T": "7203.T"] {
            XCTAssertEqual(try MarketSymbol.normalize(original), expected)
        }
        for ticker in ["", "sz600519", "sh300001", "600519.sz", "abc/def", "x?x", "FUT:"] {
            XCTAssertThrowsError(try MarketSymbol.normalize(ticker))
        }
    }

    func testMACDKeepsSignalAlignedToTradingDay() throws {
        let bars = try (1...38).map { n in
            try XCTUnwrap(Bar(value: .object(["time": .text(String(n)), "open": .number(1), "high": .number(40),
                                              "low": .number(1), "close": .number(Double(n)), "volume": .number(1)])))
        }
        let result = Indicators.macd(bars: bars)
        XCTAssertEqual(result.lines[1].values.count, bars.count)
        XCTAssertEqual(result.bars?.values.count, bars.count)
        XCTAssertEqual(result.lines[1].values.firstIndex(where: { $0 != nil }), 33)
        XCTAssertEqual(result.bars?.values.last ?? nil, 0)
    }

    @MainActor
    func testAgentImportPreviewAndSaveAcrossWindows() async throws {
        let (native,legacy,home) = try await clients()
        let path = "/api/agent/prompt"
        let before = try await legacy.request(path)
        let initial = try await native.request(path)
        XCTAssertEqual(initial, before)
        let markdown = try String(contentsOf: home.appendingPathComponent("Agent.md"), encoding: .utf8)
        let json = try await legacy.request("/api/agent/Agent.json")
        let copy = String(decoding: try JSONEncoder().encode(json), as: UTF8.self)
        for text in [markdown, copy] {
            let body = JSONValue.object(["document": .text(text)])
            let expected = try await legacy.request(path + "/import", method: "POST", body: body)
            let preview = try await native.request(path + "/import", method: "POST", body: body)
            XCTAssertEqual(preview, expected)
        }
        let settings = SettingsStore(apiProvider: { native })
        await settings.loadAgentPrompt()
        let renamed = copy.replacingOccurrences(of: "FireWatch Agent", with: "测试助手")
        await settings.importAgentPrompt(document: renamed)
        XCTAssertNil(settings.error)
        XCTAssertEqual(settings.agentPrompt?.name, "测试助手")
        let unchanged = try await native.request(path)
        XCTAssertEqual(unchanged, initial)
        let body = JSONValue.object(["name": .text("测试助手"), "revision": .number(0),
                                     "prompt": try XCTUnwrap(initial["prompt"])])
        let written = try await native.request(path, method: "PUT", body: body)
        let loaded = try await legacy.request(path)
        XCTAssertEqual(written, loaded)
        do {
            _ = try await native.request(path, method: "PUT", body: body)
            XCTFail("Stale writes must fail")
        } catch APIError.http(status: 409, detail: _) {}
        let export = try await native.request("/api/agent/Agent.json")
        let portable = try await legacy.request("/api/agent/Agent.json")
        XCTAssertEqual(portable, export)
        for bad in ["{}", markdown + "\n## Extra\n", markdown + "\n- list", markdown + String(repeating: "长", count: 521)] {
            do {
                _ = try await native.request(path + "/import", method: "POST", body: .object(["document": .text(bad)]))
                XCTFail("Invalid content was accepted")
            } catch APIError.http(status: 422, detail: _) {}
        }
    }

    func testFactorSnapshotsMatchFixtures() throws {
        let data = try Data(contentsOf: fixture().appendingPathComponent("factors.json"))
        for example in try JSONDecoder().decode([JSONValue].self, from: data) {
            let result = try Indicators.snapshot(series: example)
            let snapshot = try XCTUnwrap(result["factors"]?.objectValue)
            let expected = try XCTUnwrap(example["expected"]?.objectValue)
            XCTAssertEqual(Set(snapshot.keys), Set(expected.keys))
            for (key, value) in expected {
                if let n = value.doubleValue {
                    XCTAssertEqual(try XCTUnwrap(snapshot[key]?.doubleValue), n, accuracy: 1e-8, key)
                } else { XCTAssertEqual(snapshot[key], value, key) }
            }
        }
    }

    @MainActor
    func testTwoWindowsShareAccountData() async throws {
        let (native,old,home) = try await clients()
        let workspace = NativeWorkspace(database: home.appendingPathComponent("tracking.sqlite3"))
        let credentials: JSONValue = .object(["username": .text("隔离样本"), "password": .text(UUID().uuidString), "broker": .text("模拟券商")])
        _ = try await old.request("/api/identity/register", method: "POST", body: credentials)
        let original = try await old.request("/api/identity/session")
        let initial = try await native.request("/api/identity/session")
        XCTAssertEqual(initial, original)
        let owner = "user:" + (try XCTUnwrap(initial["user"]?["id"]?.stringValue))
        let key = try XCTUnwrap(initial["accounts"]?.arrayValue?.first?["id"]?.stringValue)
        await native.updateClientID(owner)
        await old.updateClientID(owner)
        let preferences = try await old.request("/api/agent/prompt")
        let savedAgent = try await native.request("/api/agent/prompt", method: "PUT", body: .object([
            "name": .text("账户专用"), "revision": .number(0), "prompt": try XCTUnwrap(preferences["prompt"])]))
        let shared = try await old.request("/api/agent/prompt")
        XCTAssertEqual(savedAgent, shared)
        let path = "/api/identity/accounts/" + key
        let stock = JSONValue.object(["name": .text("腾讯"), "sector": .text("科技")])
        _ = try await old.request(path + "/watch/AAPL", method: "PUT", body: stock)
        _ = try await native.request(path + "/watch/700.hk", method: "PUT", body: stock)
        let store = SettingsStore(apiProvider: { native })
        _ = try await store.saveFees(accountID: key, buyBps: 1.23, sellBps: 2.5, minimumCents: 501)
        _ = try await store.saveAccount(accountID: key, name: "主账户", broker: "本机券商")
        do {
            _ = try await store.createAccount(name: "原子写入", broker: "本机", buyBps: 1.234, sellBps: 0, minimumCents: 100)
            XCTFail("Invalid fees must roll back the account")
        } catch APIError.http(status: 422, detail: _) {}
        _ = try await store.createAccount(name: "原子写入", broker: "本机", buyBps: 1.23, sellBps: 0, minimumCents: 100)
        let saved = try await old.request("/api/identity/session")
        let readback = try await native.request("/api/identity/session")
        XCTAssertEqual(saved, readback)
        XCTAssertEqual(saved["accounts"]?.arrayValue?.count, 2)
        let first = saved["accounts"]?.arrayValue?.first
        XCTAssertEqual(first?["minimum"], .number(501))
        XCTAssertEqual(first?["buy_bps"], .number(1.23))
        XCTAssertEqual(first?["stocks"]?.arrayValue?.last?["symbol"], .text("0700.HK"))
        let ledger = PaperStore(apiProvider: { native })
        try await ledger.submitFund(amountCents: 1_000_000, currency: "CNY", account: key)
        let fillID = UUID()
        try await ledger.submitFill(symbol: "600519", side: "buy", quantity: 3, price: "1.865",
                                    feeCents: 0, note: "绑定账户", account: key, requestID: fillID)
        let bound = try await old.request("/api/paper/chain", account: key)
        XCTAssertEqual(bound["account"]?["fills"]?.arrayValue?.first?["fee"], .number(501))
        XCTAssertEqual(bound["account"]?["fills"]?.arrayValue?.first?["amount"], .number(560))
        let verified = try await native.request("/api/paper/chain", account: key)
        XCTAssertEqual(verified, bound)
        do {
            try await ledger.submitFill(symbol: "600519", side: "buy", quantity: 4, price: "1.865",
                                        feeCents: 0, note: "绑定账户", account: key, requestID: fillID)
            XCTFail("Reusing a trade identifier for a different quantity must fail")
        } catch APIError.http(status: 409, detail: _) {}
        let document = "/api/workspace-docs/native-mind-notes"
        let one = try await old.request(document, method: "PUT", body: .object(["value": stock]), account: key)
        let migrated = try await native.request(document, account: key)
        XCTAssertEqual(migrated, one)
        let two = try await native.request(document, method: "PUT", body: .object(["value": .array([stock])]), account: key)
        XCTAssertEqual(two["revision"], .number(2))
        let fromOld = try await old.request(document, account: key)
        XCTAssertEqual(fromOld, two)
        let unauthenticated = APIClient(clientID: owner)
        await unauthenticated.useWorkspace(workspace)
        do {
            _ = try await unauthenticated.request(document, account: key)
            XCTFail("Client identifiers cannot replace authentication")
        } catch APIError.unauthorized {}
        _ = try await native.request("/api/identity/logout", method: "POST", body: .object([:]))
        let loggedOut = try await old.request("/api/identity/session")
        XCTAssertEqual(loggedOut["user"], .null)
    }

    @MainActor
    func testHistoryAndWarehouseParity() async throws {
        let home = try fixture()
        let (client,old) = await windows(home,id:"00000000-0000-4000-9000-000000000001")
        for path in ["/api/station/briefs", "/api/station/briefs?market=CN&before=4", "/api/station/briefs?market=HK",
                     "/api/station/briefs/1", "/api/tracking/tasks", "/api/tracking/tasks/example/runs",
                     "/api/tracking/tasks/example/runs?before=9", "/api/tracking/tasks/example/runs/2",
                     "/api/identity/portfolios", "/api/market/warehouse"] {
            let local = try await client.request(path, account: "default")
            let expected = try await old.request(path, account: "default")
            XCTAssertEqual(local, expected, path)
        }
        for (market, q, concept, tag, offset) in [("CN", "A&B", "", "", 0), ("CN", "+", "", "", 0),
            ("CN", "", "测试", "sz", 0), ("CN", "", "", "", 1), ("HK", "00700.HK", "", "", 0)] {
            let local = try await client.stockPool(market: market, query: q, concept: concept, tag: tag, offset: offset, limit: 1, account: "default")
            let expected = try await old.stockPool(market: market, query: q, concept: concept, tag: tag, offset: offset, limit: 1, account: "default")
            XCTAssertGreaterThan(local.total, 0, q)
            XCTAssertEqual(local.total, expected.total, q)
            XCTAssertEqual(local.rows.map(\.symbol), expected.rows.map(\.symbol))
        }
        let bundle = home.appendingPathComponent("reports.json")
        let reports = NativeReports(bundle: bundle, cache: home.appendingPathComponent("report-cache.json")) { throw APIError.offline }
        for query in ["", "Amundi", "markets FRANCE", "法国", "A&B", "欧洲"] {
            let expected = try await old.searchReports(query: query, institution: "", limit: 15, offset: 0)
            let local = try await reports.search(query: query, institution: "", limit: 15, offset: 0)
            XCTAssertEqual(local, expected, query)
        }
        let first = try XCTUnwrap(NativeReports.decode(Data(contentsOf:bundle)).values.first)
        let keys = JSONValue.array([try XCTUnwrap(first["url"]),try XCTUnwrap(first["id"]),.text("unknown")])
        let citations = try await reports.resolve(keys)
        let prior = try await old.request("/api/research-index/resolve",method:"POST",body:keys)
        XCTAssertEqual(citations,prior)
        XCTAssertEqual(citations.arrayValue?.count,1)
        var contents = try String(contentsOf: bundle, encoding: .utf8)
        contents = contents.replacingOccurrences(of: "https:", with: "http:")
        XCTAssertThrowsError(try NativeReports.decode(Data(contents.utf8)))
        let snapshots = try await client.cachedQuotes(["sh600519", "sz000001"])
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertTrue(snapshots.first?.stale == true)
        XCTAssertEqual(snapshots.first?.price, 123.45)
        let updated = try await client.request("/api/tracking/tasks/example", method: "PATCH",
            body: .object(["frequency": .text("weekly"), "weekday": .number(2), "time": .text("10:32"), "enabled": .bool(true)]),
            account: "default")
        let legacy = try await old.request("/api/tracking/tasks", account: "default")
        XCTAssertEqual(updated, legacy.arrayValue?.first)
        do {
            _ = try await client.request("/api/tracking/tasks/example/runs", account: "other")
            XCTFail("A run must belong to this account")
        } catch APIError.http(status: 404, detail: _) {}
    }

    func testShanghaiScheduleSkipsWeekendAndSameSlot() throws {
        let friday = try Date("2026-01-02T15:30:00+08:00", strategy: .iso8601)
        let (_, epoch) = try ResearchHistory.nextRun(.object(["time": .text("15:30"), "frequency": .text("weekdays")]), after: friday)
        XCTAssertEqual(epoch, Int64(friday.timeIntervalSince1970) + 3 * 86400)
        XCTAssertThrowsError(try ResearchHistory.nextRun(.object(["time": .text("24:01"), "frequency": .text("weekly")]), after: friday))
    }

    @MainActor
    func testSimulatedLedgerParityAndAtomicFailure() async throws {
        let home = try fixture()
        let old = APIClient(clientID: UUID().uuidString.lowercased())
        let swift = APIClient(clientID: UUID().uuidString.lowercased())
        let workspace = NativeWorkspace(database: home.appendingPathComponent("tracking.sqlite3"))
        await old.useWorkspace(workspace)
        await swift.useWorkspace(workspace)
        let account = "simulation"
        for client in [old, swift] {
            let store = PaperStore(apiProvider: { client })
            try await store.submitFund(amountCents: 100_000, currency: "CNY", account: account)
            try await store.submitFund(amountCents: 200_000, currency: "USD", account: account)
            let walletID = UUID(), transferID = UUID(), buyID = UUID()
            for _ in 0..<2 {
                try await store.submitWallet(amountCents: 2_000, currency: "CNY", direction: "topup", account: account, requestID: walletID)
                try await store.submitTransfer(amountCents: 1_000, currency: "CNY", direction: "deposit", route: "wallet",
                                               account: account, requestID: transferID)
                try await store.submitFill(symbol: "sh600000", side: "buy", quantity: 100, price: "7.8125",
                                           feeCents: 5, note: "买入", account: account, requestID: buyID)
            }
            try await store.submitFill(symbol: "sh600000", side: "sell", quantity: 35, price: "8.001",
                                       feeCents: 10, note: "部分卖出", account: account, requestID: UUID())
            try await store.submitFill(symbol: "AAPL", side: "buy", quantity: 2, price: "100.5000",
                                       feeCents: 0, note: "USD", account: account, requestID: UUID())
            let before = try await client.request("/api/paper/chain", account: account)
            do {
                try await store.submitTransfer(amountCents: 200_000, currency: "CNY", direction: "withdraw", route: "wallet",
                                               account: account, requestID: UUID())
                XCTFail("Insufficient funds must roll back both ledgers")
            } catch APIError.http(status: 409, detail: _) {}
            let after = try await client.request("/api/paper/chain", account: account)
            XCTAssertEqual(before, after)
        }
        let legacy = try await old.request("/api/paper/chain", account: account)
        let native = try await swift.request("/api/paper/chain", account: account)
        for key in ["positions", "daily", "wallets", "next"] {
            XCTAssertEqual(native["account"]?[key], legacy["account"]?[key], key)
        }
        XCTAssertEqual(native["wallet"]?["wallets"], legacy["wallet"]?["wallets"])
        let nativeFills = try XCTUnwrap(native["account"]?["fills"]?.arrayValue)
        let oldFills = try XCTUnwrap(legacy["account"]?["fills"]?.arrayValue)
        XCTAssertEqual(nativeFills.count, 3)
        for (a, b) in zip(nativeFills, oldFills) {
            for field in ["symbol", "quantity", "fee", "amount", "realized", "price", "note", "currency"] {
                XCTAssertEqual(a[field], b[field], field)
            }
        }
        let reader = APIClient(clientID: await swift.clientID)
        await reader.useWorkspace(workspace)
        let readback = try await reader.request("/api/paper/chain", account: account)
        XCTAssertEqual(native, readback)
        let transfers = try await swift.request("/api/paper/transfers?currency=CNY", account: account)
        let original = try await reader.request("/api/paper/transfers?currency=CNY", account: account)
        XCTAssertEqual(original, transfers)

        // Two connections submitting the same request must not both change cash.
        let duplicate: JSONValue = .object(["amount": .text("1.50"), "currency": .text("CNY"), "direction": .text("topup"),
                                            "request_id": .text(UUID().uuidString.lowercased())])
        async let local = swift.request("/api/paper/wallet", method: "POST", body: duplicate, account: account)
        async let remote = reader.request("/api/paper/wallet", method: "POST", body: duplicate, account: account)
        let (a, b) = try await (local, remote)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a["wallets"]?.arrayValue?.first?["balance"], .number(1150))
    }

    @MainActor
    func testCredentialsAcrossWindows() async throws {
        let (old,swift,_) = try await clients()
        for (name, writer, reader) in [("研究员Aß", old, swift), ("原生账户Bß", swift, old)] {
            let secret = "隔离测试" + UUID().uuidString
            let registration: JSONValue = .object(["username": .text(name), "broker": .text("本机"),
                                                    "password": .text(secret)])
            _ = try await writer.request("/api/identity/register", method: "POST", body: registration)
            let initial = try await reader.request("/api/identity/session")
            XCTAssertEqual(initial["user"]?["username"], .text(name))
            let user = "user:" + (try XCTUnwrap(initial["user"]?["id"]?.stringValue))
            do {
                _ = try await swift.request("/api/identity/logout", method: "POST", body: .object([:]))
                XCTFail("An obsolete window cannot log out another account")
            } catch APIError.http(status: 409, detail: _) {}
            await reader.updateClientID(user)
            await writer.updateClientID(user)
            _ = try await reader.request("/api/identity/logout", method: "POST", body: .object([:]))
            let loggedOut = try await writer.request("/api/identity/session")
            XCTAssertEqual(loggedOut["user"], .null)
            do {
                _ = try await reader.request("/api/identity/login", method: "POST",
                    body: .object(["username": .text(name), "password": .text(UUID().uuidString)]))
                XCTFail("Wrong password accepted")
            } catch APIError.unauthorized {}
            _ = try await reader.request("/api/identity/login", method: "POST",
                body: .object(["username": .text(name.uppercased()), "password": .text(secret)]))
            let checked = try await writer.request("/api/identity/session")
            XCTAssertEqual(initial, checked)
            _ = try await writer.request("/api/identity/logout", method: "POST", body: .object([:]))
        }
    }
}
