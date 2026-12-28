import Foundation

extension PaperStrategies {
    func planDays() throws -> (String,String) {
        let dates = try NativeWorkspace.resource("ResearchCatalog")["holidays"]?.objectValue ?? [:]
        var clock = Calendar(identifier: .gregorian)
        clock.timeZone = NativeStrategy.zone
        func trading(_ date: Date) throws -> Bool {
            let day = date.ISO8601Format(PortfolioHistory.dayFormat)
            guard let closed = dates[String(day.prefix(4))]?.arrayValue else { throw PortfolioHistory.Missing.calendar }
            return !clock.isDateInWeekend(date) && !closed.contains(.text(day))
        }
        var last = clock.startOfDay(for:at)
        if at.timeIntervalSince(last) < 54000 { last.addTimeInterval(-86400) }
        while try !trading(last) { last.addTimeInterval(-86400) }
        var next = last.addingTimeInterval(86400)
        while try !trading(next) { next.addTimeInterval(86400) }
        guard at < next.addingTimeInterval(34200) else {
            throw APIError.http(status:409,detail:"本次计划须在开盘前生成。收盘后可生成下一交易日计划。")
        }
        return (last.ISO8601Format(PortfolioHistory.dayFormat),next.ISO8601Format(PortfolioHistory.dayFormat))
    }

    func preparation(_ strategy: String, retry: Bool = false) throws -> JSONValue {
        try own(strategy)
        let (day,next) = try planDays()
        if let saved = try db.rows("SELECT * FROM paper_strategy_plans WHERE strategy=? AND signal_day=?",[strategy,day]).first {
            let existing = try describePlan(saved)
            if existing["pending_data"]?.stringValue == nil || saved["outcome"] != .null { return .object(["existing":existing]) }
            if !retry { throw PortfolioHistory.Missing.market }
        }
        guard try retry || db.rows("SELECT 1 FROM paper_strategy_plan_jobs WHERE strategy=? AND signal_day=?",[strategy,day]).isEmpty else {
            throw PortfolioHistory.Missing.market
        }
        let settings = try active(strategy)
        let paper = NativePaper(db:db,owner:scope[0],account:scope[1])
        let balances = try paper.execute(.account,body:nil)
        guard let wallet = balances["wallets"]?.arrayValue?.first(where:{ $0["currency"] == .text("CNY") }),
              let capital = wallet["net_contributions"]?.intValue, capital > 0 else {
            throw APIError.http(status:409,detail:"请先转入人民币模拟资金")
        }
        let lots = try db.rows("""
            SELECT l.*,(SELECT MAX(f.id) FROM paper_fills f WHERE f.client=? AND f.account=? AND f.symbol=l.symbol) AS latest
            FROM paper_strategy_lots l WHERE l.strategy=? ORDER BY l.symbol
            """,scope+[strategy])
        guard var header = settings.config.objectValue, var names = header["names"]?.objectValue else { throw invalid }
        var groups = header["groups"]?.arrayValue ?? []
        if groups.contains(where:{ $0["catalog_board"] != nil }) {
            for i in groups.indices {
                if let board = groups[i]["catalog_board"]?.stringValue {
                    var group = try PortfolioHistory.timeline(board,sessions:[day],db:db)
                    group["name"] = groups[i]["name"]
                    groups[i] = .object(group)
                }
            }
            let members = PortfolioSimulation.memberships(groups,day:day,symbols:[])
            let symbols = Set(members.keys).union(lots.compactMap { $0["symbol"]?.stringValue })
            names = Dictionary(uniqueKeysWithValues:symbols.map { ($0,names[$0] ?? .text($0)) })
            header["groups"] = .array(groups)
        }
        guard (1...100).contains(names.count), names.keys.allSatisfy(NativeFeed.domestic) else { throw PortfolioHistory.Missing.market }
        header["names"] = .object(names)
        header["sessions"] = .array([.text(day)])
        header["start"] = .text(day)
        header["end"] = .text(day)
        header["capital"] = .number(Double(capital))
        return .object(["header":.object(header),"execution":.text(next),"lots":.array(lots.map(JSONValue.object)),
                        "top":.bool(settings.top),"positions":balances["positions"] ?? .array([])])
    }

