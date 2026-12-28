import Foundation
import OSLog

struct NativeStation: Sendable {
    let workspace: NativeWorkspace
    let feed: NativeFeed

    struct Job {
        let keys: [String]
        let attempt: Int
        let expiry: Int
        let settings: JSONValue
        let brief: NativeBrief
        let snapshot: JSONValue
        var scope: [String] { Array(keys.prefix(2)) }
        var day: String { keys[2] }
    }

    private func settings(_ row: NativeBrief.Row, db: WorkspaceDatabase, scope: [String]) throws -> JSONValue {
        guard var config = try NativeWorkspace.decode(row["scope"]).objectValue else { throw APIError.invalidResponse }
        config["times"] = try NativeWorkspace.decode(row["times"])
        if scope[0].hasPrefix("user:") {
            guard try db.rows("SELECT 1 FROM brokerage_accounts WHERE id=? AND user=?",
                              [scope[1],String(scope[0].dropFirst(5))]).count == 1 else { throw APIError.unauthorized }
            config["watch"] = .array(try db.rows("SELECT symbol FROM brokerage_watch WHERE account=? ORDER BY rowid",
                                                [scope[1]]).compactMap { $0["symbol"] })
        }
        return .object(config)
    }

    private func clock(_ date: Date) -> (day:String, time:String) {
        let stamp = date.ISO8601Format(PortfolioHistory.stampFormat)
        return (String(stamp.prefix(10)),String(stamp.dropFirst(11).prefix(5)))
    }

    func claim(at now: Date) throws -> Job? {
        let (day,time) = clock(now)
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = NativeStrategy.zone
        guard !calendar.isDateInWeekend(now), time < "09:15" || time > "15:00",
              let closed = try NativeWorkspace.resource("ResearchCatalog")["holidays"]?[String(day.prefix(4))]?.arrayValue,
              !closed.contains(.text(day)) else { return nil }
        let kind = time < "09:15" ? "pre" : "post"
        let db = try WorkspaceDatabase(file:workspace.database,write:true)
        let stamp = Int(now.timeIntervalSince1970)
        return try db.transaction(write:true) {
            let rows = try db.rows("""
                SELECT s.* FROM station_schedules s LEFT JOIN station_runs r
                ON r.client=s.client AND r.account=s.account AND r.session_day=? AND r.kind=?
                WHERE s.enabled=1 AND (r.status IS NULL OR (r.status!='done' AND r.retry_at<=?))
                ORDER BY s.client,s.account
                """,[day,kind,String(stamp)])
            for row in rows {
                guard let client = row["client"]?.stringValue, let account = row["account"]?.stringValue else { continue }
                let scope = [client,account], keys = scope + [day,kind]
                let config = try settings(row,db:db,scope:scope)
                guard config["daily"] == .bool(true), let due = config["times"]?[kind]?.stringValue, time >= due else { continue }
                guard var input = config.objectValue else { throw APIError.invalidResponse }
                input["kind"] = .text(kind)
                input["market"] = .text("CN")
                input["model"] = .bool(false)
                let brief = try NativeBrief(.object(input),now:now)
                let snapshot = try brief.snapshot(db,scope:scope,day:day)
                let updated = try db.rows("""
                    INSERT INTO station_runs VALUES(?,?,?,?,'running',1,?)
                    ON CONFLICT(client,account,session_day,kind) DO UPDATE
                    SET status='running',attempt=attempt+1,retry_at=excluded.retry_at RETURNING attempt
                    """,keys + [String(stamp+120)])
                guard let attempt = updated.first?["attempt"]?.intValue else { throw APIError.invalidResponse }
                return Job(keys:keys,attempt:attempt,expiry:stamp+120,settings:config,brief:brief,snapshot:snapshot)
            }
            return nil
        }
    }

    @discardableResult
    func finish(_ job: Job, metrics: [String:NativeBrief.Row]?, at now: Date) throws -> Bool {
        let (day,time) = clock(now), stamp = Int(now.timeIntervalSince1970)
        let db = try WorkspaceDatabase(file:workspace.database,write:true)
        return try db.transaction(write:true) {
            let claimed = try db.rows("""
                UPDATE station_runs SET status='waiting',retry_at=?
                WHERE client=? AND account=? AND session_day=? AND kind=? AND status='running'
                AND attempt=? AND retry_at=? RETURNING attempt
                """,[String(stamp+90)] + job.keys + [String(job.attempt),String(job.expiry)])
            guard !claimed.isEmpty, day == job.day, stamp < job.expiry, let metrics,
                  let recorded = metrics[job.brief.anchor]?["date"]?.stringValue,
                  job.brief.kind == "pre" ? (time < "09:15" && recorded < day) : recorded == day,
                  let row = try db.rows("SELECT * FROM station_schedules WHERE client=? AND account=? AND enabled=1",job.scope).first,
                  try settings(row,db:db,scope:job.scope) == job.settings,
                  try job.brief.snapshot(db,scope:job.scope,day:day) == job.snapshot else { return false }
            var report = try job.brief.compile(job.snapshot,metrics:metrics,now:now)
            report["origin"] = .text("scheduled")
            _ = try job.brief.save(.object(report),against:job.snapshot,db:db,scope:job.scope)
            try db.rows("UPDATE station_runs SET status='done' WHERE client=? AND account=? AND session_day=? AND kind=?",job.keys)
            return true
        }
    }

    func run() async {
        let log = Logger(subsystem:"FireWatch",category:"station")
        while !Task.isCancelled {
            await feed.refreshCalendar()
            do {
                let now = Date()
                if let job = try claim(at:now) {
                    do {
                        let index = try await job.brief.read(job.brief.anchor,feed:feed)
                        let metrics = try await job.brief.collect(job.snapshot,index:index,feed:feed,deadline:now.addingTimeInterval(70))
                        let result = Date().timeIntervalSince(now) < 70 && !Task.isCancelled ? metrics : nil
                        try finish(job,metrics:result,at:Date())
                    } catch {
                        try finish(job,metrics:nil,at:Date())
                        throw error
                    }
                    continue
                }
            } catch {
                log.error("定时报告未完成，稍后重试。")
            }
            do { try await Task.sleep(for:.seconds(15)) } catch { return }
        }
    }
}
