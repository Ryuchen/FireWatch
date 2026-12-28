import Foundation

extension NativeDecision {
    private func fill(_ kind: DecisionLink.Kind, _ key: String) throws -> JSONValue {
        let row: Row?
        if kind == .ledger {
            guard scope[0].hasPrefix("user:") else { throw APIError.unauthorized }
            row = try db.rows("""
                SELECT l.id,l.symbol,l.side,l.currency,l.quantity,l.price,l.amount,l.fee,l.realized,
                       l.filled_at AS recorded,o.occurred_at AS occurred,o.source
                FROM ledger_fills l JOIN brokerage_accounts b ON b.id=l.account
                LEFT JOIN ledger_occurrences o ON o.account=l.account AND o.request=l.request
                WHERE b.user=? AND l.account=? AND l.id=?
                """, [String(scope[0].dropFirst(5)),scope[1],key]).first
        } else {
            row = try db.rows("""
                SELECT id,symbol,side,currency,quantity,price,amount,fee,realized,
                       filled_at AS recorded,filled_at AS occurred,'模拟盘' AS source
                FROM paper_fills WHERE client=? AND account=? AND id=?
                """,scope + [key]).first
        }
        guard let row, row["id"]?.intValue.map(String.init) == key else { throw Self.missing }
        return .object(row)
    }

    func links(_ ref: DecisionRef? = nil) throws -> [Row] {
        let filter = ref == nil ? "" : " AND id=? AND revision=?"
        let args = scope + (ref.map { [$0.id,String($0.revision)] } ?? [])
        var rows = try db.rows("SELECT * FROM decision_links WHERE client=? AND account=?" + filter + " ORDER BY seq DESC", args)
        for index in rows.indices where rows[index]["removed"] == .null {
            guard let key = rows[index]["target"]?.stringValue, let raw = rows[index]["kind"]?.stringValue,
                  let kind = DecisionLink.Kind(rawValue: raw) else { throw APIError.invalidResponse }
            switch kind {
            case .paper, .ledger: rows[index]["fill"] = try fill(kind,key)
            case .order:
                let latest = try order(key)
                rows[index]["strategy"] = latest["strategy"]
                let expired = latest["state"] == .text("pending") && (latest["execution_day"]?.stringValue ?? "") + "T09:45:00+08:00" <= now.ISO8601Format(PortfolioHistory.stampFormat)
                rows[index]["state"] = expired ? .text("expired") : latest["state"]
            case .campaign:
                rows[index]["state"] = try db.rows("SELECT status FROM evolution_campaigns WHERE client=? AND account=? AND id=?",scope+[key]).first?["status"] ?? .text("已移除")
            default: break
            }
        }
        return rows
    }

    func order(_ key: String) throws -> Row {
        let ids = key.components(separatedBy: "/")
        guard ids.count == 2, let row = try db.rows("""
            SELECT e.*,p.execution_day,s.run,s.variant,s.id AS strategy FROM paper_strategy_order_events e
            JOIN paper_strategy_plans p ON p.id=e.plan JOIN paper_strategies s ON s.id=p.strategy
            WHERE s.client=? AND s.account=? AND e.plan=? AND e.order_id=? ORDER BY seq DESC LIMIT 1
            """,scope + ids).first else { throw Self.missing }
        return row
    }