    func savePlan(_ strategy: String, expected: JSONValue, payload: JSONValue, retry: Bool = false) throws -> JSONValue {
        let current = try preparation(strategy,retry:retry)
        if let saved = current["existing"] { return saved }
        guard current == expected, let signal = expected["header"]?["start"]?.stringValue,
              let next = expected["execution"]?.stringValue, let orders = payload["orders"]?.arrayValue else { throw conflict }
        try Task.checkCancellation()
        if retry, let previous = try db.rows("SELECT * FROM paper_strategy_plans WHERE strategy=? AND signal_day=?",[strategy,signal]).first {
            return try revise(strategy,previous:previous,payload:payload,orders:orders)
        }
        var stored = payload
        if let pending = payload["pending_data"]?.stringValue {
            if !retry {
                try db.rows("""
                    INSERT INTO paper_strategy_plan_jobs(strategy,signal_day,execution_day,state,retry_at,message)
                    VALUES(?,?,?,'waiting',?,?)
                    """,[strategy,signal,next,String(Int(at.timeIntervalSince1970)+300),pending])
            }
            if orders.isEmpty { return try jobStatus(strategy) }
            guard var fields = payload.objectValue else { throw invalid }
            fields["revision"] = .number(1)
            stored = .object(fields)
        }
        let id = UUID().uuidString.lowercased()
        try db.rows("INSERT INTO paper_strategy_plans(id,strategy,signal_day,execution_day,payload) VALUES(?,?,?,?,?)",
                    [id,strategy,signal,next,try json(stored)])
        for order in orders {
            guard let key = order["id"]?.stringValue, let symbol = order["symbol"]?.stringValue, let side = order["side"]?.stringValue else { throw invalid }
            try db.rows("INSERT INTO paper_strategy_order_events(plan,order_id,symbol,side,state,at,data) VALUES(?,?,?,?,'pending',?,?)",
                        [id,key,symbol,side,stamp,try json(order)])
        }
        return try describePlan(plan(strategy,id))
    }

    static func generate(_ input: JSONValue, workspace: NativeWorkspace, feed: NativeFeed?, partialPlan: Bool = false) async throws -> JSONValue {
        guard let header = input["header"], let names = header["names"]?.objectValue,
              let day = header["start"]?.stringValue else { throw APIError.invalidResponse }
        func frozen() throws -> JSONValue {
            try PortfolioHistory.freeze(header,dataset:nil,workspace:workspace,requireFull:true)
        }
        let base: JSONValue
        do { base = try frozen() }
        catch PortfolioHistory.Missing.market {
            if let feed {
                for symbol in [PortfolioHistory.benchmark]+names.keys.sorted() {
                    for basis in symbol == PortfolioHistory.benchmark ? ["raw"] : ["raw","qfq"] {
                        try Task.checkCancellation()
                        guard let query = NativeSeries("/api/market/series?symbol=\(symbol)&period=day&adjustment=\(basis)") else {
                            throw PortfolioHistory.Missing.market
                        }
                        do { _ = try await feed.series(query) }
                        catch {
                            try Task.checkCancellation()
                            if !partialPlan { throw PortfolioHistory.Missing.market }
                        }
                    }
                }
            }
            base = try PortfolioHistory.freeze(header,dataset:nil,workspace:workspace,requireFull:!partialPlan,partialPlan:partialPlan)
        }
        guard var history = base.objectValue, var instruments = history["instruments"]?.objectValue else { throw APIError.invalidResponse }
        if let feed, header["definition"]?["spec"]?["plan"]?["depth"] != .text("light") {
            let start = try PortfolioHistory.parseDay(day).addingTimeInterval(-180*86400).ISO8601Format(PortfolioHistory.dayFormat)
            for symbol in names.keys.sorted() where instruments[symbol]?["raw"]?.arrayValue?.isEmpty == false {
                try Task.checkCancellation()
                guard var instrument = instruments[symbol]?.objectValue, let query = NativeSeries("/api/market/series?symbol=\(symbol)&period=m15") else {
                    throw APIError.invalidResponse
                }
                let series: JSONValue
                do { series = try await feed.series(query) }
                catch { try Task.checkCancellation(); continue }
                guard series["stale"] == .bool(false) else { continue }
                let rows = try PortfolioHistory.checked(series["rows"],from:start,to:day,basis:"m15")
                instrument["m15"] = .array(rows)
                instruments[symbol] = .object(instrument)
            }
        }
        history["instruments"] = .object(instruments)
        return try PortfolioSimulation(.object(history)).instructions(input,day:day,partialPlan:partialPlan)
    }
}

