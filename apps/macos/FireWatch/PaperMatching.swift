import Foundation

extension PaperStrategies {
    private typealias Math = PortfolioSimulation
    private struct Blocked: Error { let reason: String }

    func active(_ strategy: String) throws -> (config: JSONValue, spec: JSONValue, top: Bool) {
        guard let row = try db.rows("SELECT config,variant,version FROM paper_strategies WHERE client=? AND account=? AND id=?",
                                    scope+[strategy]).first else { throw missing }
        let config = try NativeWorkspace.decode(row["config"])
        let spec = try NativeStrategy.spec(config["definition"]?["spec"] ?? .object([:]))
        guard let rules = spec["rules"]?.objectValue else { throw invalid }
        let top = row["variant"] == .text("top")
        let groups = config["groups"]?.arrayValue ?? []
        let engine = groups.isEmpty ? 1 : groups.contains { $0["catalog_board"] != nil } ? 3 : 2
        guard try Math.version(config, engine: engine, spec: spec, top: top, walk: false, rules: rules) == row["version"] else {
            throw APIError.http(status: 409, detail: "策略规则版本已变化，请从新回测接入。")
        }
        return (config,spec,top)
    }

    private func evidence(_ quote: Quote?, symbol: String, reference: Double?, ioc: Bool) -> String? {
        guard let quote, quote.source == "tencent" else { return "未收到腾讯财经开盘行情" }
        guard quote.symbol == symbol, quote.currency == "CNY" else { return "开盘快照的标的或币种不符" }
        guard let time = try? Date(quote.asOf,strategy: .iso8601), let price = quote.open, let prior = quote.previousClose,
              let quantity = quote.volume, [price,prior,quantity].allSatisfy({ $0.isFinite && $0 > 0 }) else { return "开盘价或成交量不可用" }
        let age = at.timeIntervalSince(time)
        guard !quote.stale, age >= (ioc ? 0 : -3), age <= 30, time.ISO8601Format(PortfolioHistory.stampFormat) >= today+"T09:30:00+08:00" else {
            return "开盘快照已过期或尚未进入连续交易"
        }
        guard let reference else { return "缺少信号日不复权收盘价" }
        return abs(prior-reference) >= 0.011 ? "前收盘价与计划不符，需核对除权或行情变更" : nil
    }

    private func matchBook(_ order: inout Row, symbol: String, side: String, quote: Quote, target: Int,
                           opening: Double) throws -> (Double,Int) {
        let buy = side == "buy", label = buy ? "卖一" : "买一"
        guard let level = buy ? quote.bestAsk : quote.bestBid else { throw Blocked(reason: label+"缺少可核对的盘口价量") }
        guard level.price > 0, level.price <= 1e12, let shares = Int(exactly:level.size), (0...100_000_000_000_000).contains(shares),
              let time = try? Date(quote.asOf,strategy: .iso8601) else { throw Blocked(reason: label+"价格或挂单股数无效") }
        let snapshot = String(time.ISO8601Format().dropLast()) + "+00:00"
        let row = try db.rows("""
            SELECT COALESCE(SUM(CASE WHEN json_extract(e.data,'$.book.snapshot_at')=? THEN json_extract(e.data,'$.quantity') ELSE 0 END),0) AS used,
                   MAX(json_extract(e.data,'$.book.snapshot_at')) AS latest
            FROM paper_strategies s JOIN paper_strategy_plans p ON p.strategy=s.id JOIN paper_strategy_order_events e ON e.plan=p.id
            WHERE s.client=? AND s.account=? AND p.execution_day=? AND e.symbol=? AND e.side=? AND e.state IN ('partial','filled','unfilled')
            """, [snapshot]+scope+[today,symbol,side]).first
        guard let used = row?["used"]?.intValue, used >= 0 else { throw invalid }
        if let latest = row?["latest"]?.stringValue, latest > snapshot { throw Blocked(reason:"盘口快照早于该账户已确认的报价") }
        let available = max(0,shares-used)
        var quantity = min(target,available)
        if buy || quantity < target { quantity = quantity/100*100 }
        if buy ? level.price > opening : level.price < opening {
            order["remainder_reason"] = .text("对手一档报价超出开盘限价")
            quantity = 0
        } else if quantity < target { order["remainder_reason"] = .text("对手一档剩余数量不足") }
        order["book"] = .object(["side":.text(buy ? "ask" : "bid"),"price":.text(String(level.price)),
                                 "snapshot_at":.text(snapshot),"shares":.number(Double(shares)),
                                 "used_shares":.number(Double(used)),"available_shares":.number(Double(available))])
        order["limit_price"] = .text(String(opening))
        order["requested_quantity"] = .number(Double(target))
        order["remaining_quantity"] = .number(Double(target-quantity))
        return (level.price,quantity)
    }