    func attach(_ ref: DecisionRef, kind: DecisionLink.Kind, target: String, origin: String) throws {
        guard (1...200).contains(target.utf8.count) else { throw Self.invalid }
        let plan = try document(ref)
        let args = scope + [ref.id,String(ref.revision)]
        let key = scope + [target]
        let label: String
        switch kind {
        case .paper,.ledger:
            let record = try fill(kind,target)
            guard record["symbol"] == .text(plan.symbol), record["currency"] == .text(plan.currency),
                  let side = plan.action.side, record["side"] == .text(side) else {
                throw APIError.http(status: 422, detail: "成交标的、方向或币种与该版决定不符。")
            }
            label = "\(plan.symbol) · \(plan.action.rawValue) #\(target)"
        case .backtest:
            let snapshot = try PortfolioOperation.snapshot(target).execute(db,scope: scope)
            guard snapshot["history"]?["instruments"]?[plan.symbol] != nil, let result = snapshot["result"],
                  result["input_hash"] == snapshot["hash"] else { throw Self.invalid }
            var fields = [result["label"]?.stringValue ?? "回测",String(target.prefix(8))]
            if let name = result["definition"]?["name"]?.stringValue,let revision = result["definition"]?["revision"]?.intValue {
                fields.append("\(name) V\(revision)")
            }
            for arm in result["variants"]?.arrayValue ?? [] {
                if let version = arm["strategy_version"]?.stringValue { fields.append(String(version.prefix(12))) }
            }
            label = fields.joined(separator:" · ")
        case .brief:
            guard let row = try db.rows("SELECT kind,report,session_day FROM station_reports WHERE client=? AND account=? AND id=?",key).first,
                  row["kind"] != nil, let n = Int(target), String(n) == target else { throw Self.missing }
            let data = try NativeWorkspace.decode(row["report"])
            guard ["observations","conditions","positions"].contains(where: {
                data[$0]?.arrayValue?.contains { $0["symbol"] == .text(plan.symbol) } == true
            }) || data["comparison"]?["checks"]?.arrayValue?.contains(where: { $0["symbol"] == .text(plan.symbol) }) == true else {
                throw Self.invalid
            }
            label = (row["kind"] == .text("pre") ? "盘前 " : "盘后 ") + (row["session_day"]?.stringValue ?? "—") + " #\(target)"
        case .campaign:
            guard let row = try db.rows("SELECT goal,symbols FROM evolution_campaigns WHERE client=? AND account=? AND id=?",key).first,
                  try NativeWorkspace.decode(row["symbols"]).arrayValue?.contains(.text(plan.symbol)) == true,
                  let name = row["goal"]?.stringValue else { throw Self.missing }
            label = name
        case .tracking:
            guard let row = try db.rows("SELECT title,config FROM tracking_tasks WHERE client=? AND account=? AND id=?",key).first,
                  try NativeWorkspace.decode(row["config"])["symbols"]?.arrayValue?.contains(.text(plan.symbol)) == true,
                  let name = row["title"]?.stringValue else { throw Self.missing }
            label = name
        case .order:
            let row = try order(target)
            guard let side = plan.action.side, row["symbol"] == .text(plan.symbol), row["side"] == .text(side),
                  let run = row["run"]?.stringValue, let variant = row["variant"]?.stringValue,
                  let day = row["execution_day"]?.stringValue else { throw Self.invalid }
            try attach(ref,kind: .backtest,target: run,origin: "order")
            label = "\(plan.symbol) · \(day) · \(variant) · \(run.prefix(8))"
            if let fillID = try NativeWorkspace.decode(row["data"])["fill_id"]?.intValue {
                try attach(ref,kind: .paper,target: String(fillID),origin: "order")
            }
        }
        try db.rows("""
            INSERT INTO decision_links(client,account,id,revision,kind,target,label,attached,origin) VALUES(?,?,?,?,?,?,?,?,?)
            ON CONFLICT(client,account,id,revision,kind,target) WHERE removed IS NULL DO NOTHING
            """,args + [kind.rawValue,target,label,stamp,origin])
    }

    func recordComparison(_ ref: DecisionRef, plan: DecisionPlan, review: inout DecisionReview) throws {
        let entries = try links(ref).map { try JSONValue.object($0).decoded(DecisionLink.self) }
        review.paperRealizedCents = DecisionComparison.realized(entries, kind:.paper)
        review.ledgerRealizedCents = DecisionComparison.realized(entries, kind:.ledger)
        let version = try db.rows("""
            SELECT published,(SELECT published FROM decision_versions n
              WHERE (n.client,n.account,n.id,n.revision)=(v.client,v.account,v.id,v.revision+1)) AS next
            FROM decision_versions v WHERE client=? AND account=? AND id=? AND revision=?
            """,scope + [ref.id,String(ref.revision)]).first
        var lines = [DecisionComparison.summary(plan,links:entries,published:version?["published"]?.stringValue,
                                                next:version?["next"]?.stringValue, discipline:review.discipline)]
        let runs = entries.filter { $0.kind == .backtest && $0.removed == nil }.map(\.target)
        guard Set(runs) == Set(reports.keys) else { throw Self.conflict }
        lines += runs.compactMap { reports[$0] }
        review.comparison = lines.joined(separator:"\n")
    }
}

