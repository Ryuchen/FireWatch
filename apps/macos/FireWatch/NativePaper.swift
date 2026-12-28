import Foundation

/// Only in-memory provider quotes can validate a reference price. Persisted snapshots are display-only.
struct NativePaper {
    let db: WorkspaceDatabase
    let owner: String
    let account: String
    private var scope: [String] { [owner, account] }
    static let zones = ["CNY": "Asia/Shanghai", "USD": "America/New_York", "HKD": "Asia/Hong_Kong",
                                "JPY": "Asia/Tokyo", "KRW": "Asia/Seoul", "SGD": "Asia/Singapore"]

    enum Action {
        case account, chain, wallet, journal(URLComponents), fund, walletTransfer, transfer, fill(Quote?)

        init?(path: String, method: String) {
            guard path.hasPrefix("/api/paper") else { return nil }
            switch (method, path) {
            case ("GET", "/api/paper"): self = .account
            case ("GET", "/api/paper/chain"): self = .chain
            case ("GET", "/api/paper/wallet"): self = .wallet
            case ("POST", "/api/paper/fund"): self = .fund
            case ("POST", "/api/paper/wallet"): self = .walletTransfer
            case ("POST", "/api/paper/transfers"): self = .transfer
            case ("POST", "/api/paper/fills"): self = .fill(nil)
            default:
                guard method == "GET", let url = URLComponents(string: path),
                      ["/api/paper/fills", "/api/paper/closures", "/api/paper/transfers", "/api/paper/wallet"].contains(url.path)
                      || url.path.hasPrefix("/api/paper/fills/") else { return nil }
                self = .journal(url)
            }
        }
    }

    func execute(_ action: Action, body: JSONValue?) throws -> JSONValue {
        switch action {
        case .account: return try snapshot()
        case .chain:
            var broker = JSONValue.null
            if owner.hasPrefix("user:") {
                let rows = try db.rows("""
                    SELECT id,name,broker,buy_bps,sell_bps,minimum FROM brokerage_accounts WHERE user=? AND id=?
                    """, [String(owner.dropFirst(5)), account])
                guard let row = rows.first else { throw NativeWorkspace.missing }
                broker = .object(row)
            }
            return try .object(["bound": .bool(broker != .null), "broker": broker, "wallet": wallet(), "account": snapshot()])
        case .wallet: return try wallet()
        case .journal(let url): return try journal(url)
        case .fund, .transfer, .walletTransfer, .fill:
            guard let body else { throw invalid("缺少模拟交易数据") }
            if case .fill(let quote) = action {
                try fill(body, quote: quote)
                return try snapshot()
            }
            guard let currency = body["currency"]?.stringValue, Self.zones[currency] != nil else {
                throw invalid("请选择支持的模拟资金币种")
            }
            if case .fund = action {
                let initial = try cents(body["initial"])
                try db.rows("INSERT OR IGNORE INTO paper_wallets(client,account,currency,initial,cash) VALUES(?,?,?,?,?)",
                            scope + [currency, String(initial), String(initial)])
                let stored = try db.rows("SELECT initial FROM paper_wallets WHERE client=? AND account=? AND currency=?", scope + [currency])
                guard stored.first?["initial"] == .number(Double(initial)) else { throw conflict("该币种的模拟资金已初始化") }
            } else if case .walletTransfer = action {
                try changeWallet(body, currency: currency)
                return try wallet()
            } else {
                try transfer(body, currency: currency)
            }
            return try snapshot()
        }
    }

    private func page(_ rows: [[String: JSONValue]], key: String) -> [String: JSONValue] {
        let next = rows.count > 30 ? rows[29]["id"] : nil
        return [key: .array(rows.prefix(30).map(JSONValue.object)), "next": next ?? .null]
    }

    private static let columns = "id,currency,symbol,side,quantity,price,fee,amount,realized,filled_at,note,anchor,quote_as_of"
    private static let tickerOrder = """
        CASE WHEN substr(symbol,1,2) IN ('sh','sz','bj') AND substr(symbol,3) GLOB '[0-9][0-9][0-9][0-9][0-9][0-9]'
        THEN substr(symbol,3) || '.' || upper(substr(symbol,1,2)) ELSE symbol END COLLATE NOCASE
        """

