import Foundation

extension PaperStrategies {
    func jobStatus(_ strategy: String) throws -> JSONValue {
        try own(strategy)
        guard let row = try db.rows("""
            SELECT j.*,EXISTS(SELECT 1 FROM paper_strategy_plans p WHERE p.strategy=j.strategy AND p.signal_day=j.signal_day) AS partial
            FROM paper_strategy_plan_jobs j WHERE j.strategy=? AND NOT EXISTS
            (SELECT 1 FROM paper_strategy_plans p WHERE p.strategy=j.strategy AND p.signal_day>j.signal_day)
            ORDER BY j.signal_day DESC LIMIT 1
            """,[strategy]).first else { return .null }
        guard let execution = row["execution_day"]?.stringValue, let state = row["state"]?.stringValue,
              let retry = row["retry_at"]?.doubleValue else { throw invalid }
        let ended = stamp >= execution+"T09:30:00+08:00"
        let status = ended && ["waiting","checking"].contains(state) ? "expired" : state
        let date = Date(timeIntervalSince1970:retry).ISO8601Format(PortfolioHistory.stampFormat)
        return .object(["status":.text(status),"partial_plan":.bool(row["partial"]?.intValue == 1),
                        "signal_day":row["signal_day"] ?? .null,"execution_day":.text(execution),"message":row["message"] ?? .null,
                        "retry_at":status == "waiting" ? .text(date) : .null])
    }

    func events(_ strategy: String, planID: String, order: String) throws -> JSONValue {
        try own(strategy)
        let row = try plan(strategy,planID)
        let list = try db.rows("SELECT state,at,data FROM paper_strategy_order_events WHERE plan=? AND order_id=? ORDER BY seq",[planID,order])
        var events = try list.map { event -> JSONValue in
            .object(["state":event["state"] ?? .null,"at":event["at"] ?? .null,"order":try NativeWorkspace.decode(event["data"])])
        }
        guard let first = events.first?["order"], let day = row["execution_day"]?.stringValue else { throw missing }
        let deadline = day+"T09:45:00+08:00"
        if let last = events.last, last["state"] == .text("pending") && stamp >= deadline {
            events.append(.object(["state":.text("expired"),"at":.text(deadline),"order":last["order"] ?? .null]))
        }
        return .object(["id":.text(order),"plan":.text(planID),"signal_day":row["signal_day"] ?? .null,"execution_day":.text(day),
                        "symbol":first["symbol"] ?? .null,"side":first["side"] ?? .null,"events":.array(events)])
    }

    func orderHistory(_ strategy: String, url: URLComponents) throws -> JSONValue {
        try own(strategy)
        func field(_ key:String) -> String? { url.queryItems?.last { $0.name == key }?.value }
        let state = field("state") ?? "", direction = field("direction") ?? "desc", ticker = field("symbol") ?? ""
        let sort = ["day":"execution_day","symbol":"substr(symbol,3) COLLATE NOCASE","side":"side","state":"display_state"]
        guard let column = sort[field("sort") ?? "day"], ["asc","desc"].contains(direction),
              ["","pending","withdrawn","cancelled","filled","partial","unfilled","blocked","expired"].contains(state),
              let offset = Int(field("offset") ?? "0"), offset >= 0,
              (field("through") == nil) == (field("as_of") == nil) else { throw invalid }
        let through: Int, clock: Date
        if let raw = field("through"), let timestamp = field("as_of") {
            guard let cursor = Int(raw), cursor >= 0,
                  let snapshot = try? Date(timestamp,strategy:Date.ISO8601FormatStyle(includingFractionalSeconds:timestamp.contains("."))),
                  snapshot <= at else { throw invalid }
            through = cursor
            clock = snapshot
        } else {
            let result = try db.rows("""
                SELECT coalesce(max(e.seq),0) AS n FROM paper_strategy_order_events e
                JOIN paper_strategy_plans p ON p.id=e.plan WHERE p.strategy=?
                """,[strategy])
            guard let n = result.first?["n"]?.intValue else { throw invalid }
            through = n
            clock = at
        }
        let lastExpired = clock.addingTimeInterval(-35100).ISO8601Format(PortfolioHistory.dayFormat)
        let symbol = try ticker.isEmpty ? "" : MarketSymbol.normalize(ticker)
        let rows = try db.rows("""
            SELECT * FROM (SELECT e.*,p.execution_day,
                CASE WHEN e.state='pending' AND p.execution_day<=?1 THEN 'expired' ELSE e.state END AS display_state
                FROM paper_strategy_order_events e JOIN paper_strategy_plans p ON p.id=e.plan
                WHERE p.strategy=?2 AND e.seq<=?3 AND (?4='' OR e.symbol=?4)
                AND NOT EXISTS (SELECT 1 FROM paper_strategy_order_events n WHERE n.plan=e.plan
                    AND n.order_id=e.order_id AND n.seq>e.seq AND n.seq<=?3))
            WHERE (?5='' OR display_state=?5) ORDER BY \(column) \(direction), execution_day DESC, seq DESC LIMIT 31 OFFSET ?6
            """,[lastExpired,strategy,String(through),symbol,state,String(offset)])
        let items = try rows.prefix(30).map { row -> JSONValue in
            let data = try NativeWorkspace.decode(row["data"])
            let reason = ["blocked_reason","cancel_reason","remainder_reason"].compactMap { data[$0]?.stringValue }.first
            return .object(["id":row["order_id"] ?? .null,"plan":row["plan"] ?? .null,"day":row["execution_day"] ?? .null,
                            "symbol":row["symbol"] ?? .null,"side":row["side"] ?? .null,"state":row["display_state"] ?? .null,
                            "fill_id":data["fill_id"] ?? .null,"reason":reason.map(JSONValue.text) ?? .null])
        }
        return .object(["items":.array(items),"more":.bool(rows.count>30),"offset":.number(Double(offset)),"page_size":.number(30),
                        "through":.number(Double(through)),"as_of":.text(clock.ISO8601Format(PortfolioHistory.stampFormat))])
    }
}
