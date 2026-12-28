import Foundation

extension PortfolioSimulation {
    static let conflict = APIError.http(status: 409, detail: "原回测的快照、规则或逐笔复跑结果与归档不一致")

    func attribution(_ arm: JSONValue) throws -> Row {
        guard let daily = arm["daily"]?.arrayValue, let last = daily.last, let date = last["date"]?.stringValue,
              let fills = arm["fills"]?.arrayValue else { throw Self.invalid }
        var stocks = [String: [String: Int]]()
        var costs = ["commission": 0, "transfer": 0, "tax": 0, "slippage": 0]
        for fill in fills {
            guard let id = fill["symbol"]?.stringValue, let n = fill["quantity"]?.intValue,
                  let amount = fill["amount"]?.intValue, let fees = fill["fees"]?.intValue else { throw Self.invalid }
            var item = stocks[id] ?? ["buys": 0, "sells": 0, "bought": 0, "sold": 0, "quantity": 0, "fees": 0, "realized": 0]
            let buy = fill["side"] == .text("buy")
            item[buy ? "buys" : "sells", default: 0] += 1
            item[buy ? "bought" : "sold", default: 0] += amount
            item["quantity", default: 0] += buy ? n : -n
            item["fees", default: 0] += fees
            item["realized", default: 0] += fill["realized"]?.intValue ?? 0
            stocks[id] = item
            for key in costs.keys {
                guard let value = fill["costs"]?[key]?.intValue else { throw Self.invalid }
                costs[key, default: 0] += value
            }
        }
        var rows = [(symbol: String, net: Int, row: JSONValue)]()
        var market = 0, peak = capital, drawdown = 0
        for day in daily {
            guard let equity = day["equity"]?.intValue else { throw Self.invalid }
            peak = max(peak, equity)
            drawdown = max(drawdown, peak - equity)
        }
        for (id, item) in stocks {
            var row = item.mapValues { JSONValue.number(Double($0)) }
            row["symbol"] = .text(id)
            row["mark_date"] = .null
            row["mark"] = .null
            var value = 0
            if let n = item["quantity"], n > 0 {
                guard let raw = tapes[id]?.raw, let day = raw.keys.filter({ $0 <= date }).max(),
                      let close = raw[day]?.close else { throw Self.invalid }
                row["mark_date"] = .text(day)
                row["mark"] = .number(close)
                value = try Self.integer(Self.decimal(close) * Decimal(n) * 100)
                market += value
            }
            let net = item["sold",default: 0] + value - item["bought",default: 0] - item["fees",default: 0]
            row["net"] = .number(Double(net))
            row["market_value"] = .number(Double(value))
            row["unrealized"] = .number(Double(net - item["realized",default: 0]))
            row["contribution_pp"] = try Self.round8(Double(net) / Double(capital) * 100)
            rows.append((id, net, .object(row)))
        }
        guard rows.reduce(0, { $0 + $1.net }) == arm["stats"]?["pnl"]?.intValue,
              market == last["market_value"]?.intValue, costs.values.reduce(0,+) == arm["stats"]?["fees"]?.intValue else {
            throw Self.conflict
        }
        rows.sort { (-abs($0.net), $0.symbol) < (-abs($1.net), $1.symbol) }
        let absolute = rows.reduce(0) { $0 + abs($1.net) }
        let largest = absolute == 0 ? JSONValue.null : try Self.round8(Double(abs(rows.first?.net ?? 0)) / Double(absolute) * 100)
        return ["stocks": .array(rows.map(\.row)), "costs": .object(costs.mapValues { .number(Double($0)) }),
                "drawdown": .number(Double(drawdown)), "absolute_pnl": .number(Double(absolute)), "largest_share_pct": largest]
    }

    func scenario(_ change: Row) throws -> (PortfolioSimulation, Row) {
        var scenario = self, adjusted = rules
        if let strict = change["complete_ranking"] {
            guard var copy = history.objectValue else { throw Self.invalid }
            copy["ranking_policy"] = strict == .bool(true) ? .text("complete-members-v1") : nil
            scenario = try PortfolioSimulation(.object(copy))
        }
        if let rvol = change["min_rvol"] {
            var plan = spec["plan"]?.objectValue ?? [:]
            var criteria = plan["criteria"]?.objectValue ?? [:]
            criteria["min_rvol"] = rvol
            plan["criteria"] = .object(criteria)
            scenario = try PortfolioSimulation(scenario.history, plan: .object(plan))
        }
        if let multiple = change["commission_multiple"]?.doubleValue {
            for key in ["buy_bps","sell_bps","minimum_commission"] {
                guard let value = adjusted[key]?.doubleValue else { throw Self.invalid }
                let amount = try Self.decimal(value) * Self.decimal(multiple)
                let n = key == "minimum_commission" ? try Double(Self.integer(amount)) : NSDecimalNumber(decimal: amount).doubleValue
                adjusted[key] = .number(n)
            }
        }
        for key in ["slippage_bps", "hold_sessions", "position_pct"] where change[key] != nil {
            adjusted[key] = change[key]
        }
        _ = try NativeStrategy.spec(.object(["rules": .object(adjusted)]))
        return (scenario, adjusted)
    }

    static let factors = ["hold_sessions", "position_pct", "min_rvol", "commission_multiple", "slippage_bps"]