    private func journal(_ url: URLComponents) throws -> JSONValue {
        func param(_ key: String) -> String? { url.queryItems?.last { $0.name == key }?.value }
        func number(_ key: String) throws -> Int? {
            guard let text = param(key) else { return nil }
            guard let value = Int(text), value >= 0 else { throw invalid("请检查流水范围和分页参数") }
            return value
        }
        let before = try number("before")
        if url.path == "/api/paper/wallet" { return try wallet(before: before) }
        if url.path.hasPrefix("/api/paper/fills/") {
            guard let id = Int(url.path.dropFirst("/api/paper/fills/".count)), id > 0,
                  let fill = try db.rows("SELECT \(Self.columns) FROM paper_fills WHERE client=? AND account=? AND id=?",
                                         scope + [String(id)]).first else { throw NativeWorkspace.missing }
            return .object(fill)
        }
        let transfer = url.path == "/api/paper/transfers"
        let closures = url.path == "/api/paper/closures"
        let table = transfer ? "paper_transfers" : "paper_fills"
        let key = transfer ? "items" : closures ? "closures" : "fills"
        let id = closures ? "last_id" : "id"
        let order: [String: String], source: String
        var args = scope
        if let currency = param("currency") {
            guard Self.zones[currency] != nil else { throw invalid("请选择有效的币种") }
            args.append(currency)
        } else if transfer || closures { throw invalid("请选择币种") }
        var symbolFilter = ""
        if !transfer, let raw = param("symbol"), !raw.isEmpty {
            symbolFilter = " AND symbol=?"
            args.append(try MarketSymbol.normalize(raw))
        }
        if transfer {
            order = ["time": "julianday(created_at)", "delta": "delta", "balance": "balance",
                     "kind": "CASE WHEN kind='income' AND delta>0 THEN '股息／利息' WHEN kind='income' THEN '红利税' WHEN delta>0 THEN '转入' ELSE '转出' END"]
            source = """
                SELECT id,delta,balance,created_at,
                CASE WHEN request LIKE 'broker-import:%:income:%' THEN 'income' ELSE 'transfer' END AS kind,
                CASE WHEN request LIKE 'broker-import:gw:%' THEN '长城证券'
                     WHEN request LIKE 'broker-import:citic:%' THEN '中信建投' END AS broker
                FROM paper_transfers WHERE client=? AND account=? AND currency=?
                """
        } else if closures {
            order = ["symbol": Self.tickerOrder, "opened": "julianday(opened_at)", "closed": "julianday(closed_at)",
                     "quantity": "quantity", "cost": "cost", "proceeds": "proceeds", "fees": "fees", "profit": "profit"]
            source = """
                WITH balances AS (
                    SELECT *, sum(CASE side WHEN 'buy' THEN quantity ELSE -quantity END)
                        OVER (PARTITION BY symbol ORDER BY id ROWS UNBOUNDED PRECEDING) AS remaining
                    FROM paper_fills WHERE client=? AND account=? AND currency=? \(symbolFilter)
                ), cycles AS (
                    SELECT *, sum(CASE WHEN side='buy' AND remaining=quantity THEN 1 ELSE 0 END)
                        OVER (PARTITION BY symbol ORDER BY id ROWS UNBOUNDED PRECEDING) AS cycle
                    FROM balances
                )
                SELECT symbol, currency, min(id) AS first_id, max(id) AS last_id,
                    min(filled_at) AS opened_at,
                    max(CASE WHEN remaining=0 THEN filled_at END) AS closed_at,
                    sum(CASE WHEN side='buy' THEN quantity ELSE 0 END) AS quantity,
                    sum(CASE WHEN side='buy' THEN amount+fee ELSE 0 END) AS cost,
                    sum(CASE WHEN side='sell' THEN amount-fee ELSE 0 END) AS proceeds,
                    sum(fee) AS fees, sum(realized) AS profit
                FROM cycles GROUP BY symbol, currency, cycle
                HAVING min(remaining)=0
                """
        } else {
            order = ["time": "julianday(filled_at)", "symbol": Self.tickerOrder, "side": "side", "quantity": "quantity",
                     "price": "CAST(price AS REAL)", "amount": "amount", "fee": "fee", "realized": "realized"]
            var sql = "SELECT \(Self.columns) FROM paper_fills WHERE client=? AND account=?"
            if param("currency") != nil { sql += " AND currency=?" }
            sql += symbolFilter
            if let side = param("side") {
                guard ["buy", "sell"].contains(side) else { throw invalid("请选择有效的成交方向") }
                sql += " AND side=?"
                args.append(side)
            }
            if let first = try number("first") { sql += " AND id>=?"; args.append(String(first)) }
            if let last = try number("last") { sql += " AND id<=?"; args.append(String(last)) }
            source = sql
        }
        let offset = try number("offset") ?? 0
        var through = try number("through")
        var sql = "SELECT * FROM (\(source))"
        if param("order") != nil || param("direction") != nil || through != nil || offset != 0 {
            guard let column = order[param("order") ?? ""], let direction = param("direction"),
                  ["asc", "desc"].contains(direction), before == nil, offset == 0 || through != nil else {
                throw invalid("请选择有效的排序和分页参数")
            }
            // Keep later pages on the same immutable set even when new fills arrive.
            if through == nil {
                through = try db.rows("SELECT coalesce(max(id),0) AS n FROM \(table) WHERE client=? AND account=?", scope).first?["n"]?.intValue
            }
            guard let through else { throw APIError.invalidResponse }
            sql += " WHERE \(id)<=? ORDER BY \(column) \(direction) NULLS LAST, \(id) DESC LIMIT 31 OFFSET ?"
            args += [String(through), String(offset)]
        } else {
            if let before { sql += " WHERE \(id)<?"; args.append(String(before)) }
            sql += " ORDER BY \(id) DESC LIMIT 31"
        }
        let rows = try db.rows(sql, args)
        let next: JSONValue = rows.count <= 30 ? .null : through == nil ? rows[29][id] ?? .null : .number(Double(offset) + 30)
        return .object([key: .array(rows.prefix(30).map(JSONValue.object)), "next": next,
                        "through": through.map { .number(Double($0)) } ?? .null])
    }

