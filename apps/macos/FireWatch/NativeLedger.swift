import Foundation

struct NativeLedger {
    typealias Row = [String:JSONValue]
    let db: WorkspaceDatabase
    let account: String
    let user: String
    let quotes: [String:Quote]

    enum Operation {
        case snapshot, merged(String), fees, batch, occurrence, history(Int), audit, save(LedgerAudit,JSONValue,[String:[Bar]])
    }

    struct Request {
        let account: String
        let action: Operation
        init(account:String, action:Operation) {
            self.account = account
            self.action = action
        }
        init?(_ path:String, method:String) {
            guard path.hasPrefix("/api/ledger/") || path.hasPrefix("/api/eod-audit/"),
                  let url = URLComponents(string:path) else { return nil }
            let p = url.path.split(separator:"/").map(String.init)
            guard p.count >= 3 else { return nil }
            account = p[2]
            switch (method,p[1],p.dropFirst(3).joined(separator:"/")) {
            case ("GET","ledger",""): action = .snapshot
            case ("GET","ledger","merged"): action = .merged(url.queryItems?.first { $0.name == "currency" }?.value ?? "CNY")
            case ("PUT","ledger","fees"): action = .fees
            case ("POST","ledger","import"): action = .batch
            case ("PUT","ledger","occurrence"): action = .occurrence
            case ("POST","eod-audit","audit"): action = .audit
            case ("GET","eod-audit","audit/history"):
                guard let n = Int(url.queryItems?.first { $0.name == "limit" }?.value ?? "30") else { return nil }
                action = .history(min(100,max(1,n)))
            default: return nil
            }
        }
    }

    static let invalid = APIError.http(status:422,detail:"请核对台账导入格式、金额、数量和币种。")
    static let conflict = APIError.http(status:422,detail:"此流水号已用于其他操作。")
    static func isETF(_ symbol:String) -> Bool { ["sh51","sh56","sh58","sz15","sz16"].contains { symbol.hasPrefix($0) } }

