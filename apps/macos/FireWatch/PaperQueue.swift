import Foundation
import OSLog

extension PaperStrategies {
    func enqueue(_ strategy:String) throws -> JSONValue {
        try own(strategy)
        let (day,next) = try planDays()
        let input = try preparation(strategy,retry:true)
        if let saved = input["existing"] { return saved }
        try db.rows("""
            INSERT INTO paper_strategy_plan_jobs(strategy,signal_day,execution_day,state,retry_at,message)
            VALUES(?,?,?,'waiting',?,'行情不足，系统将在开盘前重试。')
            ON CONFLICT(strategy,signal_day) DO UPDATE SET state='waiting',retry_at=excluded.retry_at,message=excluded.message
            WHERE paper_strategy_plan_jobs.state='failed'
            """,[strategy,day,next,String(Int(at.timeIntervalSince1970))])
        return try jobStatus(strategy)
    }

    func revise(_ strategy:String, previous:Row, payload:JSONValue, orders:[JSONValue]) throws -> JSONValue {
        guard previous["outcome"] == .null, let id = previous["id"]?.stringValue,
              var prior = try NativeWorkspace.decode(previous["payload"]).objectValue, prior["pending_data"] != nil,
              var updated = payload.objectValue else { throw conflict }
        let revision = prior.removeValue(forKey:"revision")?.intValue ?? 0
        guard (0..<Int.max).contains(revision) else { throw invalid }
        var latest = [String:Row]()
        for event in try db.rows("SELECT * FROM paper_strategy_order_events WHERE plan=? ORDER BY seq",[id]) {
            guard let side = event["side"]?.stringValue, let symbol = event["symbol"]?.stringValue else { throw invalid }
            latest[side+symbol] = event
        }
        func record(_ order:JSONValue,_ state:String) throws {
            guard let key = order["id"]?.stringValue, let symbol = order["symbol"]?.stringValue, let side = order["side"]?.stringValue else { throw invalid }
            try db.rows("INSERT INTO paper_strategy_order_events(plan,order_id,symbol,side,state,at,data) VALUES(?,?,?,?,?,?,?)",
                        [id,key,symbol,side,state,stamp,try json(order)])
        }
        var active = [JSONValue]()
        for order in orders {
            guard var item = order.objectValue, let side = item["side"]?.stringValue, let symbol = item["symbol"]?.stringValue else { throw invalid }
            if let old = latest.removeValue(forKey:side+symbol) {
                item["id"] = old["order_id"]
                let original = try NativeWorkspace.decode(old["data"])
                if old["state"] == .text("withdrawn") || (old["state"] == .text("pending") && original != .object(item)) {
                    try record(.object(item),"pending")
                }
            } else { try record(order,"pending") }
            active.append(.object(item))
        }
        for row in latest.values.sorted(by:{ ($0["seq"]?.intValue ?? 0) < ($1["seq"]?.intValue ?? 0) }) where row["state"] == .text("pending") {
            try record(NativeWorkspace.decode(row["data"]),"withdrawn")
        }
        updated["orders"] = .array(active)
        if prior != updated {
            updated["revision"] = .number(Double(revision+1))
            try db.rows("UPDATE paper_strategy_plans SET payload=? WHERE id=? AND outcome IS NULL",[try json(.object(updated)),id])
        }
        return try describePlan(plan(strategy,id))
    }
}

struct PaperQueue: Sendable {
    let workspace: NativeWorkspace
    let feed: NativeFeed

    struct Job {
        let scope: [String]
        let strategy, day, execution: String
        let claim, lease: Int
    }