    private func matchedRisk(_ risk: JSONValue, price: Decimal, quantity: Int, gross: Int, fee: Int) throws -> JSONValue {
        guard var audit = risk.objectValue, let before = audit["nav_before"]?.intValue,
              let limits = audit["limits"]?.arrayValue else { throw invalid }
        let marked = try Math.integer(price*Decimal(quantity)*100)
        let nav = before + marked - gross - fee
        audit["limits"] = .array(try limits.map { value in
            guard var cap = value.objectValue, let prior = cap["before"]?.intValue, let pct = cap["pct"]?.doubleValue else { throw invalid }
            let after = prior + (cap["includes_order"] == .bool(true) ? marked : 0)
            let ceiling = try Math.integer(Decimal(nav)*Math.decimal(pct)/100,rounding:.down)
            guard after <= ceiling else { throw Blocked(reason:"实际撮合后的开盘敞口超限") }
            cap["after"] = .number(Double(after))
            cap["ceiling"] = .number(Double(ceiling))
            return JSONValue.object(cap)
        })
        audit["nav_after"] = .number(Double(nav))
        audit["matched_quantity"] = .number(Double(quantity))
        audit["matched_amount"] = .number(Double(gross))
        audit["matched_fee"] = .number(Double(fee))
        audit["matched_open_value"] = .number(Double(marked))
        return .object(audit)
    }

