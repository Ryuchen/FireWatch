import Foundation

extension PaperStrategies {
    private struct Receipt {
        let plan: String
        let signal: String
        let day: String
        let order: JSONValue
    }

    private struct Lot {
        let symbol: String
        let signal: String
        let opened: String
        let reference: Decimal
        let quantity: Int
        let cost: Int
        var record: Row
        var sales = [JSONValue]()
        var remaining: Int
        var basis: Int
        var realized = 0
        var fees = 0
        var ended: String?
        var change: String?

        mutating func sell(_ fill: Row, _ sale: Receipt) throws -> Bool {
            guard record["buy_id"] == sale.order["buy_id"], let n = fill["quantity"]?.intValue, n > 0, n <= remaining,
                  (sale.order["requested_quantity"] ?? fill["quantity"])?.intValue == remaining,
                  let amount = fill["amount"]?.intValue, let fee = fill["fee"]?.intValue, let id = fill["id"],
                  let price = fill["price"], let profit = fill["realized"]?.intValue else { return false }
            let removed = try PortfolioSimulation.integer(Decimal(basis)*Decimal(n)/Decimal(remaining))
            guard profit == amount-fee-removed else { return false }
            basis -= removed
            remaining -= n
            realized += profit
            fees += fee
            sales.append(.object(["date": .text(sale.day), "fill_id": id, "plan": .text(sale.plan),
                                  "quantity": .number(Double(n)), "price": price, "amount": .number(Double(amount)),
                                  "fee": .number(Double(fee)), "basis": .number(Double(removed)), "realized": .number(Double(profit))]))
            record["realized"] = .number(Double(realized))
            if remaining == 0 {
                ended = sale.day
                record["state"] = .text("closed")
                record["sell_id"] = id
                record["sell_plan"] = .text(sale.plan)
                record["sell_price"] = price
                record["sell_fee"] = .number(Double(fees))
            }
            return true
        }

        var document: JSONValue {
            var data = record
            data["sales"] = .array(sales)
            data["remaining_quantity"] = .number(Double(remaining))
            data["remaining_cost"] = .number(Double(basis))
            data["ended"] = ended.map(JSONValue.text)
            data["adjustment_change_day"] = change.map(JSONValue.text)
            return .object(data)
        }
    }