    private func wallet(before: Int? = nil) throws -> JSONValue {
        let wallets = try db.rows("SELECT currency,balance,contributed FROM cash_wallets WHERE client=? ORDER BY currency", [owner])
        let entries = try db.rows("""
            SELECT id,currency,route,delta,balance,created_at FROM wallet_transfers WHERE client=? AND id<? ORDER BY id DESC LIMIT 31
            """, [owner, String(before ?? Int.max)])
        var result = page(entries, key: "items")
        result["wallets"] = .array(wallets.map(JSONValue.object))
        return .object(result)
    }

    private func snapshot() throws -> JSONValue {
        let wallets = try db.rows("""
            SELECT currency,initial,cash,realized,initial+coalesce((SELECT sum(delta) FROM paper_transfers t
            WHERE t.client=w.client AND t.account=w.account AND t.currency=w.currency
            AND t.request NOT LIKE 'broker-import:%:income:%'),0) AS net_contributions
            FROM paper_wallets w WHERE client=? AND account=?
            """, scope)
        let positions = try db.rows("""
            SELECT symbol,currency,quantity,basis FROM paper_positions WHERE client=? AND account=? ORDER BY currency,symbol
            """, scope)
        let fills = try db.rows("""
            SELECT \(Self.columns)
            FROM paper_fills WHERE client=? AND account=? ORDER BY id DESC LIMIT 31
            """, scope)
        var daily = [String: JSONValue]()
        let now = Date()
        for row in wallets {
            guard let currency = row["currency"]?.stringValue, let name = Self.zones[currency],
                  let zone = TimeZone(identifier: name) else { throw APIError.invalidResponse }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            guard let day = calendar.dateInterval(of: .day, for: now) else { throw APIError.invalidResponse }
            let date = day.start.ISO8601Format(Date.ISO8601FormatStyle(timeZone: zone).year().month().day())
            let args = scope + [currency, date, day.start.ISO8601Format(), day.end.ISO8601Format()]
            let trades = try db.rows("""
                SELECT symbol,sum(CASE side WHEN 'buy' THEN quantity ELSE -quantity END) AS shares,
                sum(CASE side WHEN 'buy' THEN -amount-fee ELSE amount-fee END) AS cash
                FROM paper_fills WHERE client=? AND account=? AND currency=?
                AND (filled_at=? OR (length(filled_at)>10 AND julianday(filled_at)>=julianday(?) AND julianday(filled_at)<julianday(?)))
                GROUP BY symbol ORDER BY symbol
                """, args)
            let income = try db.rows("""
                SELECT coalesce(sum(delta),0) AS income FROM paper_transfers WHERE client=? AND account=? AND currency=?
                AND request LIKE 'broker-import:%:income:%' AND (created_at=? OR
                (length(created_at)>10 AND julianday(created_at)>=julianday(?) AND julianday(created_at)<julianday(?)))
                """, args)
            daily[currency] = .object(["day": .text(date), "trades": .array(trades.map(JSONValue.object)),
                                       "income": income.first?["income"] ?? .number(0)])
        }
        var result = page(fills, key: "fills")
        result["wallets"] = .array(wallets.map(JSONValue.object))
        result["positions"] = .array(positions.map(JSONValue.object))
        result["daily"] = .object(daily)
        return .object(result)
    }

