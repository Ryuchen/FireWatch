import Foundation

struct LedgerAudit: Sendable {
    typealias Row = [String:JSONValue]
    let now: Date
    let holidays: JSONValue
    let day: String

    init(now:Date = Date()) throws {
        self.now = now
        let holidays = try NativeWorkspace.resource("ResearchCatalog")["holidays"] ?? .null
        self.holidays = holidays
        day = try Self.session("CNY",at:now,holidays:holidays)
    }

    static func session(_ currency:String, at now:Date, holidays:JSONValue) throws -> String {
        let zones = ["CNY":"Asia/Shanghai","JPY":"Asia/Tokyo","HKD":"Asia/Hong_Kong",
                     "USD":"America/New_York","KRW":"Asia/Seoul","SGD":"Asia/Singapore"]
        let close = ["CNY":900,"JPY":930,"HKD":970,"USD":960,"KRW":930,"SGD":1020]
        guard let minute = close[currency], let name = zones[currency], let zone = TimeZone(identifier:name) else { throw NativeLedger.invalid }
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        let local = calendar.component(.hour,from:now)*60+calendar.component(.minute,from:now)
        for offset in (local >= minute ? 0 : 1)..<20 {
            guard let date = calendar.date(byAdding:.day,value:-offset,to:now), !calendar.isDateInWeekend(date) else { continue }
            let key = date.ISO8601Format(.init(timeZone:zone).year().month().day())
            if currency == "CNY" {
                guard let closed = holidays[String(key.prefix(4))]?.arrayValue else { throw PortfolioHistory.Missing.calendar }
                if closed.contains(.text(key)) { continue }
            }
            return key
        }
        throw PortfolioHistory.Missing.calendar
    }

    func bars(_ snapshot:JSONValue, workspace:NativeWorkspace, feed:NativeFeed?) async throws -> [String:[Bar]] {
        let db = try WorkspaceDatabase(file:workspace.marketURL,write:false)
        var histories = [String:[Bar]]()
        let positions = snapshot["positions"]?.objectValue ?? [:]
        let symbols = positions.keys.sorted()
        for start in stride(from:0,to:symbols.count,by:6) {
            try Task.checkCancellation()
            try await withThrowingTaskGroup(of:(String,[Bar]).self) { group in
                for symbol in symbols.dropFirst(start).prefix(6) {
                    guard let currency = positions[symbol]?["currency"]?.stringValue else { throw APIError.invalidResponse }
                    let end = try Self.session(currency,at:now,holidays:holidays)
                    let cached = try db.rows("""
                        SELECT ts AS time,open,high,low,close,volume FROM bars WHERE symbol=? AND basis='raw'
                        AND ts BETWEEN date(?2,'-60 days') AND ?2 ORDER BY ts DESC LIMIT 20
                        """,[symbol,end]).reversed().compactMap { Bar(value:.object($0)) }
                    if cached.last?.time == end && (!NativeLedger.isETF(symbol) || cached.count == 20) {
                        histories[symbol] = cached
                        continue
                    }
                    if cached.last?.time == end { histories[symbol] = cached }
                    guard Date().timeIntervalSince(now) < 9, let feed,
                          let query = NativeSeries("/api/market/series?symbol=\(symbol)&period=day&adjustment=raw") else { continue }
                    group.addTask {
                        var rows = Dictionary(uniqueKeysWithValues:cached.map { ($0.time,$0) })
                        do {
                            let value = try await feed.series(query)
                            if value["adjustment"] == .text("raw"), let bars = value["rows"]?.arrayValue {
                                for bar in bars.compactMap(Bar.init(value:)) where bar.time <= end { rows[bar.time] = bar }
                            }
                        } catch {
                            try Task.checkCancellation()
                            // Only a dated close can fill a missing mark.
                        }
                        guard rows[end] != nil else { return (symbol,[]) }
                        return (symbol,Array(rows.values.sorted { $0.time < $1.time }.suffix(20)))
                    }
                }
                for try await (symbol,series) in group { histories[symbol] = series }
            }
        }
        return histories
    }

