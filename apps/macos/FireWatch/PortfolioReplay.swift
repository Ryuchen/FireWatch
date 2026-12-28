import Foundation

extension PortfolioSimulation {
    private struct Position {
        let quantity: Int
        let signal: Row
        let basis: Int
        let offset: Double
        var age = 0
        var exit: String?
    }

    static func decimal(_ n: Double) throws -> Decimal {
        guard n.isFinite, let value = Decimal(string: String(n), locale: Locale(identifier: "en_US_POSIX")) else { throw invalid }
        return value
    }

    static func integer(_ decimal: Decimal, rounding: Decimal.RoundingMode = .plain) throws -> Int {
        var input = decimal, output = Decimal()
        NSDecimalRound(&output, &input, 0, rounding)
        guard !output.isNaN, output >= 0, output <= 9_000_000_000_000_000 else { throw invalid }
        return NSDecimalNumber(decimal: output).intValue
    }

    static func round8(_ n: Double) throws -> JSONValue {
        guard n.isFinite, let rounded = Double(String(format: "%.8f", n)) else { throw invalid }
        return .number(rounded)
    }

    func exitReason(_ price: Double, level: Double?, age: Int, factors: JSONValue?, hold: Int) -> String? {
        let parameters = spec["strategy"]?["parameters"]
        switch template {
        case "ma_cross":
            if let value = factors?["strategy_macd_dif"]?.doubleValue, value < 0 { return "DIF 跌破零轴" }
        case "rsi_reversion":
            if let value = factors?["strategy_rsi"]?.doubleValue, let target = parameters?["exit_rsi"]?.doubleValue,
               let period = parameters?["period"]?.intValue, value >= target {
                return "RSI\(period) 回到 \(String(format: "%g", target))"
            }
        case "boll_reversion":
            if let close = factors?["close"]?.doubleValue, let mid = factors?["strategy_boll_middle"]?.doubleValue,
               close >= mid { return "收盘回到 BOLL 中轨" }
        default:
            if let high = level, price <= high { return "收盘跌回突破位" }
        }
        return age >= hold ? "持满 \(hold) 个交易日" : nil
    }

    static func costs(_ amount: Int, side: String, rules: Row) throws -> (fees: Int, detail: JSONValue) {
        func rate(_ key: String) throws -> Int {
            guard let rate = rules[key]?.doubleValue else { throw Self.invalid }
            return try Self.integer(Decimal(amount) * Self.decimal(rate) / 10000)
        }
        guard let minimum = rules["minimum_commission"]?.intValue else { throw Self.invalid }
        let commission = try max(minimum, rate(side + "_bps"))
        let transfer = try rate("transfer_bps"), slip = try rate("slippage_bps")
        let tax = try side == "sell" ? rate("sell_tax_bps") : 0
        return (commission + transfer + tax + slip, .object(["commission": .number(Double(commission)), "transfer": .number(Double(transfer)),
                                                           "tax": .number(Double(tax)), "slippage": .number(Double(slip))]))
    }

    private func size(_ id: String, day: String, signalDay: String, book: [String: Position], price: Decimal,
                      budget: Int, cash: Int, rules: Row) throws -> (Int,String?,JSONValue?) {
        let memberships = groups.isEmpty ? [:] : signals[signalDay]?.memberships ?? [:]
        return try Self.entrySize(id, price: price, budget: budget, cash: cash, rules: rules, checkFee: history["definition"] != nil,
                                  positions: book.mapValues(\.quantity), memberships: memberships, mark: { symbol in
            guard let bar = tapes[symbol]?.raw[day] else { return (nil,nil) }
            guard tapes[symbol]?.raw[signalDay] != nil else { return (nil,"缺少信号日不复权收盘价") }
            return (bar.volume > 0 ? bar.open : nil,nil)
        }, feeFor: { try Self.costs($0, side: "buy", rules: rules).fees })
    }