enum DecisionComparison {
    // Replay frozen inputs before acquiring the write lock. The review then checks the set of linked runs again.
    static func replay(_ id: String, workspace: NativeWorkspace, account: String?, client: String, token: String?) async throws -> String {
        func read(_ action: PortfolioOperation) throws -> JSONValue {
            try workspace.execute(.portfolio(action),method:"GET",body:nil,account:account,client:client,token:token)
        }
        let unavailable = "回测 \(id) — "
        do {
            let frozen = try read(.snapshot(id))
            guard let result = frozen["result"], let hash = frozen["hash"]?.stringValue,
                  result["input_hash"] == .text(hash) else { return unavailable + "输入与原记录不一致" }
            guard let coverage = result["coverage"]?.arrayValue, !coverage.isEmpty,
                  coverage.allSatisfy({ $0["missing_sessions"]?.arrayValue?.isEmpty == true }) else {
                return unavailable + "历史价格覆盖不完整"
            }
            guard try PortfolioRequest.verifySnapshot(frozen,read:read) else { return unavailable + "冻结输入复跑不一致" }
            guard let benchmark = result["benchmark_pct"]?.doubleValue, let from = result["start"]?.stringValue,
                  let to = result["end"]?.stringValue, let capital = result["capital"]?.intValue else {
                return unavailable + "区间、起始资金或市场基准缺失"
            }
            var lines = ["回测 \(id) · \(from) 至 \(to) · 冻结输入复跑一致 \(hash.prefix(12))",
                         "初始资金 \(Money.format(capital,currency:"CNY")) · 市场基准 \(PortfolioHistory.benchmark) \(Money.percent(benchmark))"]
            for arm in result["variants"]?.arrayValue ?? [] {
                guard let returns = arm["stats"]?["return_pct"]?.doubleValue,let name = arm["id"]?.stringValue,
                      let fees = arm["stats"]?["fees"]?.intValue, let version = arm["strategy_version"]?.stringValue else {
                    return unavailable + "策略版本或费用不完整"
                }
                lines.append("\(name) · \(version.prefix(12)) · 收益 \(Money.percent(returns)) · 相差 \(String(format:"%+.2f",returns-benchmark)) 个百分点 · 费用 \(Money.format(fees))")
            }
            lines.append("只对照原回测内的策略和市场基准。行业基准 —（未绑定可比行业指数）。")
            return lines.joined(separator:"\n")
        } catch APIError.http(status:404,detail:_) { return unavailable + "原始样本已不可定位" }
        catch APIError.http(status:422,detail:let detail) { return unavailable + (detail ?? "无法还原交易条件") }
        catch APIError.http(status:409,detail:let detail) { return unavailable + (detail ?? "策略或样本版本已变化") }
        catch PortfolioHistory.Missing.market { return unavailable + "历史价格缺失" }
        catch PortfolioHistory.Missing.calendar { return unavailable + "历史日历缺失" }
    }

    static func realized(_ links: [DecisionLink], kind: DecisionLink.Kind) -> Int? {
        let fills = links.filter { $0.removed == nil && $0.kind == kind }.compactMap(\.fill)
        guard !fills.isEmpty, fills.allSatisfy({ $0.side == "sell" && $0.realized != nil }) else { return nil }
        let total = fills.compactMap(\.realized).reduce(Decimal.zero) { $0 + Decimal($1) }
        guard total.magnitude <= Decimal(Int.max) else { return nil }
        return NSDecimalNumber(decimal:total).intValue
    }

    static func confirmedNoFill(_ links: [DecisionLink], discipline: DecisionReview.Discipline?) -> Bool {
        let orders = links.filter { $0.kind == .order && $0.removed == nil }
        if orders.isEmpty { return discipline == DecisionReview.Discipline.none }
        return orders.allSatisfy { ["cancelled","withdrawn","expired","unfilled","blocked","skipped"].contains($0.state ?? "") }
    }

