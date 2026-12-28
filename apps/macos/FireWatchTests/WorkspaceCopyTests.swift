import Foundation
import SQLite3
import XCTest
@testable import FireWatch

final class WorkspaceCopyTests: XCTestCase {
    private func copy(_ file: URL, to destination: URL) throws {
        let files = FileManager.default
        func exists(_ suffix: String) -> Bool { files.fileExists(atPath:file.path + suffix) }
        let conflict = APIError.http(status:409,detail:"数据库正在变化或存在待恢复的事务，已停止副本检查。")
        guard !exists("-journal") else { throw conflict }
        // A read-only SQLite connection may need to create missing WAL sidecars after a clean shutdown.
        if !exists("-wal") || !exists("-shm") {
            let parts = exists("-wal") ? ["","-wal"] : [""]
            for part in parts {
                let path = destination.path + part
                try files.copyItem(atPath:file.path + part,toPath:path)
                guard try files.attributesOfItem(atPath:path)[.type] as? FileAttributeType == .typeRegular else { throw conflict }
            }
            guard parts.allSatisfy({ files.contentsEqual(atPath:file.path + $0,andPath:destination.path + $0) }),
                  exists("-wal") == parts.contains("-wal"), !exists("-journal") else { throw conflict }
            return
        }
        var source: OpaquePointer?, result: OpaquePointer?
        defer { sqlite3_close(result); sqlite3_close(source) }
        guard sqlite3_open_v2(file.path,&source,SQLITE_OPEN_READONLY,nil) == SQLITE_OK,
              sqlite3_db_readonly(source,"main") == 1,
              sqlite3_open_v2(destination.path,&result,SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,nil) == SQLITE_OK,
              let backup = sqlite3_backup_init(result,"main",source,"main") else { throw APIError.offline }
        let status = sqlite3_backup_step(backup,-1)
        guard sqlite3_backup_finish(backup) == SQLITE_OK, status == SQLITE_DONE else { throw APIError.invalidResponse }
    }

    func testCopyLeavesSourceUntouchedAndReadsOnlyCommittedWAL() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("source")
        defer { try? files.removeItem(at:root) }
        try WorkspaceDatabase.prepare(in:home)
        let market = home.appendingPathComponent("market.sqlite3")
        let closed = home.appendingPathComponent("closed.sqlite3")
        try files.copyItem(at:market,to:closed)
        let before = try files.contentsOfDirectory(atPath:home.path).sorted()
        let snapshot = root.appendingPathComponent("snapshot.sqlite3")
        try copy(closed,to:snapshot)
        XCTAssertEqual(try files.contentsOfDirectory(atPath:home.path).sorted(),before)
        let db = try WorkspaceDatabase(file:snapshot,write:false)
        XCTAssertEqual(try db.rows("SELECT count(*) AS n FROM bars"),[["n":.number(0)]])