    static func entrySize(_ id: String, price: Decimal, budget: Int, cash: Int, rules: Row, checkFee: Bool,
                          positions: [String:Int], memberships: [String:[String]], mark: (String) -> (Double?,String?),
                          feeFor: (Int) throws -> Int) throws -> (Int,String?,JSONValue?) {
        guard let lot = rules["lot"]?.intValue, lot == 100, price > 0 else { throw Self.invalid }
        func cost(_ n: Int) throws -> (Int,Int) {
            if n == 0 { return (0,0) }
            let amount = try Self.integer(price * Decimal(n * lot) * 100)
            return (amount,try feeFor(amount))
        }
        func search(_ count: Int, accepts: (Int,Int) throws -> Bool) throws -> Int {
            var lo = 0, hi = count
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                let (amount,fees) = try cost(mid)
                if try accepts(amount,fees) { lo = mid } else { hi = mid - 1 }
            }
            return lo
        }
        let limit = try Self.integer(min(Decimal(10_000_000 / lot), Decimal(max(0,budget)) / price / 100 / Decimal(lot)), rounding: .down)
        let requested = try search(limit) { $0 + $1 <= budget }
        let (gross,requestedFee) = try cost(requested)
        let insufficient = "可用预算不足一手", excessive = "费用超过成交金额"
        if !rules.keys.contains(where: { $0.hasSuffix("_exposure_pct") }) {
            if requested == 0 { return (0,insufficient,nil) }
            if checkFee && requestedFee > gross { return (0,excessive,nil) }
            return (requested * lot,nil,nil)
        }
        var audit: Row = ["cash_before": .number(Double(cash)), "budget": .number(Double(max(0,budget))),
                          "requested_quantity": .number(Double(requested * lot)), "approved_quantity": .number(0),
                          "nav_before": .null, "nav_after": .null, "limits": .array([])]
        var missing = [JSONValue](), holdings = [JSONValue](), marked = [String: Int]()
        for (symbol, quantity) in positions.sorted(by: { $0.key < $1.key }) {
            var item: Row = ["symbol": .text(symbol), "quantity": .number(Double(quantity)), "open": .null, "value": .null,
                             "groups": .array((memberships[symbol] ?? []).map(JSONValue.text))]
            let (open,issue) = mark(symbol)
            if let open {
                let value = try Self.integer(Self.decimal(open) * Decimal(quantity) * 100)
                marked[symbol] = value
                item["open"] = .text(String(open))
                item["value"] = .number(Double(value))
            } else {
                let reason = issue ?? "缺少可核验的当日开盘价"
                missing.append(.object(["symbol": .text(symbol), "reason": .text(reason)]))
            }
            holdings.append(.object(item))
        }
        audit["holdings"] = .array(holdings)
        if !missing.isEmpty {
            audit["missing_marks"] = .array(missing)
            return (0,"现有持仓开盘估值待核对",.object(audit))
        }
        let market = try Self.integer(marked.values.reduce(Decimal(0)) { $0 + Decimal($1) }), nav = cash + market
        audit["market_before"] = .number(Double(market))
        audit["nav_before"] = .number(Double(nav))
        audit["nav_after"] = audit["nav_before"]
        if nav <= 0 { return (0,"人民币账户开盘净值不足",.object(audit)) }
        let included = memberships[id] ?? []
        if rules["group_exposure_pct"] != nil && included.isEmpty { return (0,"缺少标的在信号日的板块成分依据",.object(audit)) }
        var caps = [(name: String, before: Int, include: Bool, key: String, percent: Double)]()
        if let pct = rules["stock_exposure_pct"]?.doubleValue {
            for key in Set(marked.keys).union([id]).sorted() { caps.append((key,marked[key] ?? 0,key == id,"stock_exposure_pct",pct)) }
        }
        if let pct = rules["group_exposure_pct"]?.doubleValue {
            var amounts = [String: Int]()
            for name in included { amounts[name] = 0 }
            for (symbol, value) in marked {
                for name in Set(memberships[symbol] ?? []) { amounts[name, default: 0] += value }
            }
            for name in amounts.keys.sorted() { caps.append((name,amounts[name] ?? 0,included.contains(name),"group_exposure_pct",pct)) }
        }
        if let pct = rules["gross_exposure_pct"]?.doubleValue { caps.append(("账户总持仓",market,true,"gross_exposure_pct",pct)) }
        func ceiling(_ percent: Double, _ fee: Int) throws -> Int {
            try Self.integer(Decimal(max(0, nav - fee)) * Self.decimal(percent) / 100, rounding: .down)
        }
        var approved = try search(requested) { amount,fee in
            try caps.allSatisfy { try $0.before + ($0.include ? amount : 0) <= ceiling($0.percent, fee) }
        }
        var (amount,fee) = try cost(approved)
        let tooMuch = fee > amount
        if tooMuch { approved = 0; amount = 0; fee = 0 }
        var bound = [String]()
        let limits = try caps.map { cap -> JSONValue in
            let maxRequested = try ceiling(cap.percent, requestedFee)
            let binding = requested > 0 && cap.before + (cap.include ? gross : 0) > maxRequested
            if binding { bound.append(cap.name) }
            return .object(["key": .text(cap.key), "name": .text(cap.name), "pct": .number(cap.percent),
                            "before": .number(Double(cap.before)), "includes_order": .bool(cap.include),
                            "after": .number(Double(cap.before + (cap.include ? amount : 0))),
                            "ceiling": .number(Double(try ceiling(cap.percent, fee))), "binding": .bool(binding)])
        }
        audit["limits"] = .array(limits)
        audit["approved_quantity"] = .number(Double(approved * lot))
        audit["nav_after"] = .number(Double(nav - fee))
        let reason = tooMuch ? excessive : requested == 0 ? insufficient : approved == 0 ? "敞口额度不足一手 · " + bound.joined(separator: "、") : nil
        return (approved * lot,reason,.object(audit))
    }

    static func version(_ history: JSONValue, engine: Int, spec: JSONValue, top: Bool, walk: Bool, rules: Row) throws -> JSONValue {
        var policy = rules
        policy["engine"] = .number(Double(engine))
        if walk { policy["walk_forward"] = history["walk_forward"] }
        else { policy["top_only"] = .bool(top) }
        if history["definition"] != nil { policy["execution_contract"] = .text("paper-ledger-v1") }
        if spec["plan"] != .object(["depth":.text("standard"), "criteria":.object([:])]) { policy["entry_plan"] = spec["plan"] }
        if spec["entry_day"] != .text("daily") { policy["entry_day"] = spec["entry_day"] }
        if spec["strategy"]?["template"] != .text("breakout") { policy["strategy"] = spec["strategy"] }
        if top || walk { policy["ranking_policy"] = history["ranking_policy"] }
        return try PortfolioHistory.digest(PortfolioHistory.encoded(.object(policy)))
    }

    func replay(_ days: [String], top: Bool, schedule: [String: String]? = nil, override: Row? = nil) throws -> JSONValue {
        let rules = override ?? self.rules
        guard let reservePct = rules["reserve_pct"]?.intValue, let capPct = rules["position_pct"]?.intValue,
              let maximum = rules["positions"]?.intValue, let hold = rules["hold_sessions"]?.intValue,
              let protection = rules["open_protection_pct"]?.intValue, let first = days.first, let last = days.last else { throw Self.invalid }
        var cash = capital, peak = capital, drawdown = 0.0, totalFees = 0, buys = 0
        let reserve = capital * reservePct / 100, cap = capital * capPct / 100
        var order = [String](), book = [String: Position](), queue = [Row](), closes = [String: Double]()
        var fills = [JSONValue](), decisions = [JSONValue](), daily = [JSONValue]()
        for (id,tape) in tapes { closes[id] = tape.raw.keys.filter { $0 < first }.max().flatMap { tape.raw[$0]?.close } }
        for day in days {
            try Task.checkCancellation()
            guard let ranked = signals[day] else { throw Self.invalid }
            func openingBlock(_ symbol: String, buy: Bool) throws -> String? {
                guard let bar = tapes[symbol]?.raw[day] else { return "缺开盘行情" }
                if history["definition"] != nil && bar.volume == 0 { return "当日无成交量" }
                guard let previous = closes[symbol] else { throw Self.invalid }
                let mark = try Self.integer(Self.decimal(bar.open) * 100)
                let threshold = try Self.integer(Self.decimal(previous) * Decimal(buy ? 100 + protection : 100 - protection))
                return (buy ? mark >= threshold : mark <= threshold) ? "触及模拟开盘保护" : nil
            }
            func decision(_ signal: Row, _ state: String, _ reason: String, risk: JSONValue? = nil) -> JSONValue {
                var row: Row = ["date": .text(day), "symbol": signal["symbol"] ?? .null, "state": .text(state), "reason": .text(reason)]
                if state != "entry_filtered" { row["group_ranks"] = signal["group_ranks"] }
                if state != "exit_deferred" { row["rank"] = signal["rank"] }
                if state != "entry_filtered" && state != "exit_deferred" { row["signal_date"] = signal["date"] }
                if state == "rank_unverified" { row["pending_groups"] = signal["pending_groups"] }
                row["risk"] = risk
                return .object(row)
            }
            func execute(_ symbol: String, _ side: String, _ quantity: Int, _ signal: Row, _ reason: String, basis: Int? = nil, risk: JSONValue? = nil) throws -> Int {
                guard let price = tapes[symbol]?.raw[day]?.open else { throw Self.invalid }
                let amount = try Self.integer(Self.decimal(price) * Decimal(quantity) * 100)
                let costs = try Self.costs(amount, side: side, rules: rules)
                totalFees += costs.fees
                cash += (side == "buy" ? -amount : amount) - costs.fees
                guard abs(cash) <= 9_000_000_000_000_000 else { throw Self.invalid }
                var row: Row = ["date": .text(day), "symbol": .text(symbol), "side": .text(side), "quantity": .number(Double(quantity)),
                                "price": .number(price), "amount": .number(Double(amount)), "fees": .number(Double(costs.fees)),
                                "costs": costs.detail, "cash": .number(Double(cash)), "signal_date": signal["date"] ?? .null,
                                "rank": signal["rank"] ?? .null, "reason": .text(reason)]
                row["group_ranks"] = signal["group_ranks"]
                row["risk"] = risk
                if let basis { row["realized"] = .number(Double(amount - costs.fees - basis)) }
                fills.append(.object(row))
                return amount + costs.fees
            }
            for id in order {
                guard let position = book[id] else { throw Self.invalid }
                if let offset = tapes[id]?.offsets[day], abs(offset - position.offset) >= 0.011 {
                    throw APIError.http(status: 422, detail: "\(id) 在 \(day) 持仓期间发生复权变化，缺少权益事件流水")
                }
                guard let reason = position.exit else { continue }
                var block = try openingBlock(id, buy: false)
                if block == nil, history["definition"] != nil, let open = tapes[id]?.raw[day]?.open {
                    let amount = try Self.integer(Self.decimal(open) * Decimal(position.quantity) * 100)
                    if try Self.costs(amount, side: "sell", rules: rules).fees > amount { block = "费用超过成交金额" }
                }
                if let block { decisions.append(decision(position.signal,"exit_deferred",block)); continue }
                _ = try execute(id,"sell",position.quantity,position.signal,reason,basis: position.basis)
                book.removeValue(forKey: id)
            }
            order.removeAll { book[$0] == nil }
            for signal in queue {
                guard let id = signal["symbol"]?.stringValue, let date = signal["date"]?.stringValue,
                      let original = tapes[id]?.offsets[date] else { throw Self.invalid }
                var quantity = 0, risk: JSONValue?, reason: String?
                if book[id] != nil { reason = "已有仓位" }
                else if book.count >= maximum { reason = "仓位已满" }
                else {
                    reason = try openingBlock(id, buy: true)
                    if let offset = tapes[id]?.offsets[day], abs(offset - original) >= 0.011, reason != "当日无成交量" {
                        throw APIError.http(status: 422, detail: "\(id) 在信号日至 \(day) 开盘之间发生复权变化，缺少权益事件流水")
                    }
                    if reason == nil, let price = tapes[id]?.raw[day]?.open {
                        (quantity,reason,risk) = try size(id, day: day, signalDay: date, book: book, price: Self.decimal(price),
                                                          budget: min(cap,cash-reserve), cash: cash, rules: rules)
                    }
                }
                if let reason { decisions.append(decision(signal,"entry_skipped",reason,risk: risk)); continue }
                let label = signal["signal_reason"]?.stringValue ?? (signal["state"] == .text("breakout") ? "收盘突破" : "收盘放量突破")
                let basis = try execute(id,"buy",quantity,signal,label,risk: risk)
                buys += 1
                order.append(id)
                book[id] = Position(quantity: quantity, signal: signal, basis: basis, offset: original)
            }
            for (id,tape) in tapes {
                guard let close = tape.raw[day]?.close else { continue }
                closes[id] = close
                guard var position = book[id] else { continue }
                position.age += 1
                if position.exit == nil {
                    let factors = ranked.rows.first { $0.row["symbol"] == .text(id) }?.row["factors"]
                    position.exit = exitReason(close, level: position.signal["prior_high"]?.doubleValue, age: position.age, factors: factors, hold: hold)
                }
                book[id] = position
            }
            queue.removeAll(keepingCapacity: true)
            let confirmed = ranked.rows.filter(\.enter).map(\.row)
            for item in ranked.rows {
                if let reason = item.row["entry_reason"]?.stringValue { decisions.append(decision(item.row,"entry_filtered",reason)) }
            }
            for (i,row) in confirmed.enumerated() {
                let groupRanks = row["group_ranks"]?.objectValue
                let winner = groupRanks?.values.contains(.number(1)) ?? (i == 0 && row["pending_groups"] == nil)
                if !(schedule.map { $0[day] == "top" } ?? top) || winner { queue.append(row) }
                else if row["pending_groups"] != nil { decisions.append(decision(row,"rank_unverified","成分行情不足，无法确认第一名")) }
                else { decisions.append(decision(row,"rank_skipped",groupRanks == nil ? "样本内同日仅取排名第一" : "未取得所属概念板块的当日第一名")) }
            }
            let market = try book.reduce(0) { total,item in
                guard let price = closes[item.key] else { throw Self.invalid }
                return try total + Self.integer(Self.decimal(price) * Decimal(item.value.quantity) * 100)
            }
            let equity = cash + market
            guard abs(equity) <= 9_000_000_000_000_000 else { throw Self.invalid }
            peak = max(peak,equity)
            let dd = try Self.round8(Double(peak-equity) / Double(peak) * 100)
            drawdown = max(drawdown, dd.doubleValue ?? 0)
            daily.append(.object(["date": .text(day), "cash": .number(Double(cash)), "market_value": .number(Double(market)),
                                  "equity": .number(Double(equity)), "drawdown_pct": dd, "positions": .number(Double(book.count)),
                                  "eligible": .number(Double(ranked.eligible)), "signals": .number(Double(confirmed.count))]))
            if day == last { decisions += queue.map { decision($0,"entry_expired","次日开盘超出回测区间") } }
        }
        guard let equity = daily.last?["equity"]?.intValue else { throw Self.invalid }
        let pnl = equity - capital
        let stats: Row = ["buys": .number(Double(buys)), "sells": .number(Double(fills.count - buys)), "pnl": .number(Double(pnl)),
                          "return_pct": try Self.round8(Double(pnl) / Double(capital) * 100), "drawdown_pct": .number(drawdown),
                          "fees": .number(Double(totalFees)), "open_positions": .number(Double(book.count))]
        return .object(["id": .text(schedule != nil ? "walk" : top ? "top" : "all"),
                        "strategy_version": try Self.version(history, engine: engine, spec: spec, top: top, walk: schedule != nil, rules: rules), "stats": .object(stats),
                        "fills": .array(fills), "decisions": .array(decisions), "daily": .array(daily)])
    }
}