extension PortfolioSimulation {
    func instructions(_ input: JSONValue, day: String, partialPlan:Bool) throws -> JSONValue {
        guard let signal = signals[day], let hold = rules["hold_sessions"]?.intValue else { throw Self.invalid }
        let top = input["top"] == .bool(true), strict = top && history["ranking_policy"] != nil
        if !partialPlan && strict && !signal.gaps.isEmpty { throw PortfolioHistory.Missing.market }
        var skipped = [JSONValue](), orders = [JSONValue]()
        let missing = tapes.keys.filter { tapes[$0]?.raw[day] == nil }.sorted()
        for symbol in missing {
            skipped.append(.object(["symbol":.text(symbol),"reason":.text("缺少可对齐的当日收盘行情")]))
        }
        for match in signal.rows {
            let row = match.row
            if row["state"] == .text("excluded") {
                skipped.append(.object(["symbol":row["symbol"] ?? .null,"reason":row["reason"] ?? .null]))
            }
            if let reason = row["entry_reason"] {
                skipped.append(.object(["symbol":row["symbol"] ?? .null,"side":.text("buy"),"reason":reason,"rank":row["rank"] ?? .null]))
            }
        }
        for lot in input["lots"]?.arrayValue ?? [] {
            guard let symbol = lot["symbol"]?.stringValue, let tape = tapes[symbol], let basis = lot["signal_day"]?.stringValue,
                  let opened = lot["opened"]?.stringValue,
                  let buy = lot["buy_id"], let level = lot["level"]?.doubleValue else { throw Self.invalid }
            func skip(_ reason:String) {
                skipped.append(.object(["symbol":.text(symbol),"side":.text("sell"),"reason":.text(reason)]))
            }
            let previous = lot["last_fill_id"] == .null ? buy : lot["last_fill_id"]
            guard lot["latest"] == previous else { skip("持仓已有其他成交，请手工复核"); continue }
            guard let close = tape.raw[day]?.close else { continue }
            guard let offset = tape.offsets[basis] else { skip("缺少入场时的复权依据，请手工复核"); continue }
            let days = tape.raw.keys.filter { $0 >= opened && $0 <= day }.sorted()
            if days.contains(where:{ abs((tape.offsets[$0] ?? .infinity)-offset) >= 0.011 }) {
                skip("持仓期间发生复权变化，请手工复核")
                continue
            }
            let factors = signal.rows.first { $0.row["symbol"] == .text(symbol) }?.row["factors"]
            for (i,date) in days.enumerated() {
                guard let price = tape.raw[date]?.close, let reason = exitReason(price,level:level,age:i+1,factors:factors,hold:hold) else { continue }
                var order: Row = ["id":.text(UUID().uuidString.lowercased()),"side":.text("sell"),"symbol":.text(symbol),
                                  "buy_id":buy,"level":.number(level),"reference":.number(close),"reason":.text(reason),
                                  "holding_sessions":.number(Double(days.count)),"exit_signal_day":.text(date)]
                if lot["last_fill_id"] != .null { order["last_fill_id"] = lot["last_fill_id"] }
                orders.append(.object(order))
                break
            }
        }
        for (i,row) in signal.rows.filter(\.enter).map(\.row).enumerated() {
            guard let symbol = row["symbol"]?.stringValue, let close = tapes[symbol]?.raw[day]?.close else { throw Self.invalid }
            var order = row.filter { ["rank","group_ranks","pending_groups","symbol"].contains($0.key) }
            order["side"] = .text("buy")
            let winner = row["group_ranks"]?.objectValue?.values.contains(.number(1)) ?? (i == 0 && row["pending_groups"] == nil)
            if top && !winner {
                order["reason"] = .text(row["pending_groups"] != nil ? "成分行情不足，无法确认第一名" : "未进入当日集中度限额")
                skipped.append(.object(order))
                continue
            }
            order["id"] = .text(UUID().uuidString.lowercased())
            order["reference"] = .number(close)
            order["level"] = row["prior_high"]
            order["relative_volume"] = row["rvol"]
            order["reason"] = row["signal_reason"] ?? .text(row["state"] == .text("breakout") ? "收盘突破" : "收盘放量突破")
            orders.append(.object(order))
        }
        let minuteCount = signal.memberships.keys.filter { tapes[$0]?.minutes.keys.contains(where:{ $0.hasPrefix(day) }) == true }.count
        var payload: Row = ["orders":.array(orders),"skipped":.array(skipped),"eligible":.number(Double(signal.eligible)),
                            "sample":.number(Double(signal.memberships.count)), "require_complete_ranking":.bool(strict),
                            "capital":.number(Double(capital)),"minute_covered":.number(Double(minuteCount)),
                            "rank_gaps":.object(signal.gaps.mapValues { .array($0.map(JSONValue.text)) }),
                            "benchmark_source":.text("本地行情仓库")]
        var reasons = [String]()
        if benchmark.isEmpty && !signal.memberships.isEmpty {
            reasons.append("深证 A 指缺少 \(day) 的完整收盘数据")
        } else if strict {
            for group in signal.gaps.keys.sorted() {
                reasons.append(group+"排名待核对 · "+(signal.gaps[group] ?? []).joined(separator:"、"))
            }
        }
        let gaps = missing.filter { !strict || signal.memberships[$0] == nil }
        if !gaps.isEmpty { reasons.append("收盘行情待补齐 · "+gaps.joined(separator:"、")) }
        if !reasons.isEmpty { payload["pending_data"] = .text(reasons.joined(separator:"。")) }
        if rules.keys.contains(where:{ $0.hasSuffix("_exposure_pct") }) {
            payload["risk_closes"] = .object(tapes.compactMapValues { $0.raw[day].map { .number($0.close) } })
            if rules["group_exposure_pct"] != nil {
                payload["risk_groups"] = .object(signal.memberships.mapValues { .array($0.map(JSONValue.text)) })
            }
        }
        let catalog = groups.compactMap { group -> JSONValue? in
            guard let board = group["catalog_board"], var entry = group["membership"]?.arrayValue?.first?.objectValue else { return nil }
            entry["catalog_board"] = board
            return .object(entry)
        }
        if !catalog.isEmpty { payload["catalog_membership"] = .array(catalog) }
        return .object(payload)
    }
}