    func claim(at now:Date) throws -> Job? {
        let db = try WorkspaceDatabase(file:workspace.database,write:true)
        return try db.transaction(write:true) {
            let stamp = Int(now.timeIntervalSince1970)
            let row = try db.rows("""
                SELECT j.*,s.client,s.account FROM paper_strategy_plan_jobs j JOIN paper_strategies s ON s.id=j.strategy
                WHERE j.state IN ('waiting','checking') AND j.retry_at<=? AND (j.execution_day||'T09:30:00+08:00')>?
                ORDER BY j.retry_at,j.strategy LIMIT 1
                """,[String(stamp),now.ISO8601Format(PortfolioHistory.stampFormat)]).first
            guard let row else { return nil }
            guard let strategy = row["strategy"]?.stringValue, let day = row["signal_day"]?.stringValue,
                  let execution = row["execution_day"]?.stringValue, let client = row["client"]?.stringValue,
                  let account = row["account"]?.stringValue else { throw APIError.invalidResponse }
            let claim = try db.rows("""
                UPDATE paper_strategy_plan_jobs SET state='checking',claim=claim+1,retry_at=?
                WHERE strategy=? AND signal_day=? RETURNING claim
                """,[String(stamp+120),strategy,day]).first?["claim"]?.intValue
            guard let claim else { throw APIError.invalidResponse }
            return Job(scope:[client,account],strategy:strategy,day:day,execution:execution,claim:claim,lease:stamp+120)
        }
    }

    func input(_ job:Job,at now:Date) throws -> JSONValue {
        let db = try WorkspaceDatabase(file:workspace.database,write:false)
        return try db.transaction(write:false) {
            let service = PaperStrategies(db:db,scope:job.scope,at:now,market:workspace.marketURL)
            guard try service.planDays() == (job.day,job.execution) else { throw service.conflict }
            return try service.preparation(job.strategy,retry:true)
        }
    }

    @discardableResult
    func finish(_ job:Job,at now:Date,input:JSONValue? = nil,payload:JSONValue? = nil,failure:String? = nil) throws -> Bool {
        let db = try WorkspaceDatabase(file:workspace.database,write:true)
        return try db.transaction(write:true) {
            let key = [job.strategy,job.day,String(job.claim),String(job.lease)]
            let stamp = Int(now.timeIntervalSince1970)
            let filter = "strategy=? AND signal_day=? AND claim=? AND retry_at=? AND state='checking'"
            guard stamp < job.lease, try !db.rows("SELECT 1 FROM paper_strategy_plan_jobs WHERE "+filter,key).isEmpty else { return false }
            let service = PaperStrategies(db:db,scope:job.scope,at:now,market:workspace.marketURL)
            if let input, let payload, service.stamp < job.execution+"T09:30:00+08:00" {
                guard try service.planDays() == (job.day,job.execution) else { throw service.conflict }
                _ = try service.savePlan(job.strategy,expected:input,payload:payload,retry:true)
                if let pending = payload["pending_data"]?.stringValue {
                    try db.rows("UPDATE paper_strategy_plan_jobs SET state='waiting',message=?,retry_at=? WHERE "+filter,
                                [pending,String(stamp+300)]+key)
                    return false
                }
                try db.rows("DELETE FROM paper_strategy_plan_jobs WHERE "+filter,key)
                return true
            }
            let status = failure == nil ? "waiting" : "failed"
            try db.rows("UPDATE paper_strategy_plan_jobs SET state=?,message=?,retry_at=? WHERE "+filter,
                        [status,failure ?? "行情待补齐，五分钟后重试。",String(stamp+300)]+key)
            return false
        }
    }

    func run() async {
        let log = Logger(subsystem:"FireWatch",category:"paper")
        while !Task.isCancelled {
            do {
                if let job = try claim(at:Date()) {
                    do {
                        let snapshot = try input(job,at:Date())
                        let plan: JSONValue
                        if let saved = snapshot["existing"] { plan = saved }
                        else { plan = try await PaperStrategies.generate(snapshot,workspace:workspace,feed:feed,partialPlan:true) }
                        try Task.checkCancellation()
                        try finish(job,at:Date(),input:snapshot,payload:plan)
                    } catch let error as APIError {
                        try finish(job,at:Date(),failure:error.message)
                    } catch {
                        try finish(job,at:Date())
                    }
                    continue
                }
            } catch { log.error("无法更新模拟计划队列，稍后重试。") }
            do { try await Task.sleep(for:.seconds(5)) } catch { return }
        }
    }
}