    private func invalid(_ detail: String) -> APIError { .http(status: 422, detail: detail) }
    private func conflict(_ detail: String) -> APIError { .http(status: 409, detail: detail) }
    private var stamp: String { Date().ISO8601Format(.init(includingFractionalSeconds: true)) }

    private func cents(_ raw: JSONValue?, allowZero: Bool = false) throws -> Int {
        guard let text = raw?.stringValue, let value = Money.cents(from: text), allowZero || value > 0 else {
            throw invalid("请输入有效金额，最多两位小数")
        }
        return value
    }

    private func requestID(_ body: JSONValue) throws -> String {
        guard let value = body["request_id"]?.stringValue, value.wholeMatch(of: NativeWorkspace.uuidV4) != nil else {
            throw invalid("无效的模拟交易流水标识")
        }
        return value
    }

    private func changeWallet(_ body: JSONValue, currency: String) throws {
        let key = try requestID(body)
        guard let direction = body["direction"]?.stringValue, ["topup", "withdraw"].contains(direction) else {
            throw invalid("请选择钱包方向")
        }
        let amount = try cents(body["amount"])
        let delta = direction == "topup" ? amount : -amount
        if let prior = try db.rows("SELECT client,currency,delta,route FROM wallet_transfers WHERE request=?", [key]).first {
            guard prior["client"] == .text(owner), prior["currency"] == .text(currency),
                  prior["delta"] == .number(Double(delta)), prior["route"] == .text(direction) else {
                throw conflict("此流水号已用于其他操作")
            }
            return
        }
        try db.rows("INSERT OR IGNORE INTO cash_wallets(client,currency,balance) VALUES(?,?,0)", [owner, currency])
        try moveWallet(currency, delta, key, direction, contribution: max(0, delta))
    }

    private func moveWallet(_ currency: String, _ delta: Int, _ key: String, _ route: String, contribution: Int = 0) throws {
        try db.rows("""
            UPDATE cash_wallets SET balance=balance+?1, contributed=contributed+?2
            WHERE client=?3 AND currency=?4 AND balance+?1 BETWEEN 0 AND 9000000000000000
            """, [String(delta), String(contribution), owner, currency])
        guard db.changes == 1 else { throw conflict("钱包余额不足或超出上限") }
        try db.rows("""
            INSERT INTO wallet_transfers(client,currency,request,route,delta,balance,created_at)
            SELECT client,currency,?,?,?,balance,? FROM cash_wallets WHERE client=? AND currency=?
            """, [key, route, String(delta), stamp, owner, currency])
    }

