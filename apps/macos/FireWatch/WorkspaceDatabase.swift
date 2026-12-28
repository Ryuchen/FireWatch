import Foundation
import SQLite3

/// Short, independent transactions over the local WAL database.
/// Only prepare(in:upgrade:) may initialize or migrate a workspace.
final class WorkspaceDatabase {
    static let trackingVersion = 2
    private let handle: OpaquePointer
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    convenience init(file: URL, write: Bool) throws {
        try self.init(path:file.path,write:write)
    }

    private init(path:String,write:Bool) throws {
        var db: OpaquePointer?
        // The first reader after a clean shutdown may need to recreate the WAL sidecars.
        let flags = SQLITE_OPEN_READWRITE
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw APIError.http(status: 503, detail: "不能打开本机工作区，请检查数据目录。")
        }
        handle = db
        sqlite3_busy_timeout(db, 2000)
        try rows("PRAGMA foreign_keys = ON")
        if !write { try rows("PRAGMA query_only = ON") }
    }

    deinit { sqlite3_close(handle) }

    static func prepare(in directory: URL, upgrade:Bool = false) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, version) in [("tracking", trackingVersion), ("market", 0)] {
            let target = directory.appendingPathComponent(name + ".sqlite3")
            if !files.fileExists(atPath: target.path) {
                guard !["-wal", "-journal", "-shm"].contains(where: { files.fileExists(atPath: target.path + $0) }),
                      let url = NativeWorkspace.resources.url(forResource: name, withExtension: "sql") else {
                    throw APIError.http(status: 409, detail: "缺少数据库或有未恢复的日志，已停止初始化。")
                }
                // Publish only a complete, closed database. A second process must never replace the winner.
                let staging = directory.appendingPathComponent(".init-\(UUID().uuidString)")
                try Data().write(to: staging, options: .withoutOverwriting)
                defer { try? files.removeItem(at: staging) }
                try build(at: staging, sql: String(contentsOf: url, encoding: .utf8), version: version)
                try files.linkItem(at: staging, to: target)
            }
            let db = try WorkspaceDatabase(file: target, write: false)
            let actual = try db.rows("PRAGMA user_version").first?["user_version"]?.intValue
            guard let actual, (0...version).contains(actual) else {
                throw APIError.http(status: 409, detail: "数据版本较新，已停止打开工作区，请升级应用。")
            }
        }
        if upgrade {
            try upgradeTracking(directory.appendingPathComponent("tracking.sqlite3"))
        }
    }

    private static func upgradeTracking(_ file:URL) throws {
        let invalid = APIError.http(status:409,detail:"无法安全升级旧工作区，已保留原库。请核对备份与版本。")
        guard let url = NativeWorkspace.resources.url(forResource:"tracking",withExtension:"sql"),
              try file.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else { throw invalid }
        let template = try WorkspaceDatabase(path:":memory:",write:true)
        let sql = try String(contentsOf:url,encoding:.utf8)
        guard sqlite3_exec(template.handle,sql,nil,nil,nil) == SQLITE_OK else { throw invalid }
        let db = try WorkspaceDatabase(file:file,write:true)
        guard let version = try db.rows("PRAGMA user_version").first?["user_version"]?.intValue,
              (0...trackingVersion).contains(version) else { throw invalid }
        let columns = """
            SELECT t.name AS tbl,p.name AS col,p.type,p.pk,p."notnull" AS required FROM sqlite_schema t
            JOIN pragma_table_info(t.name) p WHERE t.type='table' AND t.name NOT LIKE 'sqlite_%' ORDER BY t.name,p.cid
            """
        let expected = try template.rows(columns)
        let migrations = "SELECT version,name FROM schema_migrations ORDER BY version"
        let history = try template.rows(migrations)
        let decisionSchema = """
            SELECT name,sql FROM sqlite_schema WHERE sql IS NOT NULL AND
              (tbl_name='decisions' OR tbl_name GLOB 'decision_*' OR tbl_name='ledger_occurrences')
            ORDER BY name
            """
        let added = try template.rows(decisionSchema)
        let objects = try template.rows("SELECT name,sql FROM sqlite_schema WHERE type IN ('table','index') AND sql IS NOT NULL AND name NOT LIKE 'sqlite_%' ORDER BY type DESC,rowid")
        let additions = [
            "agent_settings":("name","TEXT NOT NULL DEFAULT 'FireWatch Agent'"),
            "ledger_fee_rules":("cny_buy_schedule","INTEGER NOT NULL DEFAULT 0"),
            "paper_strategy_lots":("last_fill_id","INTEGER"),
            "portfolio_runs":("strategy_label","TEXT"),
            "evolution_campaigns":("names","TEXT NOT NULL DEFAULT '{}'")
        ]
        try db.transaction(write:true,schema:version) {
            let existing = Set(try db.rows("SELECT name FROM sqlite_schema").compactMap { $0["name"]?.stringValue })
            guard !existing.isDisjoint(with:["users","tracking_tasks","paper_wallets","agent_settings"]),
                  try db.rows("SELECT 1 FROM sqlite_schema WHERE type='trigger' LIMIT 1").isEmpty else { throw invalid }
            let actual = try db.rows(columns)
            guard try db.rows(decisionSchema) == (version < 2 ? [] : added) else { throw invalid }
            var steps = [String]()
            for item in objects {
                guard let name = item["name"]?.stringValue, let create = item["sql"]?.stringValue else { throw invalid }
                if !existing.contains(name) {
                    guard version == 0 || (version == 1 && added.contains(item)) else { throw invalid }
                    steps.append(create)
                }
            }
            for (table,(field,definition)) in additions where existing.contains(table) {
                if !actual.contains(where:{ $0["tbl"] == .text(table) && $0["col"] == .text(field) }) {
                    guard version == 0 else { throw invalid }
                    steps.append("ALTER TABLE \(table) ADD COLUMN \(field) \(definition)")
                }
            }
            if existing.contains("community_skills") {
                guard !existing.contains("legacy_community_skills") else { throw invalid }
                steps.append("""
                    INSERT INTO scoped_community_skills(owner,id,name,summary,version,source,license,compatibility,instructions,enabled)
                    SELECT '',id,name,summary,version,source,license,compatibility,instructions,enabled FROM community_skills
                    """)
                steps.append("ALTER TABLE community_skills RENAME TO legacy_community_skills")
            }
            let recorded = existing.contains("schema_migrations") ? try db.rows(migrations) : []
            guard recorded == Array(history.prefix(version)) else { throw invalid }
            if recorded.isEmpty { steps.append("INSERT INTO schema_migrations VALUES(1,'baseline-schema',unixepoch())") }
            if version < 2 {
                steps.append("INSERT INTO schema_migrations VALUES(2,'decision-loop',unixepoch())")
                steps.append("PRAGMA user_version=2")
            }
            let tables = Set(expected.compactMap { $0["tbl"]?.stringValue })
            func validate(_ layout:[[String:JSONValue]]) throws {
                guard expected == layout.filter({ tables.contains($0["tbl"]?.stringValue ?? "") }) else { throw invalid }
            }
            if steps.isEmpty { return try validate(actual) }
            let backup = file.deletingLastPathComponent().appendingPathComponent("BeforeUpgrade-"+UUID().uuidString)
            try FileManager.default.createDirectory(at:backup,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            let dest = backup.appendingPathComponent(file.lastPathComponent)
            try Data().write(to:dest,options:.withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:dest.path)
            let reader = try WorkspaceDatabase(file:file,write:false)
            let copy = try WorkspaceDatabase(file:dest,write:true)
            guard let job = sqlite3_backup_init(copy.handle,"main",reader.handle,"main") else { throw invalid }
            let status = sqlite3_backup_step(job,-1)
            guard sqlite3_backup_finish(job) == SQLITE_OK, status == SQLITE_DONE,
                  try copy.rows("PRAGMA integrity_check").first?["integrity_check"] == .text("ok") else { throw invalid }
            for step in steps { try db.rows(step) }
            try validate(db.rows(columns))
            guard try db.rows(migrations) == history, try db.rows(decisionSchema) == added,
                  try db.rows("PRAGMA foreign_key_check").isEmpty,
                  try db.rows("PRAGMA integrity_check").first?["integrity_check"] == .text("ok") else { throw invalid }
        }
    }

    private static func build(at file: URL, sql: String, version: Int) throws {
        let db = try WorkspaceDatabase(file: file, write: true)
        try db.transaction(write: true, schema: 0) {
            guard sqlite3_exec(db.handle, sql, nil, nil, nil) == SQLITE_OK else { throw db.failure() }
        }
        try db.transaction(write: false, schema: version) {
            guard try db.rows("PRAGMA quick_check").first?["quick_check"] == .text("ok") else { throw db.failure() }
        }
        try db.rows("PRAGMA journal_mode = WAL")
    }

    func transaction<T>(write: Bool, schema: Int = trackingVersion, _ operation: () throws -> T) throws -> T {
        try rows(write ? "BEGIN IMMEDIATE" : "BEGIN")
        var committed = false
        defer {
            if !committed { sqlite3_exec(handle, "ROLLBACK", nil, nil, nil) }
        }
        guard try rows("PRAGMA user_version").first?["user_version"] == .number(Double(schema)) else {
            throw APIError.http(status: 409, detail: "工作区版本不兼容，已停止读写。")
        }
        let result = try operation()
        try rows("COMMIT")
        committed = true
        return result
    }

    var changes: Int { Int(sqlite3_changes(handle)) }

    private func failure() -> APIError {
        switch sqlite3_errcode(handle) {
        case SQLITE_BUSY, SQLITE_LOCKED:
            return .http(status: 503, detail: "工作区正忙，请稍后刷新。")
        default:
            return .http(status: 500, detail: "本机工作区读写失败，请检查数据库。")
        }
    }

    func archivedRun(_ identifiers: [String]) throws -> JSONValue {
        let blobs = try runBlobs(identifiers)
        return try NativePerformance.detail(input: blobs.0, archived: blobs.1)
    }

    func runBlobs(_ identifiers: [String]) throws -> (Data, Data) {
        return try binaryPair("SELECT input,result FROM portfolio_runs WHERE client=? AND account=? AND id=?", identifiers)
    }

    func binaryPair(_ sql: String, _ identifiers: [String]) throws -> (Data, Data) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw failure()
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_parameter_count(statement) == identifiers.count else { throw APIError.invalidResponse }
        for (offset, value) in identifiers.enumerated() {
            guard sqlite3_bind_text(statement, Int32(offset + 1), value, Int32(value.utf8.count), Self.transient) == SQLITE_OK else {
                throw failure()
            }
        }
        switch sqlite3_step(statement) {
        case SQLITE_DONE: throw APIError.http(status: 404, detail: "找不到回测记录")
        case SQLITE_ROW: break
        default: throw failure()
        }
        func blob(_ column: Int32) throws -> Data {
            let size = Int(sqlite3_column_bytes(statement, column))
            guard size > 0, size < 128 * 1024 * 1024, let bytes = sqlite3_column_blob(statement, column) else {
                throw APIError.invalidResponse
            }
            return Data(bytes: bytes, count: size)
        }
        return try (blob(0), blob(1))
    }

    @discardableResult
    func rows(_ sql: String, _ args: [String] = [], blobs: [Data] = []) throws -> [[String: JSONValue]] {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else {
            throw failure()
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_parameter_count(statement) == args.count + blobs.count else {
            throw APIError.invalidResponse
        }
        for (i, text) in args.enumerated() {
            guard sqlite3_bind_text(statement, Int32(i + 1), text, Int32(text.utf8.count), Self.transient) == SQLITE_OK else {
                throw failure()
            }
        }
        for (index, blob) in blobs.enumerated() {
            let result = blob.withUnsafeBytes {
                sqlite3_bind_blob(statement, Int32(args.count + index + 1), $0.baseAddress, Int32($0.count), Self.transient)
            }
            guard result == SQLITE_OK else { throw failure() }
        }
        var values = [[String: JSONValue]]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return values
            case SQLITE_ROW:
                var row = [String: JSONValue]()
                for i in 0..<sqlite3_column_count(statement) {
                    let key = String(cString: sqlite3_column_name(statement, i))
                    switch sqlite3_column_type(statement, i) {
                    case SQLITE_TEXT:
                        guard let bytes = sqlite3_column_text(statement, i),
                              let text = String(bytes: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, i))),
                                                encoding: .utf8) else { throw APIError.invalidResponse }
                        row[key] = .text(text)
                    case SQLITE_FLOAT: row[key] = .number(sqlite3_column_double(statement, i))
                    case SQLITE_INTEGER:
                        guard let value = Double(exactly: sqlite3_column_int64(statement, i)) else { throw APIError.invalidResponse }
                        row[key] = .number(value)
                    case SQLITE_NULL: row[key] = .null
                    default: throw APIError.invalidResponse
                    }
                }
                values.append(row)
            default:
                if sqlite3_errcode(handle) == SQLITE_CONSTRAINT {
                    throw APIError.http(status: 409, detail: "记录已存在或关联数据已改变，请重新加载。")
                }
                throw failure()
            }
        }
    }
}