    static func summary(_ plan: DecisionPlan, links: [DecisionLink], published: String? = nil, next: String? = nil,
                        discipline: DecisionReview.Discipline? = nil) -> String {
        let active = links.filter { $0.removed == nil }
        var lines = [String]()
        for order in active where order.kind == .order {
            lines.append("模拟委托 \(order.target) · \(order.statusLabel ?? "状态未知")")
        }
        if plan.action.side == nil {
            lines.append("无成交要求，未计入资金收益")
        } else if !active.contains(where: { $0.kind == .paper && $0.fill != nil }) {
            if confirmedNoFill(active,discipline:discipline) {
                lines.append("模拟成交 0 股 · 未执行 · 未计入资金收益")
            } else {
                lines.append("模拟成交 —（尚无可核实的成交或未执行记录）")
            }
        }
        for kind in [DecisionLink.Kind.paper,.ledger] {
            let fills = active.filter { $0.kind == kind }.compactMap(\.fill)
            guard !fills.isEmpty else { continue }
            func money(_ value: Decimal) -> String {
                guard value.magnitude <= Decimal(Int.max) else { return "\(value) 分" }
                return Money.format(NSDecimalNumber(decimal:value).intValue,currency:plan.currency)
            }
            let quantity = fills.reduce(Decimal.zero) { $0 + Decimal($1.quantity) }
            let fee = fills.reduce(Decimal.zero) { $0 + Decimal($1.fee) }
            let amount = fills.reduce(Decimal.zero) { $0 + Decimal($1.amount) }
            let gap = plan.quantity.map { "\(Decimal($0) - quantity)" } ?? "—"
            lines.append("\(kind.label) \(quantity) 股 · 计划差额 \(gap) 股 · 成交额 \(money(amount)) · 费用 \(money(fee))")
            lines.append("流水 " + fills.map { "#\($0.id)" }.joined(separator:"、"))
            if plan.action.side == "sell" {
                let pnl = realized(active,kind:kind)
                lines.append("已实现盈亏 " + (pnl.map { money(Decimal($0)) } ?? "—（成本不完整或金额超出范围）"))
            }
            let dates = fills.compactMap { fill in fill.occurred.flatMap { try? ResearchDataset.time(.text($0)) } }
            if dates.count < fills.count { lines.append("缺少发生时间，日内执行偏差 —") }
            else if let published,let start = try? ResearchDataset.time(.text(published)) {
                let end = next.flatMap { try? ResearchDataset.time(.text($0)) }
                let outside = dates.filter { date in
                    date < start || (end.map { date >= $0 } ?? false) || (!plan.expires.isEmpty && plan.day(date) > plan.expires)
                }
                lines.append("有效期外 \(outside.count) 笔 · 涉及 \(Set(dates.map(plan.day)).count) 个交易日期")
            }
            guard let expected = plan.quantity,let price = Decimal(string:plan.referencePrice,locale:Locale(identifier:"en_US_POSIX")),
                  let planned = Money.fillCents(price:plan.referencePrice,quantity:expected) else {
                lines.append("现金差额 —（没有可用的事前计划价或数量）")
                continue
            }
            let sign: Decimal = plan.action.side == "sell" ? 1 : -1
            let value = price * quantity * 100
            var actualAtPlanPrice = value, rounded = Decimal()
            NSDecimalRound(&rounded,&actualAtPlanPrice,0,.plain)
            let total = sign * (amount - Decimal(planned)) - fee
            let sizeEffect = sign * (rounded - Decimal(planned))
            let priceEffect = sign * (amount - rounded)
            let residual = total - sizeEffect - priceEffect + fee
            lines.append("相对计划毛额的净现金差额 \(money(total)) · 数量 \(money(sizeEffect)) · 价格 \(money(priceEffect)) · 费用 \(money(-fee)) · 未解释 \(money(residual))")
        }
        return lines.joined(separator:"\n")
    }
}
