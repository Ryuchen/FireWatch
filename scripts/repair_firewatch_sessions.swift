// Run explicitly, never at app launch. The source and backup stay on this Mac.
import Foundation
import SQLite3

enum Check: Error { case database(Int32), unsupportedTrackingVersion, incompatible, backup, unchanged, usage }

final class Database {
    let handle: OpaquePointer
    init(_ file: URL, _ mode: Int32) throws {
        var db: OpaquePointer?
        guard let parent = realpath(file.deletingLastPathComponent().path, nil) else { throw Check.incompatible }
        defer { free(parent) }
        let path = String(cString: parent) + "/" + file.lastPathComponent
        guard sqlite3_open_v2(path, &db, mode | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK, let db else {
            let code = sqlite3_extended_errcode(db)
            sqlite3_close(db)
            throw Check.database(code)
        }
        handle = db
        sqlite3_busy_timeout(db, 2500)
    }
    deinit { sqlite3_close(handle) }

    func run(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw Check.database(sqlite3_extended_errcode(handle)) }
    }

    func scalar(_ sql: String) throws -> String {
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(handle, sql, -1, &query, nil) == SQLITE_OK,
              sqlite3_step(query) == SQLITE_ROW, let bytes = sqlite3_column_text(query, 0) else { throw Check.database(sqlite3_extended_errcode(handle)) }
        let value = String(cString: bytes)
        guard sqlite3_step(query) == SQLITE_DONE else { throw Check.incompatible }
        return value
    }

    func save(_ file: URL) throws {
        let copy = try Database(file, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard let backup = sqlite3_backup_init(copy.handle, "main", handle, "main") else { throw Check.backup }
        let status = sqlite3_backup_step(backup, -1)
        guard sqlite3_backup_finish(backup) == SQLITE_OK, status == SQLITE_DONE,
              try copy.scalar("PRAGMA integrity_check") == "ok" else { throw Check.backup }
    }
}

let files = FileManager.default
let home = files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/FireWatch")
let orphan = "NOT EXISTS(SELECT 1 FROM users WHERE users.id=sessions.user)"
let valid = "SELECT count(*) FROM sessions WHERE NOT " + orphan

func repair(_ directory: URL, apply: Bool) throws {
    let path = directory.appendingPathComponent("tracking.sqlite3")
    let db = try Database(path, SQLITE_OPEN_READWRITE)
    try db.run("PRAGMA foreign_keys=ON; PRAGMA trusted_schema=OFF; BEGIN IMMEDIATE")
    var committed = false
    defer { if !committed { sqlite3_exec(db.handle, "ROLLBACK", nil, nil, nil) } }
    guard try db.scalar("PRAGMA user_version") == "1" else { throw Check.unsupportedTrackingVersion }
    guard try db.scalar("PRAGMA integrity_check") == "ok" else { throw Check.incompatible }
    let issues = try db.scalar("SELECT count(*) FROM pragma_foreign_key_check")
    if issues == "0" { print("No repair needed"); return }
    guard issues == "1",
          try db.scalar("SELECT count(*) FROM pragma_foreign_key_check WHERE [table]='sessions' AND parent='users'") == "1",
          try db.scalar("SELECT count(*) FROM sessions WHERE " + orphan) == "1",
          try db.scalar("SELECT count(*) FROM sqlite_schema WHERE type='trigger' AND tbl_name='sessions'") == "0",
          try db.scalar("SELECT count(*) FROM sqlite_schema s JOIN pragma_foreign_key_list(s.name) p WHERE s.type='table' AND p.[table]='sessions'") == "0"
    else { throw Check.incompatible }
    let count = try db.scalar(valid)
    let backup = directory.deletingLastPathComponent().appendingPathComponent("SessionBackup-" + UUID().uuidString)
    try files.createDirectory(at: backup, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    print("Backup: \(backup.path)")
    for file in ["tracking.sqlite3","market.sqlite3"] {
        let source = try Database(directory.appendingPathComponent(file), SQLITE_OPEN_READONLY)
        let dest = backup.appendingPathComponent(file)
        try source.save(dest)
        let check = try Database(dest, SQLITE_OPEN_READONLY)
        guard try check.scalar("SELECT count(*) FROM pragma_foreign_key_check") == (file == "tracking.sqlite3" ? "1" : "0")
        else { throw Check.backup }
        if file == "tracking.sqlite3" {
            guard try check.scalar(valid) == count, try check.scalar("SELECT count(*) FROM sessions WHERE " + orphan) == "1"
            else { throw Check.backup }
        }
    }
    if !apply {
        print("Backup verified. Source unchanged.")
        return
    }
    try db.run("DELETE FROM sessions WHERE " + orphan)
    guard sqlite3_total_changes(db.handle) == 1, try db.scalar(valid) == count,
          try db.scalar("SELECT count(*) FROM pragma_foreign_key_check") == "0",
          try db.scalar("PRAGMA integrity_check") == "ok" else { throw Check.unchanged }
    try db.run("COMMIT")
    committed = true
    print("One orphan archived, all valid sessions retained. Integrity and foreign keys OK.")
}

func selfTest() throws {
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let dir = root.appendingPathComponent("data")
    try files.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }
    let db = try Database(dir.appendingPathComponent("tracking.sqlite3"), SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
    try db.run("""
        PRAGMA journal_mode=WAL; PRAGMA user_version=1; PRAGMA foreign_keys=OFF;
        CREATE TABLE users(id TEXT PRIMARY KEY);
        CREATE TABLE sessions(token BLOB PRIMARY KEY,user TEXT REFERENCES users(id),expires INTEGER);
        INSERT INTO users VALUES ('known');
        INSERT INTO sessions VALUES (X'11','known',100),(X'22','missing',200);
        """)
    let market = try Database(dir.appendingPathComponent("market.sqlite3"), SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
    try market.run("CREATE TABLE records(id TEXT)")
    try db.run("PRAGMA user_version=2")
    do { try repair(dir, apply: true); throw Check.unchanged } catch Check.unsupportedTrackingVersion {}
    try db.run("PRAGMA user_version=1")
    try repair(dir, apply: false)
    guard try db.scalar("SELECT count(*) FROM sessions") == "2" else { throw Check.unchanged }
    try db.run("INSERT INTO sessions VALUES (X'33','unknown',300)")
    do { try repair(dir, apply: true); throw Check.unchanged } catch Check.incompatible {}
    guard try db.scalar("SELECT count(*) FROM sessions") == "3" else { throw Check.unchanged }
    try db.run("DELETE FROM sessions WHERE token=X'33'")
    try repair(dir, apply: true)
    try repair(dir, apply: true)
    guard try db.scalar("SELECT hex(token) FROM sessions") == "11" else { throw Check.unchanged }
}

umask(0o077)
do {
    switch Array(CommandLine.arguments.dropFirst()) {
    case ["--self-test"]: try selfTest()
    case ["--apply"]: try repair(home.appendingPathComponent("data"), apply: true)
    default: throw Check.usage
    }
} catch Check.unsupportedTrackingVersion {
    print("Stopped. This repair supports only tracking schema version 1. The database was left unchanged.")
    exit(1)
} catch {
    print("Stopped without committing changes: \(error)")
    exit(1)
}