    func opening(_ strategy: String, _ id: String, preview: Bool, input: JSONValue?, quotes: [String:Quote]?) throws -> JSONValue {
        try own(strategy)
        let original = try plan(strategy,id)
        if original["outcome"] != .null {
            guard !preview else { throw conflict }
            return try describePlan(original)
        }
        guard original["execution_day"] == .text(today), stamp >= today+"T09:30:00+08:00", stamp < today+"T09:45:00+08:00" else {
            throw APIError.http(status:409,detail:"请在计划执行日 09:30 至 09:45（上海时间）确认模拟成交")
        }
        let settings = try active(strategy)
        let value = try NativeWorkspace.decode(original["payload"])
        let (pending,cancelled) = try orders(id,value)
        guard pending.count > 0 || cancelled.isEmpty, (value["revision"]?.intValue ?? 0) == (input?["revision"] ?? .number(0)).intValue else { throw conflict }
        guard var payload = value.objectValue, let day = original["signal_day"]?.stringValue,
              let limit = payload["capital"]?.intValue, limit >= 0,
              let mode = (input?["matching"] ?? .text("open")).stringValue, ["book_ioc","open"].contains(mode),
              let rules = settings.spec["rules"]?.objectValue, let protection = rules["open_protection_pct"]?.intValue,
              let positionCount = rules["positions"]?.intValue, let percent = rules["position_pct"]?.intValue,
              let reserve = rules["reserve_pct"]?.intValue else { throw invalid }
        let ioc = mode == "book_ioc"
        let paused = try revisions().1
        let paper = NativePaper(db:db,owner:scope[0],account:scope[1])
        let snapshot = try paper.execute(.account,body:nil)
        guard let wallet = snapshot["wallets"]?.arrayValue?.first(where:{ $0["currency"] == .text("CNY") }),
              let before = wallet["cash"]?.intValue, let contributed = wallet["net_contributions"]?.intValue else {
            throw APIError.http(status:409,detail:"请先转入人民币模拟资金")
        }
        var cash = before, positions = [String:Int]()
        let capital = min(max(0,contributed),limit)
        guard capital <= 9_000_000_000_000_000 else { throw invalid }
        for row in snapshot["positions"]?.arrayValue ?? [] where row["currency"] == .text("CNY") {
            guard let symbol = row["symbol"]?.stringValue, let quantity = row["quantity"]?.intValue else { throw invalid }
            positions[symbol] = quantity
        }
        let memberships = payload["risk_groups"]?.objectValue?.mapValues { $0.arrayValue?.compactMap(\.stringValue) ?? [] } ?? [:]
        var closes = payload["risk_closes"]?.objectValue ?? [:], targets = Set<String>()
        var reviewed = Set<String>()
        for order in pending {
            guard let symbol = order["symbol"]?.stringValue, NativeFeed.domestic(symbol), let side = order["side"]?.stringValue, reviewed.insert(symbol + "/" + side).inserted else { throw invalid }
            closes[symbol] = order["reference"]
            if paused == .null || order["side"] == .text("sell") { targets.insert(symbol) }
        }
        if rules.keys.contains(where:{ $0.hasSuffix("_exposure_pct") }), paused == .null,
           pending.contains(where:{ $0["side"] == .text("buy") }) { targets.formUnion(positions.keys) }
        guard let quotes else { return .array(targets.sorted().map(JSONValue.text)) }
        guard targets.isSubset(of: Set(quotes.keys)) else { throw APIError.http(status:502, detail:"开盘行情暂不完整，请在执行窗口内重试。") }
        func mark(_ symbol: String) -> (Double?,String?) {
            let issue = evidence(quotes[symbol],symbol:symbol,reference:closes[symbol]?.doubleValue,ioc:ioc)
            return (issue == nil ? quotes[symbol]?.open : nil,issue)
        }
        var results = [JSONValue]()
        for pendingOrder in pending {
            try Task.checkCancellation()
            guard var order = pendingOrder.objectValue, let key = order["id"]?.stringValue,
                  key.wholeMatch(of: NativeWorkspace.uuidV4) != nil, let symbol = order["symbol"]?.stringValue,
                  let side = order["side"]?.stringValue, ["buy","sell"].contains(side),
                  let reason = order["reason"]?.stringValue, let level = order["level"]?.doubleValue else { throw invalid }
            let prior = positions[symbol] ?? 0, buy = side == "buy"
            if ioc { order["matching"] = .text(mode) }
            do {
                if buy && paused != .null {
                    order["control_id"] = paused
                    throw Blocked(reason:"账户已暂停策略开仓")
                }
                if buy && (prior > 0 || positions.count >= positionCount) {
                    throw Blocked(reason:prior > 0 ? "已有同股持仓" : "达到人民币持仓数量上限")
                }
                if !buy {
                    let latest = try db.rows("SELECT id FROM paper_fills WHERE client=? AND account=? AND symbol=? ORDER BY id DESC LIMIT 1",scope+[symbol]).first
                    let expected = order["last_fill_id"] ?? order["buy_id"]
                    guard prior > 0, expected != nil, latest?["id"] == expected else { throw Blocked(reason:"持仓已有其他成交，请手工复核") }
                }
                let (open,issue) = mark(symbol)
                guard let open, let quote = quotes[symbol], let previous = quote.previousClose else { throw Blocked(reason:issue ?? "缺少开盘行情") }
                let opening = try Math.decimal(open)
                let threshold = try Math.integer(Math.decimal(previous) * Decimal(buy ? 100+protection : 100-protection))
                let cents = try Math.integer(opening*100)
                if buy ? cents >= threshold : cents <= threshold { throw Blocked(reason:"触及模拟开盘保护") }
                func charge(_ amount: Int) throws -> Int {
                    try paper.tradeFee(amount,side:side,fallback: Math.costs(amount,side:side,rules:rules).fees)
                }
                var quantity = prior, price = open
                if buy {
                    let budget = max(0,min(capital*percent/100,cash-capital*reserve/100))
                    let (size,issue,risk) = try Math.entrySize(symbol,price:opening,budget:budget,cash:cash,rules:rules,checkFee:true,
                                                               positions:positions,memberships:memberships,mark:mark,feeFor:charge)
                    order["risk"] = risk
                    guard size > 0 else { throw Blocked(reason:risk == nil ? "可用资金不足一手或须保留现金" : issue ?? "敞口额度不足一手") }
                    quantity = size
                }
                if ioc {
                    (price,quantity) = try matchBook(&order,symbol:symbol,side:side,quote:quote,target:quantity,opening:open)
                }
                let text = NSDecimalNumber(decimal:try Math.decimal(price)).stringValue
                guard let amount = quantity == 0 ? 0 : Money.fillCents(price:text,quantity:quantity) else { throw Blocked(reason:"成交金额或数量超限") }
                let fee = try quantity == 0 ? 0 : charge(amount)
                guard fee <= amount else { throw Blocked(reason:"费用超过成交金额") }
                if ioc, let risk = order["risk"] {
                    order["risk"] = try matchedRisk(risk,price:opening,quantity:quantity,gross:amount,fee:fee)
                }
                order["quantity"] = .number(Double(quantity))
                order["fee"] = .number(Double(fee))
                if quantity == 0 {
                    order["state"] = .text("unfilled")
                } else {
                    guard try db.rows("SELECT 1 FROM paper_fills WHERE client=? AND account=? AND request=?",scope+[key]).isEmpty else {
                        throw Blocked(reason:"委托标识已对应其他成交，请核对台账")
                    }
                    let partial = (order["remaining_quantity"]?.intValue ?? 0) > 0
                    order["state"] = .text(preview ? (partial ? "partial_ready" : "ready") : (partial ? "partial" : "filled"))
                    order["price"] = .text(text)
                    order["amount"] = .number(Double(amount))
                    order["quote_as_of"] = .text(quote.asOf)
                    if buy { positions[symbol] = quantity; cash -= amount + fee }
                    else { positions[symbol] = prior == quantity ? nil : prior-quantity; cash += amount-fee }
                    if !preview {
                        let note = (ioc ? "策略限价一档模拟" : "策略开盘模拟") + " · " + day + " · " + reason
                        let body: JSONValue = .object(["request_id":.text(key),"symbol":.text(symbol),"side":.text(side),
                            "price":.text(text),"quantity":.number(Double(quantity)),"fee":.text(Money.decimalString(fee)),
                            "note":.text(note),"anchor":.text("strategy:\(strategy):\(id)"),"quote_as_of":.text(quote.asOf)])
                        try paper.fill(body,quote:quote,opening:true,book:ioc)
                        guard let fill = try db.rows("SELECT id,fee FROM paper_fills WHERE client=? AND account=? AND request=?",scope+[key]).first,
                              let fillID = fill["id"]?.intValue, fill["fee"] == order["fee"] else { throw conflict }
                        order["fill_id"] = fill["id"]
                        if let row = try db.rows("""
                            SELECT id,revision FROM decision_links WHERE client=? AND account=? AND kind='order' AND target=? AND removed IS NULL
                            """, scope + [id+"/"+key]).first {
                            guard let file = row["id"]?.stringValue, let revision = row["revision"]?.intValue else { throw conflict }
                            try NativeDecision(db: db,scope: scope,now: at).attach(DecisionRef(id: file,revision: revision),
                                kind: .paper,target: String(fillID),origin: "order")
                        }
                        if buy {
                            try db.rows("INSERT OR REPLACE INTO paper_strategy_lots(strategy,symbol,buy_id,opened,signal_day,level) VALUES(?,?,?,?,?,?)",
                                        [strategy,symbol,String(fillID),today,day,String(level)])
                        } else if let buyID = order["buy_id"]?.intValue {
                            let whereLot = " WHERE strategy=? AND symbol=? AND buy_id=?"
                            let args = [strategy,symbol,String(buyID)]
                            if prior > quantity {
                                try db.rows("UPDATE paper_strategy_lots SET last_fill_id=?"+whereLot,[String(fillID)]+args)
                            } else { try db.rows("DELETE FROM paper_strategy_lots"+whereLot,args) }
                            guard db.changes == 1 else { throw conflict }
                        } else { throw invalid }
                    }
                }
            } catch let error as Blocked {
                order["state"] = .text("blocked")
                order["blocked_reason"] = .text(error.reason)
                if let target = order["requested_quantity"] {
                    order["quantity"] = .number(0)
                    order["remaining_quantity"] = target
                    order.removeValue(forKey:"remainder_reason")
                }
            }
            results.append(.object(order))
            if !preview {
                guard let state = order["state"]?.stringValue else { throw invalid }
                try db.rows("INSERT INTO paper_strategy_order_events(plan,order_id,symbol,side,state,at,data) VALUES(?,?,?,?,?,?,?)",
                            [id,key,symbol,side,state,stamp,try json(.object(order))])
            }
        }
        try Task.checkCancellation()
        if preview {
            var result: Row = ["id":.text(id),"revision":payload["revision"] ?? .null,"as_of":.text(stamp),"orders":.array(results),
                               "cash_before":.number(Double(before)),"cash_after":.number(Double(cash))]
            if ioc { result["matching"] = .text(mode) }
            return .object(result)
        }
        if ioc { payload["matching"] = .text(mode) }
        try db.rows("UPDATE paper_strategy_plans SET outcome=?,executed_at=?,payload=? WHERE id=? AND outcome IS NULL",
                    [try json(.array(results+cancelled)),stamp,try json(.object(payload)),id])
        guard db.changes == 1 else { throw conflict }
        try db.rows("DELETE FROM paper_strategy_plan_jobs WHERE strategy=? AND signal_day=?",[strategy,day])
        return try describePlan(plan(strategy,id))
    }
}