        let writer = try WorkspaceDatabase(file:market,write:true)
        try writer.rows("CREATE TABLE copy_probe AS SELECT 1 AS n")
        try writer.transaction(write:true,schema:0) {
            try writer.rows("INSERT INTO copy_probe VALUES(2)")
            let open = root.appendingPathComponent("open.sqlite3")
            let wal = URL(fileURLWithPath:market.path+"-wal")
            let shm = URL(fileURLWithPath:market.path+"-shm")
            let log = try Data(contentsOf:wal), index = try Data(contentsOf:shm)
            try copy(market,to:open)
            XCTAssertEqual(try Data(contentsOf:wal),log)
            XCTAssertEqual(try Data(contentsOf:shm),index)
            let snapshot = try WorkspaceDatabase(file:open,write:false)
            XCTAssertEqual(try snapshot.rows("SELECT n FROM copy_probe"),[["n":.number(1)]])

            let detached = home.appendingPathComponent("detached.sqlite3")
            try files.copyItem(at:market,to:detached)
            try log.write(to:URL(fileURLWithPath:detached.path+"-wal"))
            let recovered = root.appendingPathComponent("recovered.sqlite3")
            try copy(detached,to:recovered)
            let local = try WorkspaceDatabase(file:recovered,write:false)
            XCTAssertEqual(try local.rows("SELECT n FROM copy_probe"),[["n":.number(1)]])
            XCTAssertFalse(files.fileExists(atPath:detached.path+"-shm"))
        }
        try Data([1]).write(to:URL(fileURLWithPath:closed.path+"-journal"))
        XCTAssertThrowsError(try copy(closed,to:root.appendingPathComponent("blocked.sqlite3"))) { error in
            guard case APIError.http(status:409,detail:_) = error else { return XCTFail("应拒绝尚待恢复的事务日志") }
        }
    }

    @MainActor
    func copiedWorkspace() throws -> URL {
        guard ProcessInfo.processInfo.environment["FIREWATCH_VERIFY_LOCAL_COPY"] == "1" else {
            throw XCTSkip("仅在本机显式启用旧库副本核对")
        }
        let files = FileManager.default
        let source = files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/FireWatch/data")
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        addTeardownBlock { try FileManager.default.removeItem(at:root) }
        for file in ["tracking.sqlite3","market.sqlite3"] {
            let dest = root.appendingPathComponent(file)
            try copy(source.appendingPathComponent(file),to:dest)
            let db = try WorkspaceDatabase(file:dest,write:false)
            guard try db.rows("PRAGMA integrity_check").first?["integrity_check"] == .text("ok") else {
                throw APIError.http(status:422,detail:"正式库副本完整性检查失败")
            }
            guard try db.rows("PRAGMA foreign_key_check").isEmpty else {
                throw APIError.http(status:422,detail:"正式库副本外键检查失败")
            }
        }
        try WorkspaceDatabase.prepare(in:root,upgrade:true)
        return root
    }

    @MainActor
    func testReadOnlyLocalCopy() async throws {
        let root = try copiedWorkspace()
        let template = root.appendingPathComponent("schema")
        try WorkspaceDatabase.prepare(in:template)
        for file in ["tracking.sqlite3","market.sqlite3"] {
            let db = try WorkspaceDatabase(file:root.appendingPathComponent(file),write:false)
            let schema = try WorkspaceDatabase(file:template.appendingPathComponent(file),write:false)
            let layout = "SELECT s.name AS t,p.name AS c,p.type FROM sqlite_schema s JOIN pragma_table_info(s.name) p WHERE s.type='table' AND s.name NOT LIKE 'sqlite_%' ORDER BY t,c"
            let columns = try db.rows(layout)
            for column in try schema.rows(layout) {
                guard columns.contains(column) else { return XCTFail("正式库缺少表或字段，需单独升级") }
            }
        }
        let db = try WorkspaceDatabase(file:root.appendingPathComponent("tracking.sqlite3"),write:false)
        let workspace = NativeWorkspace(database:root.appendingPathComponent("tracking.sqlite3"))
        _ = try workspace.warehouse()
        let market = try WorkspaceDatabase(file:workspace.marketURL,write:false)
        for row in try market.rows("SELECT payload FROM market_snapshots") {
            _ = try NativeWorkspace.decode(row["payload"])
        }
        for row in try market.rows("SELECT ts AS time,open,high,low,close,volume FROM bars") {
            guard Bar(value:.object(row)) != nil else { throw APIError.invalidResponse }
        }
        try db.transaction(write:false) {
            for var row in try db.rows("SELECT id,name,broker,buy_bps,sell_bps,minimum FROM brokerage_accounts") {
                guard let id = row["id"]?.stringValue else { throw APIError.invalidResponse }
                let stocks = try db.rows("SELECT symbol,name,sector FROM brokerage_watch WHERE account=? ORDER BY rowid",[id])
                row["stocks"] = .array(stocks.map(JSONValue.object))
                guard AppModel.account(from:.object(row))?.stocks.count == stocks.count else { throw APIError.invalidResponse }
            }
            for row in try db.rows("SELECT payload FROM brokerage_reference") {
                _ = try NativeWorkspace.decode(row["payload"])
            }
            for row in try db.rows("SELECT stocks FROM research_portfolios") {
                guard try NativeWorkspace.decode(row["stocks"]).arrayValue != nil else { throw APIError.invalidResponse }
            }
            for row in try db.rows("SELECT client,account,currency,cash FROM paper_wallets") {
                guard let client = row["client"]?.stringValue, let account = row["account"]?.stringValue else { throw APIError.invalidResponse }
                let paper = NativePaper(db:db,owner:client,account:account)
                let view = try paper.execute(.account,body:nil)
                guard view["wallets"]?.arrayValue?.first(where:{ $0["currency"] == row["currency"] })?["cash"] == row["cash"] else {
                    throw APIError.invalidResponse
                }
            }
            for row in try db.rows("SELECT client,account,id FROM portfolio_runs") {
                guard let client = row["client"]?.stringValue, let account = row["account"]?.stringValue, let id = row["id"]?.stringValue else {
                    throw APIError.invalidResponse
                }
                let snapshot = try PortfolioOperation.snapshot(id).execute(db,scope:[client,account])
                guard snapshot["hash"] == snapshot["result"]?["input_hash"] else { throw APIError.invalidResponse }
            }
            for row in try db.rows("SELECT client,account,id FROM paper_strategies") {
                guard let client = row["client"]?.stringValue, let account = row["account"]?.stringValue, let id = row["id"]?.stringValue else {
                    throw APIError.invalidResponse
                }
                let plans = PaperStrategies(db:db,scope:[client,account],at:Date(),market:root.appendingPathComponent("market.sqlite3"))
                let data = try plans.execute(.plans(id,nil), input:nil)
                _ = try JSONDecoder().decode([PaperPlanDTO].self,from:JSONEncoder().encode(data))
            }
        }
    }
}
