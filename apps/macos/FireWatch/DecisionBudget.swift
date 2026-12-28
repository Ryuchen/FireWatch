import Foundation

struct DecisionBudget: Codable, Equatable, Sendable {
    struct Holding: Codable, Equatable, Sendable {
        let symbol, sector, price, source: String
        let stamp: String?
        let before, after: Int
        let priorValue, nextValue: Int?
    }

    struct Risk: Codable, Equatable, Sendable {
        let weightPct, shockPct: Double
        let sectorPct: Double?
    }

    let currency: String
    let cash, remaining, amount, fee: Int?
    let holdings: [Holding]
    let prior, next: Risk?
    let warnings: [String]
    let notes: [String]?
    var summary: String {
        func money(_ n: Int?) -> String { n.map { Money.format($0,currency:currency) } ?? "—" }
        func pct(_ n: Double?) -> String { n.map { String(format:"%.2f%%",$0) } ?? "—" }
        var lines = ["\(currency) 模拟现金　\(money(cash)) → \(money(remaining)) · 计划额 \(money(amount)) · 预估费用 \(money(fee))",
                     "单标的　\(pct(prior?.weightPct)) → \(pct(next?.weightPct)) · 同行业　\(pct(prior?.sectorPct)) → \(pct(next?.sectorPct))",
                     "该标的下跌 10% 时组合影响　\(pct(prior?.shockPct)) → \(pct(next?.shockPct))"]
        lines += notes ?? []
        return lines.joined(separator:"\n")
    }
}