    func execute(_ action:Operation, body:JSONValue?, market:URL) throws -> JSONValue {
        guard let rules = try db.rows("""
            SELECT buy_bps,sell_bps,minimum,coalesce(transfer_fee_cents,0) AS transfer,
                   coalesce(cny_buy_schedule,0) AS scheduled FROM brokerage_accounts a
            LEFT JOIN ledger_fee_rules l ON a.id=l.account WHERE a.id=? AND a.user=?
            """,[account,user]).first else { throw APIError.http(status:404,detail:"找不到该证券账户。") }
        let transfer = rules["transfer"] ?? .number(0), schedule = rules["scheduled"] == .number(1)
        switch action {
        case .occurrence:
            try correctTime(body)
            return .object(try snapshot(nil))
        case .audit: return .object(try snapshot(nil))
        case .save(let audit,let expected,let histories):
            guard try JSONValue.object(snapshot(nil)) == expected else {
                throw APIError.http(status:409,detail:"台账已更新，请重新核对。")
            }
            let strategies = PaperStrategies(db:db,scope:["user:"+user,account],at:audit.now,market:market)
            let rows = try db.rows("""
                SELECT p.id,p.payload FROM paper_strategy_plans p JOIN paper_strategies s ON s.id=p.strategy
                WHERE s.client=? AND s.account=? AND p.execution_day=? AND p.signal_day<p.execution_day ORDER BY p.id
                """,["user:"+user,account,audit.day])
            var orders: [JSONValue]?
            for row in rows {
                let payload = try NativeWorkspace.decode(row["payload"])
                if payload["pending_data"]?.boolValue == true || payload["pending_data"]?.stringValue?.isEmpty == false { continue }
                guard let id = row["id"]?.stringValue else { throw APIError.invalidResponse }
                if orders == nil { orders = [] }
                try orders?.append(contentsOf:strategies.orders(id,payload).0.filter { $0["side"] == .text("buy") })
            }
            var report = try audit.report(expected,account:account,histories:histories,plan:orders)
            let json = String(decoding:try JSONEncoder().encode(report),as:UTF8.self)
            try Task.checkCancellation()
            try db.rows("INSERT INTO ledger_audits(account,result) VALUES(?,?)",[account,json])
            report["ok"] = .bool(true)
            return .object(report)
        case .history(let limit):
            let rows = try db.rows("SELECT result FROM ledger_audits WHERE account=? ORDER BY id DESC LIMIT ?",[account,String(limit)])
            return .object(["history":.array(try rows.map { try NativeWorkspace.decode($0["result"]) })])
        case .fees:
            guard let fee = (body?["transfer_fee_cents"] ?? .number(0)).intValue, (0...1_000_000).contains(fee),
                  case .bool(let enabled) = body?["cny_buy_schedule"] ?? .bool(schedule) else { throw Self.invalid }
            try db.rows("""
                INSERT INTO ledger_fee_rules VALUES(?,?,?) ON CONFLICT(account) DO UPDATE SET
                transfer_fee_cents=excluded.transfer_fee_cents,cny_buy_schedule=excluded.cny_buy_schedule
                """,[account,String(fee),enabled ? "1":"0"])
            return .object(["transfer_fee_cents":.number(Double(fee)),"cny_buy_schedule":.bool(enabled)])
        case .merged(let currency):
            return .object(try snapshot(currency))
        case .snapshot,.batch:
            var conflicts = [JSONValue](), accepted = 0
            if case .batch = action {
                guard let body, try JSONEncoder().encode(body).count <= 24000,
                      let records = body["records"]?.arrayValue, !records.isEmpty, records.allSatisfy({ $0.objectValue != nil }),
                      let source = (body["source"] ?? .text("statement")).stringValue, source.unicodeScalars.count <= 64 else { throw Self.invalid }
                for record in records {
                    try Task.checkCancellation()
                    try db.rows("SAVEPOINT ledger_record")
                    do {
                        try recordEntry(record,source:source,rules:rules)
                        accepted += 1
                    } catch APIError.http(status:422,detail:let detail) {
                        try db.rows("ROLLBACK TO ledger_record")
                        conflicts.append(.object(["request_id":record["request_id"] ?? .null,"reason":.text(detail ?? "流水无效")]))
                    }
                    try db.rows("RELEASE ledger_record")
                }
            }
            var data = try snapshot(nil)
            data["transfer_fee_cents"] = transfer
            data["cny_buy_schedule"] = .bool(schedule)
            if case .batch = action {
                return .object(["imported":.number(Double(accepted)),"skipped":.number(0),"conflicts":.array(conflicts),"snapshot":.object(data)])
            }
            return .object(data)
        }
    }