    func report(_ snapshot:JSONValue, account:String, histories:[String:[Bar]], plan:[JSONValue]?) throws -> Row {
        guard let totals = snapshot["totals"]?.objectValue, let positions = snapshot["positions"]?.objectValue,
              let flows = snapshot["cash_flows"]?.arrayValue, let fills = snapshot["fills"]?.arrayValue else { throw APIError.invalidResponse }
        let primary = totals["CNY"] == nil ? totals.keys.sorted().first ?? "CNY" : "CNY"
        var output:Row = ["generated_at":.text(now.ISO8601Format()),"account_id":.text(account),"currency":.text(primary),"trading_day":.text(day)]
        let lists = ["missing_quotes","missing_drawdown_history","nonpositive_equity","tier_allocation","per_name_caps_exceeded",
                     "count_checks","small_positions","stock_stop_losses_triggered","etf_drawdowns_triggered","partial_profit_triggers",
                     "losing_position_add_warnings","out_of_plan_flags"]
        var flags = Dictionary(uniqueKeysWithValues:lists.map { ($0,[JSONValue]()) })
        var marks = Row(), turnover = Row()
        func pct(_ n:Double) -> Double { (n*100).rounded(.toNearestOrEven)/100 }
        func instant(_ value:JSONValue?) throws -> Date {
            guard let text = value?.stringValue else { throw APIError.invalidResponse }
            return try Date(text,strategy:Date.ISO8601FormatStyle(includingFractionalSeconds:text.contains(".")))
        }
        func month(_ numerator:Double,_ base:Double) -> JSONValue {
            let value = base > 0 ? pct(100*numerator/base) : 0
            return .object(["available":.bool(base>0),"turnover_pct":.number(value),"cap_pct":.number(50),"exceeded":.bool(value>50),
                            "numerator_cents":.number(numerator),"denominator_cents":.number(base)])
        }
        let opening = try PortfolioHistory.parseDay(String(now.ISO8601Format(PortfolioHistory.dayFormat).prefix(7))+"-01")
        var unplanned = 0
        for currency in totals.keys.sorted() {
            let c = JSONValue.text(currency)
            guard let cash = totals[currency]?["cash"]?.doubleValue else { throw APIError.invalidResponse }
            var base = 0.0, buys = 0.0
            for flow in flows where flow["currency"] == c {
                if try instant(flow["created_at"]) < opening || flow["kind"] == .text("deposit") { base += flow["delta"]?.doubleValue ?? 0 }
            }
            for fill in fills where fill["currency"] == c {
                let at = try instant(fill["filled_at"])
                let buy = fill["side"] == .text("buy"), amount = fill["amount"]?.doubleValue ?? 0
                if at < opening { base += (buy ? -amount : amount) - (fill["fee"]?.doubleValue ?? 0) }
                else if buy { buys += amount }
                if let plan, buy, at.ISO8601Format(PortfolioHistory.dayFormat) == day {
                    guard let order = plan.last(where:{ $0["symbol"] == fill["symbol"] }) else { unplanned += 1; continue }
                    guard let expected = order["reference"]?.doubleValue, expected > 0,
                          let price = fill["price"]?.stringValue.flatMap(Double.init) else { continue }
                    let gap = abs(price-expected)/expected*100
                    if gap > 5 {
                        flags["out_of_plan_flags"]?.append(.object(["symbol":fill["symbol"] ?? .null,"expected_price":.text(String(expected)),
                                                                   "actual_price":.text(String(price)),"deviation_pct":.number(pct(gap))]))
                    }
                }
            }
            turnover[currency] = month(buys,base)
            let members = positions.keys.filter { positions[$0]?["currency"] == c }.sorted()
            let stocks = members.filter { NativeFeed.domestic($0) && !NativeLedger.isETF($0) }
            for (tier,n,limits) in [("satellite_core_equity",stocks.count,3...4),("total",members.count,5...7)] where !limits.contains(n) {
                flags["count_checks"]?.append(.object(["currency":c,"tier":.text(tier),"count":.number(Double(n)),
                                                       "bounds":.text("\(limits.lowerBound)-\(limits.upperBound)"),"ok":.bool(false)]))
            }
            var values = [String:Double]()
            let end = try Self.session(currency,at:now,holidays:holidays)
            for id in members {
                let code = JSONValue.text(id)
                guard let bars = histories[id], let last = bars.last, last.time == end, last.close > 0,
                      let quantity = positions[id]?["quantity"]?.intValue, let basis = positions[id]?["basis"]?.doubleValue else {
                    flags["missing_quotes"]?.append(code)
                    continue
                }
                let value = Double(try PortfolioSimulation.integer(PortfolioSimulation.decimal(last.close)*Decimal(quantity)*100))
                marks[id] = .object(["day":.text(end),"close":.number(last.close),"value_cents":.number(value)])
                values[id] = value
                if currency == "CNY" && value < 1_000_000 {
                    flags["small_positions"]?.append(.object(["symbol":code,"value_cents":.number(value),
                                                              "threshold_cents":.number(1_000_000),"under_threshold":.bool(true)]))
                }
                func flag(_ rule:String,_ change:Double) -> JSONValue {
                    .object(["symbol":code,"triggered":.bool(true),"return_pct":.number(change),"rule":.text(rule)])
                }
                if basis > 0 {
                    let move = pct((value-basis)*100/basis)
                    if stocks.contains(id) && move <= -8 {
                        flags["stock_stop_losses_triggered"]?.append(flag("stock_hard_stop_loss(-8)",move))
                        flags["losing_position_add_warnings"]?.append(.object(["symbol":code,"return_pct":.number(move),"threshold":.number(-8),"warn_against_add":.bool(true)]))
                    }
                    if move >= 15 {
                        flags["partial_profit_triggers"]?.append(.object(["symbol":code,"return_pct":.number(move),"threshold_pct":.number(15),"triggered":.bool(true)]))
                    }
                }
                if NativeLedger.isETF(id) {
                    let highs = bars.suffix(20).map(\.high).filter { $0.isFinite && $0 > 0 }
                    if highs.count == 20, let high = highs.max() {
                        let change = pct(100*(last.close/high-1))
                        if change <= -10 { flags["etf_drawdowns_triggered"]?.append(flag("etf_drawdown(-10)",change)) }
                    } else { flags["missing_drawdown_history"]?.append(code) }
                }
            }
            guard values.count == members.count else { continue }
            let equity = values.values.reduce(cash,+)
            guard equity > 0 else { flags["nonpositive_equity"]?.append(c); continue }
            let core = members.filter(NativeLedger.isETF).compactMap { values[$0] }.reduce(0,+)
            let satellite = stocks.compactMap { values[$0] }.reduce(0,+)
            for (tier,value,lo,hi) in [("core_etf",core,50,60),("satellite_core_equity",satellite,30,40),("cash_mmf",cash,5,15)] {
                let weight = pct(value*100/equity)
                flags["tier_allocation"]?.append(.object(["currency":c,"tier":.text(tier),"pct":.number(weight),
                                                          "band":.text("\(lo)-\(hi)"),"within_band":.bool(weight>=Double(lo) && weight<=Double(hi))]))
            }
            for id in members {
                let weight = pct((values[id] ?? 0)*100/equity), cap = NativeLedger.isETF(id) ? 25.0 : 15.0
                if weight > cap {
                    flags["per_name_caps_exceeded"]?.append(.object(["symbol":.text(id),"weight_pct":.number(weight),"cap_pct":.number(cap),"exceeded":.bool(true)]))
                }
            }
        }
        for (key,list) in flags { output[key] = .array(list) }
        output["marks"] = .object(marks)
        output["missing_quote_count"] = .number(Double(flags["missing_quotes"]?.count ?? 0))
        output["plan_available"] = .bool(plan != nil)
        output["unplanned_count"] = plan == nil ? .null : .number(Double(unplanned))
        output["turnover_by_currency"] = .object(turnover)
        output["monthly_turnover"] = turnover[primary] ?? month(0,0)
        return output
    }
}