extension NativeDecision {
    func preview(_ plan: DecisionPlan) throws -> DecisionBudget {
        guard plan.action.needsBudget, let size = plan.quantity, let limit = plan.budgetCents else {
            throw APIError.http(status:422, detail:"请先填写计划数量和资金预算。")
        }
        let symbol = plan.symbol, currency = plan.currency
        let key = scope + [currency]
        let cash = try db.rows("SELECT cash FROM paper_wallets WHERE client=? AND account=? AND currency=?",key).first?["cash"]?.intValue
        var positions = [String:Int]()
        for row in try db.rows("SELECT symbol,quantity FROM paper_positions WHERE client=? AND account=? AND currency=?",key) {
            guard let id = row["symbol"]?.stringValue, let qty = row["quantity"]?.intValue else { throw APIError.invalidResponse }
            positions[id] = qty
        }
        let watch: [JSONValue]
        if scope[0].hasPrefix("user:") {
            watch = try db.rows("SELECT symbol,sector FROM brokerage_watch WHERE account=?",[scope[1]]).map(JSONValue.object)
        } else {
            watch = try db.document("watchlist",account:scope[1],owner:"guest:" + scope[0].lowercased(),method:"GET",body:nil)["value"]?.arrayValue ?? []
        }
        var sectors = [String:String]()
        for row in watch {
            if let id = row["symbol"]?.stringValue, let sector = row["sector"]?.stringValue { sectors[id] = sector }
        }
        var warnings = [String]()
        var notes = [String]()
        let held = positions[symbol, default:0]
        let signed = plan.action.side == "buy" ? size : plan.action.side == "sell" ? -size : 0
        if cash == nil { notes.append("未设置该币种的模拟资金") }
        if held + signed < 0 { warnings.append("可卖数量不足") }
        if plan.action == .exit && held != size { warnings.append("退出数量与现有持仓不符") }
        if plan.action == .hold && held != size { warnings.append("持有数量与现有持仓不符") }
        var holdings = [DecisionBudget.Holding]()
        var missing = [String]()
        for id in Set(positions.keys).union([symbol]).sorted() {
            let count = positions[id,default:0]
            let target = count + (id == symbol ? signed : 0)
            let price, source: String
            var stamp: String?
            if id == symbol, !plan.referencePrice.isEmpty {
                price = plan.referencePrice
                source = "用户计划价 · 情景假设"
            } else if let q = quotes[id], q.symbol == id, q.currency == currency, !q.stale, !q.source.isEmpty,
                      let time = try? ResearchDataset.time(.text(q.asOf)), (0...60).contains(now.timeIntervalSince(time)),
                      let n = q.price, n.isFinite, n > 0 {
                price = String(n)
                stamp = q.asOf
                source = q.source + " · 不复权 · " + (NativePaper.zones[currency] ?? "")
            } else {
                price = ""
                source = "缺少 60 秒内同币种行情"
            }
            func value(_ shares: Int) -> Int? {
                shares == 0 ? 0 : Money.fillCents(price:price,quantity:shares,maximum:9_000_000_000_000_000)
            }
            let before = value(count), after = value(target)
            if before == nil || after == nil { missing.append(id) }
            holdings.append(.init(symbol:id,sector:sectors[id] ?? "",price:price,source:source,stamp:stamp,
                                  before:count,after:target,priorValue:before,nextValue:after))
        }
        if !missing.isEmpty { notes.append("估值未覆盖 " + missing.joined(separator:"、")) }
        if holdings.contains(where: { $0.sector.isEmpty }) { notes.append("部分行业分类缺失，行业占比不可核验") }
        let price = holdings.first { $0.symbol == symbol }?.price ?? ""
        let amount = Money.fillCents(price:price,quantity:size)
        var fee: Int?, remaining: Int?
        if plan.action == .hold { remaining = cash; fee = 0 }
        else if let amount, let side = plan.action.side {
            let paper = NativePaper(db:db,owner:scope[0],account:scope[1])
            let cost = try paper.tradeFee(amount,side:side,fallback:0)
            fee = cost
            if !scope[0].hasPrefix("user:") { notes.append("访客按零费用预估，成交时以实际录入为准") }
            if let cash { remaining = cash + (side == "buy" ? -amount : amount) - cost }
            if let remaining, remaining < 0 { warnings.append("模拟现金不足") }
            if cost > amount { warnings.append("预估费用超过成交额") }
        }
        if let amount, amount + (plan.action.side == "buy" ? fee ?? 0 : 0) > limit { warnings.append("超过本次资金预算") }
        func risk(_ money: Int?, _ field: KeyPath<DecisionBudget.Holding,Int?>) throws -> DecisionBudget.Risk? {
            guard let money, money >= 0, holdings.allSatisfy({ $0[keyPath:field] != nil }) else { return nil }
            let total = holdings.reduce(Decimal(money)) { $0 + Decimal($1[keyPath:field] ?? 0) }
            guard total > 0 else { return nil }
            func weight(_ row: DecisionBudget.Holding) -> Double {
                NSDecimalNumber(decimal:Decimal(row[keyPath:field] ?? 0)/total).doubleValue
            }
            let weights = Dictionary(uniqueKeysWithValues:holdings.map { ($0.symbol,weight($0)) })
            let scenario = JSONValue.object(["name":.text("标的回撤 10%"),"shocks":.object([symbol:.number(-0.1)])])
            let result = try AllocationModel.stress(weights,.array([scenario]))
            guard let shock = result.arrayValue?.first?["portfolio_return"]?.doubleValue else { throw APIError.invalidResponse }
            let same = holdings.filter { $0.sector == sectors[symbol] }.map(weight).reduce(0,+)
            return .init(weightPct:100 * weights[symbol,default:0],shockPct:100 * shock,
                         sectorPct:holdings.contains { $0.sector.isEmpty } ? nil : 100 * same)
        }
        let prior = try risk(cash,\.priorValue), next = try risk(remaining,\.nextValue)
        if let maximum = plan.weightLimit, let next, next.weightPct > Double(maximum) { warnings.append("计划后超过仓位上限") }
        return DecisionBudget(currency:currency,cash:cash,remaining:remaining,amount:amount,fee:fee,
                              holdings:holdings,prior:prior,next:next,warnings:warnings,notes:notes)
    }
}