    private func recordEntry(_ item:JSONValue, source:String, rules:Row) throws {
        func identifier(_ value: JSONValue?) throws -> String {
            guard let text = value?.stringValue, text.unicodeScalars.count <= 160,
                  !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                throw APIError.http(status:422,detail:"无效的流水号。")
            }
            return text
        }
        let id = try identifier(item["request_id"])
        let key = [account,id]
        let stamp = Date().ISO8601Format(.init(includingFractionalSeconds:true))
        guard let kind = (item["kind"] ?? .text("fill")).stringValue else { throw Self.invalid }
        let cash = try db.rows("SELECT currency,delta,kind FROM ledger_cash WHERE account=? AND request=?",key).first
        let fill = try db.rows("SELECT symbol,side,price,quantity,order_id,note FROM ledger_fills WHERE account=? AND request=?",key).first
        if let time = try StatementFile.occurrence(item["occurred_at"]), let text = item["occurred_at"]?.stringValue {
            if cash != nil || fill != nil {
                let old = try db.rows("SELECT imported_at FROM ledger_occurrences WHERE account=? AND request=?",key).first
                guard let old, try StatementFile.occurrence(old["imported_at"]) == time else {
                    throw APIError.http(status:422, detail:"发生时间与原导入不一致，请在原流水补录或更正。")
                }
            } else {
                try db.rows("""
                    INSERT INTO ledger_occurrences(account,request,occurred_at,source,recorded_at,imported_at) VALUES(?,?,?,?,?,?)
                    """,key + [text, source.isEmpty ? "对账单" : source,stamp,text])
            }
        }
        if kind != "fill" {
            guard ["deposit","withdraw","dividend","dividend_tax","interest"].contains(kind),
                  let currency = item["currency"]?.stringValue, Market.allCases.contains(where:{ $0.currency == currency }),
                  let raw = item["amount"]?.stringValue, raw == raw.trimmingCharacters(in:.whitespacesAndNewlines),
                  let amount = Money.cents(from:raw), amount > 0 else { throw Self.invalid }
            let delta = ["deposit","dividend","interest"].contains(kind) ? amount : -amount
            guard fill == nil else { throw Self.conflict }
            if let cash {
                guard cash["currency"] == .text(currency), cash["delta"]?.intValue == delta, cash["kind"] == .text(kind) else { throw Self.conflict }
                return
            }
            let balance = try db.rows("""
                SELECT coalesce(sum(delta),0) AS n FROM (
                SELECT delta FROM ledger_cash WHERE account=?1 AND currency=?2 UNION ALL
                SELECT CASE WHEN side='buy' THEN -amount-fee ELSE amount-fee END FROM ledger_fills WHERE account=?1 AND currency=?2)
                """,[account,currency]).first?["n"]?.intValue
            guard let balance, balance.magnitude <= 9_000_000_000_000_000, (balance+delta).magnitude <= 9_000_000_000_000_000 else { throw Self.invalid }
            try db.rows("""
                INSERT INTO ledger_cash(account,request,kind,currency,delta,balance,created_at,source) VALUES(?,?,?,?,?,?,?,?)
                """,key+[kind,currency,String(delta),String(balance+delta),stamp,source])
            return
        }
        guard cash == nil else { throw Self.conflict }
        let order = try identifier(item["order"] ?? .text(id))
        let symbol = try MarketSymbol.normalize(item["symbol"]?.stringValue ?? "")
        let currency = try MarketSymbol.tradingCurrency(symbol)
        guard item["currency"] == nil || item["currency"] == .null || item["currency"] == .text(currency) else { throw Self.invalid }
        guard let side = item["side"]?.stringValue, ["buy","sell"].contains(side),
              let qty = item["quantity"]?.intValue, (1...10_000_000).contains(qty),
              let note = (item["note"] ?? .text("")).stringValue, note.unicodeScalars.count <= 500,
              let price = item["price"]?.stringValue,
              let amount = Money.fillCents(price:price,quantity:qty,maximum:1_000_000_000_000_000) else { throw Self.invalid }
        if let fill {
            guard fill["symbol"] == .text(symbol), fill["side"] == .text(side), fill["quantity"]?.intValue == qty,
                  fill["order_id"] == .text(order), fill["note"] == .text(note),
                  let previous = fill["price"]?.stringValue, Decimal(string:previous) == Decimal(string:price) else { throw Self.conflict }
            return
        }
        let prior = try db.rows("""
            SELECT symbol,side,sum(amount) AS gross,sum(commission) AS paid FROM ledger_fills
            WHERE account=? AND order_id=? GROUP BY symbol,side
            """,[account,order])
        guard prior.count <= 1, prior.allSatisfy({ $0["symbol"] == .text(symbol) && $0["side"] == .text(side) }) else {
            throw APIError.http(status:422,detail:"同一委托的标的与方向必须一致。")
        }
        let old = prior.first?["gross"]?.intValue ?? 0, paid = prior.first?["paid"]?.intValue ?? 0
        guard (0...9_000_000_000_000_000-amount).contains(old), (0...9_000_000_000_000_000).contains(paid),
              let bps = rules[side+"_bps"]?.doubleValue, (0...10000).contains(bps),
              let minimum = rules["minimum"]?.intValue, (0...100_000_000).contains(minimum),
              let transferRule = rules["transfer"]?.intValue, (0...1_000_000).contains(transferRule) else { throw Self.invalid }
        let total = old+amount, domestic = currency == "CNY"
        let base: Int
        if domestic, side == "buy", bps == 0, rules["scheduled"] == .number(1) {
            base = total <= 1_000_000 ? 500 : try PortfolioSimulation.integer(Decimal(total)*245/1_000_000)
        } else {
            base = try PortfolioSimulation.integer(Decimal(total)*PortfolioSimulation.decimal(bps)/10000)
        }
        let due = max(base,minimum), commission = due-paid, topup = max(0,due-max(base,paid))
        let tax = domestic && side == "sell" && !Self.isETF(symbol) ? try PortfolioSimulation.integer(Decimal(amount)/2000) : 0
        let transfer = domestic ? transferRule : 0, fee = commission+tax+transfer
        let pos = try db.rows("SELECT quantity,basis FROM ledger_positions WHERE account=? AND symbol=?",[account,symbol]).first
        let before = pos?["quantity"]?.intValue ?? 0, basis = pos?["basis"]?.intValue ?? 0
        guard (0...9_000_000_000_000_000-qty).contains(before), (0...9_000_000_000_000_000).contains(basis) else { throw Self.invalid }
        if side == "sell" && qty > before { throw APIError.http(status:422,detail:"可卖数量不足。") }
        let removed = side == "sell" ? try PortfolioSimulation.integer(Decimal(basis)*Decimal(qty)/Decimal(before)) : 0
        let realized = side == "sell" ? amount-fee-removed : 0
        let remaining = side == "sell" ? before-qty : before+qty
        let cost = side == "sell" ? basis-removed : basis+amount+fee
        guard (0...9_000_000_000_000_000).contains(cost), realized.magnitude <= 9_000_000_000_000_000 else { throw Self.invalid }
        let values = [String(qty),price]+[amount,commission,tax,transfer,topup,fee,realized].map(String.init)
        try db.rows("""
            INSERT INTO ledger_fills(account,request,order_id,source,currency,symbol,side,quantity,price,amount,commission,
            stamp,transfer,min_topup,fee,realized,filled_at,note) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """,key+[order,source,currency,symbol,side]+values+[stamp,note])
        if remaining == 0 {
            try db.rows("DELETE FROM ledger_positions WHERE account=? AND symbol=?",[account,symbol])
        } else {
            try db.rows("""
                INSERT INTO ledger_positions VALUES(?,?,?,?,?) ON CONFLICT(account,symbol)
                DO UPDATE SET quantity=excluded.quantity,basis=excluded.basis
                """,[account,symbol,currency,String(remaining),String(cost)])
        }
    }
}