    static func study(_ saved: JSONValue, request: JSONValue, trace: Int?) throws -> (Row, JSONValue?) {
        guard let history = saved["history"], var sample = history.objectValue, let result = saved["result"],
              let id = result["id"], let hash = saved["hash"], hash == result["input_hash"],
              history["definition"] == result["definition"], history["ranking_policy"] == result["ranking_policy"] else {
            throw conflict
        }
        let variant = request["variant"] ?? history["definition"]?["spec"]?["variant"] ?? .text("top")
        let base = try PortfolioHistory.comparisonBase(saved, variant: variant)
        let period = request["period"] ?? .text("full")
        let coverage = request["compare_coverage"] ?? .bool(false)
        guard let body = request.objectValue, Set(body.keys).isSubset(of: ["variant","period","levels","compare_coverage"]),
              period == .text("full") || period == .text("validation"), case .bool(let compare) = coverage,
              !compare || variant == .text("top"), let levels = (body["levels"] ?? .object([:])).objectValue else { throw invalid }
        var original = result["variants"]
        if period == .text("validation") {
            guard let walk = history["walk_forward"], walk["version"] == .number(1),
                  let n = walk["training_sessions"]?.intValue, n >= 5, let days = history["sessions"]?.arrayValue,
                  n < days.count else { throw invalid }
            sample["sessions"] = .array(Array(days.dropFirst(n)))
            original = result["walk_forward"]?["alternatives"]
        }
        let run = try PortfolioSimulation(.object(sample))
        guard let arm = original?.arrayValue?.first(where: { $0["id"] == variant }), let version = arm["strategy_version"],
              result["engine"]?.intValue == run.engine, result["rules"] == .object(run.rules),
              let first = run.sessions.first, let last = run.sessions.last else { throw conflict }
        guard Set(levels.keys).isSubset(of: factors) else { throw invalid }
        var baseline = run.rules.filter { factors.contains($0.key) }
        baseline["commission_multiple"] = .number(1)
        baseline["min_rvol"] = run.spec["plan"]?["criteria"]?["min_rvol"] ?? .null
        var config: Row = ["variant": variant, "period": period]
        var changes: [Row] = [[:]], accepted = Row()
        for key in factors {
            guard let field = levels[key] else { continue }
            guard let list = field.arrayValue, (1...6).contains(list.count) else { throw invalid }
            var values = Set<Double>()
            for value in list {
                guard let n = value.doubleValue, n.isFinite, n >= 0, n <= 10000,
                      key != "commission_multiple" || n <= 10, key != "slippage_bps" || n <= 9999 else { throw invalid }
                if value != baseline[key] { values.insert(n) }
            }
            let sorted = values.sorted().map(JSONValue.number)
            if !sorted.isEmpty { accepted[key] = .array(sorted) }
            changes += sorted.map { [key: $0] }
        }
        config["levels"] = .object(accepted)
        if compare {
            config["compare_coverage"] = coverage
            changes.append(["complete_ranking": .bool(history["ranking_policy"] == nil)])
        }
        guard (2...21).contains(changes.count) else { throw invalid }
        if let trace, !changes.indices.contains(trace) { throw APIError.http(status: 404, detail: "找不到检验情景") }
        var report: Row = ["version": .number(1), "run": id, "config": .object(config), "input_hash": hash,
                           "strategy_version": version, "baseline": .object(baseline), "start": .text(first), "end": .text(last),
                           "sessions": .number(Double(run.sessions.count)), "capital": .number(Double(run.capital)),
                           "benchmark_pct": try run.benchmarkReturn(run.sessions)]
        report["market_hash"] = base["market_hash"]
        var rows = [JSONValue](), detail: JSONValue?
        for (index, change) in changes.enumerated() where trace == nil || index == 0 || index == trace {
            try Task.checkCancellation()
            var outcome: Row = ["index": .number(Double(index)), "change": .object(change)]
            let (scenario, rules) = try run.scenario(change)
            var gaps: JSONValue?
            if compare && scenario.history["ranking_policy"] != nil {
                let missing = scenario.rankGaps
                gaps = .object(missing)
                outcome["incomplete_rank_days"] = .number(Double(missing.count))
                outcome["rank_gaps_hash"] = try PortfolioHistory.digest(PortfolioHistory.encoded(.object(missing)))
            }
            do {
                let current = try scenario.replay(run.sessions, top: variant == .text("top"), override: rules)
                if index == 0 && current != arm { throw conflict }
                outcome["stats"] = current["stats"]
                outcome["result_hash"] = try PortfolioHistory.digest(PortfolioHistory.encoded(current))
                outcome.merge(try scenario.attribution(current)) { _, value in value }
                if index == trace, var fields = current.objectValue {
                    fields = fields.filter { ["strategy_version","fills","decisions"].contains($0.key) }
                    fields["rank_gaps"] = gaps ?? .null
                    detail = .object(fields)
                }
            } catch APIError.http(status: 422, detail: let message?) where message.hasSuffix("缺少权益事件流水") {
                if index == 0 { throw conflict }
                outcome["unavailable"] = .text(message)
            }
            rows.append(.object(outcome))
        }
        report["scenarios"] = .array(rows)
        return (report,detail)
    }
}