    private func transfer(_ body: JSONValue, currency: String) throws {
        let key = try requestID(body)
        guard let direction = body["direction"]?.stringValue, ["deposit", "withdraw"].contains(direction),
              let route = (body["route"] ?? .text("external")).stringValue, ["wallet", "external"].contains(route) else {
            throw invalid("请选择资金方向及来源")
        }
        let amount = try cents(body["amount"])
        let delta = direction == "deposit" ? amount : -amount
        let linked = try db.rows("SELECT client,route FROM wallet_transfers WHERE request=?", [key]).first
        if let prior = try db.rows("SELECT currency,delta FROM paper_transfers WHERE client=? AND account=? AND request=?", scope + [key]).first {
            guard prior["currency"] == .text(currency), prior["delta"] == .number(Double(delta)),
                  (route == "wallet") == (linked != nil) else { throw conflict("此流水号已用于其他操作") }
            return
        }
        if route == "wallet", linked != nil { throw conflict("此流水号已用于其他操作") }
        try db.rows("INSERT OR IGNORE INTO paper_wallets(client,account,currency,initial,cash) VALUES(?,?,?,0,0)", scope + [currency])
        if route == "wallet" { try moveWallet(currency, -delta, key, delta > 0 ? "to_account" : "from_account") }
        try db.rows("""
            UPDATE paper_wallets SET cash=cash+?1 WHERE client=?2 AND account=?3 AND currency=?4
            AND cash+?1 BETWEEN 0 AND 9000000000000000
            """, [String(delta)] + scope + [currency])
        guard db.changes == 1 else { throw conflict("可用现金不足或余额超出上限") }
        try db.rows("""
            INSERT INTO paper_transfers(client,account,currency,request,delta,balance,created_at)
            SELECT client,account,currency,?,?,cash,? FROM paper_wallets WHERE client=? AND account=? AND currency=?
            """, [key, String(delta), stamp] + scope + [currency])
    }

    private func rounded(_ amount: Decimal) -> Int {
        var value = amount, result = Decimal()
        NSDecimalRound(&result, &value, 0, .plain)
        return NSDecimalNumber(decimal: result).intValue
    }

    func tradeFee(_ amount: Int, side: String, fallback: Int) throws -> Int {
        var fee = fallback
        if owner.hasPrefix("user:") {
            let rules = try db.rows("SELECT buy_bps,sell_bps,minimum FROM brokerage_accounts WHERE user=? AND id=?",
                                    [String(owner.dropFirst(5)), account])
            guard let rule = rules.first, let value = rule[side + "_bps"]?.doubleValue, (0...10000).contains(value),
                  let rate = Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")),
                  let minimum = rule["minimum"]?.intValue else { throw APIError.invalidResponse }
            fee = max(minimum, rounded(Decimal(amount) * rate / 10000))
        }
        return fee
    }