extension NativeLedger {
    private func correctTime(_ input: JSONValue?) throws {
        guard let request = input?["request_id"]?.stringValue,
              let source = input?["source"]?.stringValue?.trimmingCharacters(in:.whitespacesAndNewlines), (1...160).contains(source.count),
              let time = input?["occurred_at"]?.stringValue, try StatementFile.occurrence(.text(time)) != nil else { throw Self.invalid }
        let key = [account,request]
        guard try !db.rows("""
            SELECT 1 FROM ledger_fills WHERE account=?1 AND request=?2
            UNION ALL SELECT 1 FROM ledger_cash WHERE account=?1 AND request=?2
            """,key).isEmpty else { throw NativeDecision.missing }
        let original = try db.rows("SELECT * FROM ledger_occurrences WHERE account=? AND request=?",key).first
        if original?["occurred_at"] == .text(time), original?["source"] == .text(source) { return }
        guard input?["expected"] == (original?["recorded_at"] ?? .null) else { throw NativeDecision.conflict }
        try db.rows("""
            INSERT INTO ledger_occurrences(account,request,occurred_at,source,recorded_at) VALUES(?,?,?,?,?)
            ON CONFLICT(account,request) DO UPDATE SET occurred_at=excluded.occurred_at,source=excluded.source,recorded_at=excluded.recorded_at,
            history=json_insert(history,'$[#]',json_object('occurred_at',occurred_at,'source',source,'recorded_at',recorded_at))
            """,key + [time,source,Date().ISO8601Format(.init(includingFractionalSeconds:true))])
    }