    func performance(_ strategy: String) throws -> JSONValue {
        let holidays = try NativeWorkspace.resource("ResearchCatalog")["holidays"]?.objectValue ?? [:]
        let closed = Set(holidays.values.flatMap { $0.arrayValue?.compactMap(\.stringValue) ?? [] })
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NativeStrategy.zone
        func day(_ date: Date) -> String { date.ISO8601Format(PortfolioHistory.dayFormat) }
        func open(_ date: Date) -> Bool {
            holidays[String(day(date).prefix(4))] != nil && !calendar.isDateInWeekend(date) && !closed.contains(day(date))
        }
        var last = calendar.startOfDay(for: at)
        if at.timeIntervalSince(last) < 54000 { last.addTimeInterval(-86400) }
        while !open(last) {
            guard holidays[String(day(last).prefix(4))] != nil else { throw APIError.http(status: 422, detail: "缺少已核验的 A 股交易日历") }
            last.addTimeInterval(-86400)
        }
        let cutoff = day(last)
        var counts = ["filled":0,"blocked":0,"cancelled":0,"unconfirmed":0,"awaiting_close":0,"fees":0]
        var receipts = [Int: Receipt](), later = Set<Int>()
        for row in try db.rows("SELECT * FROM paper_strategy_plans WHERE strategy=? ORDER BY execution_day", [strategy]) {
            guard let id = row["id"]?.stringValue, let execution = row["execution_day"]?.stringValue,
                  let signal = row["signal_day"]?.stringValue else { throw APIError.invalidResponse }
            if execution <= cutoff {
                let (active,cancelled) = try orders(id,NativeWorkspace.decode(row["payload"]))
                counts["cancelled",default: 0] += cancelled.count
                if row["outcome"] == .null { counts["unconfirmed",default: 0] += active.count }
            }
            if row["outcome"] == .null { continue }
            guard let outcomes = try NativeWorkspace.decode(row["outcome"]).arrayValue else { throw APIError.invalidResponse }
            for order in outcomes {
                guard let state = order["state"]?.stringValue else { throw APIError.invalidResponse }
                if ["filled","partial"].contains(state) {
                    guard let key = order["fill_id"]?.intValue else { throw APIError.invalidResponse }
                    if execution > cutoff { later.insert(key) }
                    else { receipts[key] = Receipt(plan: id, signal: signal, day: execution, order: order) }
                } else if execution <= cutoff && ["blocked","unfilled"].contains(state) { counts[state,default: 0] += 1 }
            }
        }
        counts["awaiting_close"] = later.count
        var lots = [Lot](), holdings = [String:Int](), issues = [JSONValue]()
        func issue(_ r: Receipt, _ reason: String) {
            issues.append(.object(["day": .text(r.day), "plan": .text(r.plan), "symbol": r.order["symbol"] ?? .null, "reason": .text(reason)]))
        }
        if let first = receipts.keys.min() {
            let ledger = try db.rows("""
                SELECT id,request,anchor,symbol,side,quantity,price,amount,fee,realized,filled_at FROM paper_fills
                WHERE client=? AND account=? AND currency='CNY' AND id>=? ORDER BY id
                """, scope + [String(first)])
            for fill in ledger {
                guard let key = fill["id"]?.intValue, let symbol = fill["symbol"]?.stringValue, let n = fill["quantity"]?.intValue,
                      let amount = fill["amount"]?.intValue, let fee = fill["fee"]?.intValue else { throw APIError.invalidResponse }
                if later.contains(key) { continue }
                var receipt = receipts.removeValue(forKey: key)
                if let r = receipt {
                    let order = r.order
                    var match = fill["request"] == order["id"] && fill["anchor"] == .text("strategy:\(strategy):\(r.plan)") &&
                        ["symbol","side","price","quantity","fee"].allSatisfy { fill[$0] == order[$0] }
                    if order["matching"] == .text("book_ioc") {
                        let remaining = order["remaining_quantity"]?.intValue ?? -1
                        match = match && remaining >= 0 && order["requested_quantity"]?.doubleValue == Double(n)+Double(remaining)
                            && (order["state"] == .text("partial")) == (remaining > 0)
                    } else if order["state"] == .text("partial") { match = false }
                    if !match {
                        issue(r, "成交回执与账户台账不符")
                        receipt = nil
                    }
                }
                if let r = receipt {
                    counts["filled",default: 0] += 1
                    if r.order["state"] == .text("partial") { counts["partial",default: 0] += 1 }
                    counts["fees",default: 0] += fee
                    if fill["side"] == .text("sell") {
                        if let i = holdings[symbol], try lots[i].sell(fill,r) {
                            if lots[i].remaining == 0 { holdings.removeValue(forKey: symbol) }
                            continue
                        }
                        issue(r,"卖出成本或数量无法对应策略买入")
                    }
                }
                if let i = holdings[symbol] {
                    var end = receipt?.day
                    if end == nil {
                        guard let text = fill["filled_at"]?.stringValue else { throw APIError.invalidResponse }
                        let instant = try Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains(".")))
                        if instant > last.addingTimeInterval(54000) { continue }
                        var next = calendar.startOfDay(for: instant)
                        if instant.timeIntervalSince(next) > 54000 { next.addTimeInterval(86400) }
                        while next <= last && !open(next) { next.addTimeInterval(86400) }
                        end = next <= last ? day(next) : lots[i].opened
                    }
                    lots[i].ended = max(end ?? lots[i].opened,lots[i].opened)
                    lots[i].record["state"] = .text("intervened")
                    lots[i].record["other_fill"] = fill["id"]
                    holdings.removeValue(forKey: symbol)
                }
                if let r = receipt, fill["side"] == .text("buy"), let ref = r.order["reference"]?.doubleValue {
                    let data: Row = ["symbol": .text(symbol), "state": .text("open"), "buy_id": .number(Double(key)),
                                     "buy_plan": .text(r.plan), "opened": .text(r.day), "signal_day": .text(r.signal),
                                     "quantity": .number(Double(n)), "buy_price": fill["price"] ?? .null,
                                     "buy_fee": .number(Double(fee)), "cost": .number(Double(amount+fee)), "reference": .number(ref)]
                    holdings[symbol] = lots.count
                    lots.append(Lot(symbol: symbol, signal: r.signal, opened: r.day, reference: try PortfolioSimulation.decimal(ref),
                                    quantity: n, cost: amount+fee, record: data, remaining: n, basis: amount+fee))
                }
            }
        }
        for key in receipts.keys.sorted() {
            if let r = receipts[key] { issue(r,"账户台账缺少策略成交回执") }
        }
        return try curve(lots, counts: counts, issues: issues, cutoff: cutoff, holidays: holidays, open: open)
    }

    private func curve(_ source: [Lot], counts: [String:Int], issues: [JSONValue], cutoff: String,
                       holidays: Row, open: (Date) -> Bool) throws -> JSONValue {
        var lots = source
        var raw = [String:[String:Decimal]](), adjusted = [String:[String:Decimal]]()
        let first = lots.map(\.signal).min() ?? cutoff
        if !lots.isEmpty {
            let store = try WorkspaceDatabase(file: market, write: false)
            try store.transaction(write: false, schema: 0) {
                for symbol in Set(lots.map(\.symbol)) {
                    let rows = try store.rows("""
                        SELECT basis,ts,open,high,low,close,volume FROM bars WHERE symbol=? AND provider='tencent'
                        AND basis IN ('raw','qfq') AND ts BETWEEN ? AND ?
                        """, [symbol,first,cutoff])
                    for row in rows {
                        guard let date = row["ts"]?.stringValue, let value = row["close"]?.doubleValue,
                              let low = row["low"]?.doubleValue, let high = row["high"]?.doubleValue,
                              let start = row["open"]?.doubleValue, let volume = row["volume"]?.doubleValue,
                              [low,high,value,start,volume].allSatisfy({ abs($0) <= 1e14 }), volume >= 0,
                              low <= min(start,value), high >= max(start,value) else { continue }
                        if row["basis"] == .text("raw") {
                            if low > 0 { raw[symbol,default: [:]][date] = try PortfolioSimulation.decimal(value) }
                        } else { adjusted[symbol,default: [:]][date] = try PortfolioSimulation.decimal(value) }
                    }
                }
            }
        }
        let threshold = Decimal(11)/1000
        var entries = [String:[Int]](), sales = [String:[(Int,JSONValue)]](), handoffs = [String:[Int]]()
        for (i,lot) in lots.enumerated() {
            entries[lot.opened,default: []].append(i)
            for sale in lot.sales {
                guard let date = sale["date"]?.stringValue else { throw APIError.invalidResponse }
                sales[date,default: []].append((i,sale))
            }
            if let end = lot.ended, lot.record["state"] == .text("intervened") { handoffs[end,default: []].append(i) }
            if let a = raw[lot.symbol], let b = adjusted[lot.symbol], let start = a[lot.signal], let base = b[lot.signal] {
                lots[i].change = a.keys.filter { key in
                    guard key >= lot.opened, key <= (lot.ended ?? cutoff), let x = a[key], let y = b[key] else { return false }
                    return abs(x-y-(start-base)) >= threshold
                }.min()
            }
        }
        let unresolved = issues.compactMap { $0["day"]?.stringValue }.min()
        var date = try PortfolioHistory.parseDay(min(entries.keys.min() ?? cutoff, unresolved ?? cutoff))
        let end = try PortfolioHistory.parseDay(cutoff)
        var daily = [JSONValue](), active = [Int:(quantity:Int,basis:Int)]()
        var missing = Set<Int>(), intervened = false
        var realized = 0, peak = 0, drawdown = 0, complete = 0
        var peakDay = JSONValue.null, from = JSONValue.null, trough = JSONValue.null
        while date <= end && (!lots.isEmpty || !issues.isEmpty) {
            try Task.checkCancellation()
            let day = date.ISO8601Format(PortfolioHistory.dayFormat)
            defer { date.addTimeInterval(86400) }
            if holidays[String(day.prefix(4))] == nil, let year = Int(day.prefix(4)) { missing.insert(year) }
            for i in entries[day] ?? [] { active[i] = (lots[i].quantity,lots[i].cost) }
            for (i,sale) in sales[day] ?? [] {
                guard let held = active[i], let n = sale["quantity"]?.intValue, let basis = sale["basis"]?.intValue,
                      let pnl = sale["realized"]?.intValue else { throw APIError.invalidResponse }
                active[i] = n == held.quantity ? nil : (held.quantity-n,held.basis-basis)
                realized += pnl
            }
            for i in handoffs[day] ?? [] {
                active.removeValue(forKey: i)
                intervened = true
            }
            guard open(date) else { continue }
            var marked = 0, floating = 0
            for (i,held) in active {
                let lot = lots[i], a = raw[lots[i].symbol], b = adjusted[lots[i].symbol]
                var reason = JSONValue.null, value: Int?
                if let close = a?[day] {
                    if let reference = a?[lot.signal], b?[lot.signal] != nil, b?[day] != nil {
                        if abs(reference-lot.reference) >= threshold { reason = .text("信号日收盘价待核对") }
                        else if let changed = lot.change, day >= changed { reason = .text("公司行动待核对") }
                        else { value = try PortfolioSimulation.integer(close * Decimal(held.quantity) * 100) }
                    } else { reason = .text("缺复权核对数据") }
                } else { reason = .text("缺当日收盘价") }
                if let value {
                    marked += 1
                    floating += value-held.basis
                }
                if day == cutoff {
                    lots[i].record["market_value"] = value.map { .number(Double($0)) } ?? .null
                    lots[i].record["mark_reason"] = reason
                    lots[i].record["unrealized"] = value.map { .number(Double($0-held.basis)) } ?? .null
                }
            }
            let known = marked == active.count
            var profit = JSONValue.null
            if known && !intervened && (unresolved == nil || day < (unresolved ?? "")) {
                complete += 1
                let pnl = realized + floating
                profit = .number(Double(pnl))
                if pnl >= peak { peak = pnl; peakDay = .text(day) }
                if peak-pnl > drawdown { drawdown = peak-pnl; from = peakDay; trough = .text(day) }
            }
            daily.append(.object(["date": .text(day), "realized": .number(Double(realized)), "pnl": profit,
                                 "unrealized": known ? .number(Double(floating)) : .null,
                                 "open": .number(Double(active.count)), "marked": .number(Double(marked))]))
        }
        var summary: Row = daily.last?.objectValue ?? ["realized": .number(0), "unrealized": .number(0),
                                                       "pnl": .null, "open": .number(0), "marked": .number(0)]
        let valid = !daily.isEmpty && complete == daily.count && missing.isEmpty
        for state in ["closed","intervened"] {
            summary[state] = .number(Double(lots.filter { $0.record["state"] == .text(state) }.count))
        }
        summary["complete_days"] = .number(Double(complete))
        summary["drawdown"] = valid ? .number(Double(drawdown)) : .null
        summary["peak_day"] = valid ? from : .null
        summary["trough_day"] = valid ? trough : .null
        return .object(["as_of": .text(cutoff), "counts": .object(counts.mapValues { .number(Double($0)) }),
                        "rounds": .array(lots.reversed().map(\.document)), "daily": .array(daily), "summary": .object(summary),
                        "issues": .array(issues), "missing_calendar_years": .array(missing.sorted().map { .number(Double($0)) })])
    }
}