    func fill(_ body: JSONValue, quote: Quote?, opening: Bool = false, book: Bool = false) throws {
        let key = try requestID(body)
        let ref = try body["decision"].map { try $0.decoded(DecisionRef.self) }
        let symbol = try MarketSymbol.normalize(body["symbol"]?.stringValue ?? "")
        let currency = try MarketSymbol.tradingCurrency(symbol)
        guard let side = body["side"]?.stringValue, ["buy", "sell"].contains(side),
              let count = body["quantity"]?.doubleValue, let quantity = Int(exactly: count),
              let text = body["price"]?.stringValue, let amount = Money.fillCents(price: text, quantity: quantity),
              let price = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
              let note = (body["note"] ?? .text("")).stringValue, note.unicodeScalars.count <= 500,
              let anchor = (body["anchor"] ?? .text("")).stringValue, anchor.unicodeScalars.count <= 140 else {
            throw invalid("请检查模拟成交方向、数量、价格和备注")
        }
        let normalized = NSDecimalNumber(decimal: price).stringValue
        let memo = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let guestFee = owner.hasPrefix("user:") ? 0 : try cents(body["fee"] ?? .text("0"), allowZero: true)
        if let prior = try db.rows("""
            SELECT id,symbol,side,quantity,price,fee,note,anchor,quote_as_of FROM paper_fills WHERE client=? AND account=? AND request=?
            """, scope + [key]).first {
            guard let fillID = prior["id"]?.intValue else { throw APIError.invalidResponse }
            let original = try db.rows("""
                SELECT id,revision FROM decision_links WHERE client=? AND account=? AND kind='paper' AND target=? AND origin='fill'
                """,scope + [String(fillID)]).first
            guard original?["id"]?.stringValue == ref?.id, original?["revision"]?.intValue == ref?.revision,
                  !opening, prior["quote_as_of"] == (body["quote_as_of"] ?? .null), prior["symbol"] == .text(symbol), prior["side"] == .text(side), prior["quantity"] == .number(count),
                  prior["price"] == .text(normalized), prior["note"] == .text(memo), prior["anchor"] == .text(anchor),
                  owner.hasPrefix("user:") || prior["fee"] == .number(Double(guestFee)) else {
                throw conflict("此流水号已用于其他成交")
            }
            return
        }
        if let source = body["quote_as_of"], source != .null {
            guard let quote, quote.symbol == symbol, quote.currency == currency, .text(quote.asOf) == source,
                  let reference = opening ? (book ? (side == "buy" ? quote.bestAsk : quote.bestBid)?.price : quote.open) : quote.price,
                  Decimal(string: String(reference), locale: Locale(identifier: "en_US_POSIX")) == price else {
                throw conflict("参考快照已更新或已离线，请重新带入快照或录入模拟价格")
            }
        }
        let fee = try tradeFee(amount, side: side, fallback: guestFee)
        guard (0...amount).contains(fee) else { throw invalid("费用不得超过成交金额") }
        let wallet = try db.rows("SELECT cash FROM paper_wallets WHERE client=? AND account=? AND currency=?", scope + [currency])
        guard let cash = wallet.first?["cash"]?.intValue else { throw conflict("请先设置 \(currency) 模拟资金") }
        let previous = try db.rows("SELECT quantity,basis FROM paper_positions WHERE client=? AND account=? AND symbol=?", scope + [symbol]).first
        let held = previous?["quantity"]?.intValue ?? 0, basis = previous?["basis"]?.intValue ?? 0
        let next: Int, cost: Int, delta: Int
        var realized: Int?
        if side == "buy" {
            delta = -(amount + fee)
            guard cash >= -delta else { throw conflict("可用模拟资金不足") }
            next = held + quantity
            cost = basis - delta
        } else {
            guard held >= quantity else { throw conflict("可卖数量不足") }
            delta = amount - fee
            let removed = rounded(Decimal(basis) * Decimal(quantity) / Decimal(held))
            next = held - quantity
            cost = basis - removed
            realized = delta - removed
        }
        guard next <= 9_000_000_000_000_000, cost <= 9_000_000_000_000_000,
              cash + delta <= 9_000_000_000_000_000 else { throw conflict("模拟账户余额超出上限") }
        if next > 0 {
            try db.rows("""
                INSERT INTO paper_positions(client,account,currency,symbol,quantity,basis) VALUES(?,?,?,?,?,?)
                ON CONFLICT(client,account,symbol) DO UPDATE SET quantity=excluded.quantity,basis=excluded.basis
                """, scope + [currency, symbol, String(next), String(cost)])
        } else {
            try db.rows("DELETE FROM paper_positions WHERE client=? AND account=? AND symbol=?", scope + [symbol])
        }
        try db.rows("UPDATE paper_wallets SET cash=cash+?,realized=realized+? WHERE client=? AND account=? AND currency=?",
                    [String(delta), String(realized ?? 0)] + scope + [currency])
        let fields = [currency, symbol, side, String(quantity), normalized, String(fee), String(amount),
                      realized.map(String.init) ?? "", stamp, memo, anchor, body["quote_as_of"]?.stringValue ?? ""]
        let inserted = try db.rows("""
            INSERT INTO paper_fills(request,client,account,currency,symbol,side,quantity,price,fee,amount,realized,filled_at,note,anchor,quote_as_of)
            VALUES(?,?,?,?,?,?,?,?,?,?,NULLIF(?,''),?,?,?,NULLIF(?,'')) RETURNING id
            """, [key] + scope + fields)
        if let ref {
            guard let id = inserted.first?["id"]?.intValue,
                  try !db.rows("SELECT 1 FROM decisions WHERE client=? AND account=? AND id=? AND revision=? AND archived IS NULL",
                               scope + [ref.id,String(ref.revision)]).isEmpty else { throw NativeDecision.conflict }
            try NativeDecision(db: db,scope: scope).attach(ref,kind: .paper,target: String(id),origin: "fill")
        }
    }
}