    func snapshot(_ merged:String?) throws -> Row {
        let filter = merged == nil ? "account=?" : "account IN (SELECT id FROM brokerage_accounts WHERE user=?) AND currency=?"
        let args = merged.map { [user,$0] } ?? [account]
        let fills = try db.rows("""
            SELECT id,request,order_id,ledger_fills.source,currency,symbol,side,quantity,CAST(price AS TEXT) AS price,amount,
                   commission,stamp,transfer,min_topup,fee,realized,filled_at,note,
                   o.occurred_at,o.source AS time_source,o.recorded_at,o.history AS time_history
            FROM ledger_fills LEFT JOIN ledger_occurrences o USING(account,request)
            WHERE \(filter) ORDER BY filled_at,id
            """,args)
        let flows = try db.rows("""
            SELECT id,request,kind,currency,delta,balance,created_at,ledger_cash.source,
                   o.occurred_at,o.source AS time_source,o.recorded_at,o.history AS time_history
            FROM ledger_cash LEFT JOIN ledger_occurrences o USING(account,request)
            WHERE \(filter) ORDER BY created_at,id
            """,args)
        var output:Row = ["fills":.array(fills.map(JSONValue.object)),"cash_flows":.array(flows.map(JSONValue.object))]
        func sum(_ rows:[Row],_ key:String) throws -> Int {
            try rows.reduce(0) { total,row in
                guard let n = row[key]?.intValue, n.magnitude <= 9_000_000_000_000_000,
                      (total+n).magnitude <= 9_000_000_000_000_000 else { throw APIError.invalidResponse }
                return total+n
            }
        }
        var positions = Row(), totals = Row()
        if merged == nil {
            for row in try db.rows("SELECT symbol,currency,quantity,basis FROM ledger_positions WHERE account=?",[account]) {
                guard let id = row["symbol"]?.stringValue else { throw APIError.invalidResponse }
                positions[id] = .object(row)
            }
        }
        let currencies = merged.map { Set([$0]) } ?? Set((fills+flows).compactMap { $0["currency"]?.stringValue })
        for currency in currencies {
            let trades = fills.filter { $0["currency"] == .text(currency) }
            let buys = trades.filter { $0["side"] == .text("buy") }, sells = trades.filter { $0["side"] == .text("sell") }
            let fees = try sum(trades,"fee"), realized = try sum(trades,"realized")
            let b = try sum(buys,"amount"), s = try sum(sells,"amount")
            let balance = try sum(flows.filter { $0["currency"] == .text(currency) },"delta") + s - b - fees
            guard balance.magnitude <= 9_000_000_000_000_000 else { throw APIError.invalidResponse }
            if merged != nil {
                func bps(_ fee:Int,_ gross:Int) -> JSONValue { gross > 0 ? NativeBrief.rounded(Double(fee)/Double(gross)*10000) : .number(0) }
                output["currency"] = .text(currency)
                output["total_cash"] = .number(Double(balance))
                output["realized_pnl"] = .number(Double(realized))
                output["fee_total"] = .number(Double(fees))
                output["effective_buy_bps"] = try bps(sum(buys,"fee"),b)
                output["effective_sell_bps"] = try bps(sum(sells,"fee"),s)
                output["round_trip_bps"] = bps(fees,b+s)
                return output
            }
            var pnl = 0, complete = true
            for (symbol,row) in positions where row["currency"] == .text(currency) {
                guard let q = quotes[symbol], !q.stale, q.currency == currency, let price = q.price, price > 0,
                      let count = row["quantity"]?.intValue, let basis = row["basis"]?.intValue,
                      basis.magnitude <= 9_000_000_000_000_000 else { complete = false; break }
                pnl += try PortfolioSimulation.integer(PortfolioSimulation.decimal(price)*Decimal(count)*100) - basis
                guard pnl.magnitude <= 9_000_000_000_000_000 else { throw APIError.invalidResponse }
            }
            totals[currency] = .object(["cash":.number(Double(balance)),"fees":.number(Double(fees)),
                                        "realized":.number(Double(realized)),"unrealized_pnl":complete ? .number(Double(pnl)) : .null])
        }
        output["account"] = .text(account)
        output["positions"] = .object(positions)
        output["totals"] = .object(totals)
        return output
    }
}
