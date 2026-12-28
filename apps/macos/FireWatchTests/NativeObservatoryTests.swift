import XCTest
@testable import FireWatch

@MainActor
final class NativeObservatoryTests: XCTestCase {
    func testBreadthMissingLimitAndUnits() throws {
        let data = #"""
        [{"code":"sh600017","name":"ST A","zxj":"10.50","zdf":"5","zd":"0.5","turnover":"1"},
         {"code":"sz300001","zxj":8,"zdf":-20,"zd":-2,"turnover":"0.5"},
         {"code":"bj920002","zxj":13,"zdf":30,"zd":3},
         {"code":"sh600519","zxj":"-","zdf":"0"},
         {"code":"sz000001","zxj":"11","zdf":"0"}]
        """#
        let rows = try JSONDecoder().decode([JSONValue].self,from:Data(data.utf8))
        let counts = try NativeObservatory.breadth(rows,east:false)
        XCTAssertEqual(counts["traded"],.number(4))
        XCTAssertEqual(counts["flat"],.number(1))
        XCTAssertEqual(counts["unquoted"],.number(1))
        XCTAssertEqual(counts["limit_up"],.number(2))
        XCTAssertEqual(counts["limit_down"],.number(1))
        XCTAssertEqual(counts["median_pct"],.number(2.5))
        XCTAssertEqual(counts["turnover_amount"],.number(15000))
        XCTAssertThrowsError(try NativeObservatory.breadth(rows+rows,east:false))
    }

    func testIncompletePrimaryUsesSecondaryAndPreservesPool() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        try WorkspaceDatabase.prepare(in:root)
        let workspace = NativeWorkspace(database:root.appendingPathComponent("tracking.sqlite3"))
        let previous:JSONValue = .object(["code":.text("sh600519"),"name":.text("样例")])
        try NativeObservatory.save([previous],board:"cn-all",at:NativeObservatory.stamp(),workspace:workspace)
        let feed = NativeFeed(workspace:workspace) { request in
            guard let url = request.url else { throw APIError.offline }
            if url.host == "push2.eastmoney.com" {
                return Data(#"{"rc":0,"data":{"total":1,"diff":[{"f12":"600017","f13":1,"f2":11,"f3":10,"f6":234,"f18":10}]}}"#.utf8)
            }
            if url.path.hasSuffix("getBoardRankList") {
                return Data(#"{"code":0,"data":{"offset":0,"total":2,"rank_list":[{"code":"sh600017","zxj":10,"zdf":3}]}}"#.utf8)
            }
            throw APIError.offline
        }
        let value = try await feed.observe(.overview("CN"),body:nil)
        XCTAssertEqual(value["breadth"]?["source"],.text("eastmoney"))
        XCTAssertEqual(value["breadth"]?["turnover_amount"],.number(234))
        let db = try WorkspaceDatabase(file:workspace.database,write:false)
        XCTAssertEqual(try db.rows("SELECT symbol FROM catalog_members"),[["symbol":.text("sh600519")]])
        do { _ = try await feed.observe(.members("../",0,10),body:nil); XCTFail("invalid board") }
        catch APIError.http(status:422,detail:_) {}
    }

    func testDatedWindowAndAdjustmentIsolation() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        try WorkspaceDatabase.prepare(in:home)
        let workspace = NativeWorkspace(database:home.appendingPathComponent("tracking.sqlite3"))
        let db = try WorkspaceDatabase(file:workspace.marketURL,write:false)
        let now = try Date("2026-06-10T12:00:00+08:00",strategy:.iso8601)
        let raw = try XCTUnwrap(NativeSeries("/api/market/series?symbol=sh600017&period=day&adjustment=raw"))
        let qfq = try XCTUnwrap(NativeSeries("/api/market/series?symbol=sh600017&period=day&adjustment=qfq"))
        let page = Data(#"{"data":{"sh600017":{"day":[["2026-06-05",9,9,9,9,1],["2026-06-09",10,10,10,10,1],["2026-06-10",9,9,9,9,1]]}}}"#.utf8)
        let window = "2026-06-08"..."2026-06-10"
        XCTAssertThrowsError(try qfq.parse(page,workspace:workspace,cutoff:now,window:window))
        _ = try raw.parse(page,workspace:workspace,cutoff:now,window:window)
        XCTAssertEqual(try db.rows("SELECT ts FROM bars"),[["ts":.text("2026-06-09")]])
        let adjusted = Data(#"{"data":{"sh600017":{"qfqday":[["2026-06-09",8,8,8,8,1]]}}}"#.utf8)
        _ = try qfq.parse(adjusted,workspace:workspace,cutoff:now,window:window)
        XCTAssertEqual(try db.rows("SELECT factor FROM adj_factors"),[["factor":.number(0.8)]])
    }

    func testDailyCacheExpiresAtMarketClose() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        try WorkspaceDatabase.prepare(in:home)
        let workspace = NativeWorkspace(database:home.appendingPathComponent("tracking.sqlite3"))
        let rows = [["2026-06-08","9","9","9","9","1"],["2026-06-09","10","10","10","10","1"],["2026-06-10","11","11","11","11","2"]]
        func page(_ stamp:String) throws -> Data {
            let quote = Array(repeating:"",count:30) + [stamp]
            return try JSONSerialization.data(withJSONObject:["data":["sh600017":["day":rows,"qt":["sh600017":quote]]]])
        }
        let final = try page("20260610150000")
        let feed = NativeFeed(workspace:workspace) { _ in final }
        let raw = try XCTUnwrap(NativeSeries("/api/market/series?symbol=sh600017&period=day&adjustment=raw"))
        let close = try Date("2026-06-10T15:00:00+08:00",strategy:.iso8601)
        let before = try await feed.series(raw,now:close.addingTimeInterval(-1))
        XCTAssertEqual(before["rows"]?.arrayValue?.last?["time"],.text("2026-06-09"))
        let db = try WorkspaceDatabase(file:workspace.marketURL,write:false)
        XCTAssertEqual(try db.rows("SELECT last_ts FROM bar_coverage"),[["last_ts":.text("2026-06-09")]])
        XCTAssertThrowsError(try raw.parse(page("20260610156000"),workspace:workspace,cutoff:close))
        let delayed = try raw.parse(page("20260610145959"),workspace:workspace,cutoff:close)
        XCTAssertEqual(delayed["rows"]?.arrayValue?.last?["time"],.text("2026-06-09"))
        XCTAssertEqual(try db.rows("SELECT last_ts FROM bar_coverage"),[["last_ts":.text("2026-06-09")]])
        let after = try await feed.series(raw,now:close)
        XCTAssertEqual(after["rows"]?.arrayValue?.last?["time"],.text("2026-06-10"))
        XCTAssertEqual(try db.rows("SELECT last_ts FROM bar_coverage"),[["last_ts":.text("2026-06-10")]])

        // A backfill started before the close arrives after the closing snapshot.
        let late = Data(#"{"data":{"sh600017":{"day":[["2026-06-05",8,8,8,8,1],["2026-06-09",9,9,9,9,1]]}}}"#.utf8)
        let backfill = try raw.parse(late,workspace:workspace,cutoff:close.addingTimeInterval(-2),window:"2026-06-05"..."2026-06-09")
        XCTAssertEqual(backfill["rows"]?.arrayValue?.last?["close"],.number(10))
        XCTAssertTrue(backfill["source"]?.stringValue?.hasSuffix(" +warehouse") == true)
        let days:Set<String> = ["2026-06-05","2026-06-09","2026-06-10"]
        let saved = try await DecisionPrices.load(symbol:raw.symbol,feed:nil,workspace:workspace,now:close,days:days)
        XCTAssertEqual(saved.prices["2026-06-05"]?.close,8)
        XCTAssertEqual(saved.prices["2026-06-09"]?.close,10)
        XCTAssertEqual(saved.prices["2026-06-10"]?.close,11)
    }

    func testLiveBackfill() async throws {
        guard ProcessInfo.processInfo.environment["FIREWATCH_BACKFILL_LIVE"] == "1" else { throw XCTSkip("仅显式联网") }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        try WorkspaceDatabase.prepare(in:home)
        let workspace = NativeWorkspace(database:home.appendingPathComponent("tracking.sqlite3"))
        let feed = NativeFeed(workspace:workspace)
        await feed.retain(["sh600519"])
        for basis in ["raw","qfq"] {
            let query = try XCTUnwrap(NativeSeries("/api/market/series?symbol=sh600519&period=day&adjustment="+basis))
            try await feed.refill(query,now:Date())
        }
        let db = try WorkspaceDatabase(file:workspace.marketURL,write:false)
        let n = try XCTUnwrap(db.rows("SELECT count(*) AS n FROM adj_factors").first?["n"]?.intValue)
        print("Verified historical sessions",n)
        XCTAssertGreaterThan(n,640)
    }

    func testLiveEmptyCatalog() async throws {
        guard ProcessInfo.processInfo.environment["FIREWATCH_TENCENT_LIVE"] == "1" else { throw XCTSkip("仅显式联网") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        try WorkspaceDatabase.prepare(in:root)
        let workspace = NativeWorkspace(database:root.appendingPathComponent("tracking.sqlite3"))
        let api = APIClient(clientID:UUID().uuidString.lowercased())

        await api.useWorkspace(workspace,feed:NativeFeed(workspace:workspace))
        let base = "/api/market/observatory/"
        let value:ObservatoryOverviewDTO = try await api.requestCodable(base+"overview?market=CN")
        let full = try XCTUnwrap(value.breadth,value.warnings?.joined() ?? "")
        let n = try XCTUnwrap(full.total)
        XCTAssertGreaterThan(n,1000)
        XCTAssertEqual(n,(full.traded ?? 0)+(full.unquoted ?? 0))
        let pool = try await api.stockPool(market:"CN",query:"",concept:"",tag:"",offset:0,limit:10,account:"default")
        XCTAssertEqual(pool.total,n)
        let board = try XCTUnwrap(value.industries?.first?.boardId)
        XCTAssertFalse(value.concepts?.isEmpty ?? true)
        let members:ObservatoryBoardMembersDTO = try await api.requestCodable(base+"board-members?board="+board+"&limit=10")
        let first = try XCTUnwrap(members.rows?.first?.symbol)
        let result = try await api.request(base+"watchlist-enrich",method:"POST",body:.object(["symbols":.array([.text(first)])]))
        XCTAssertEqual(result["industries"]?[first]?["board_id"],.text(board))
        XCTAssertNotNil(result["quotes"]?[first]?["price"]?.doubleValue)
        print("Native catalog, complete breadth and industry verified:",n,value.industries?.count ?? 0,value.concepts?.count ?? 0)
    }
}
