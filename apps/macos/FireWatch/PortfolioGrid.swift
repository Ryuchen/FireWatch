import Foundation

extension PortfolioSimulation {
    private static func score(_ arm: JSONValue, objective: String) throws -> Double? {
        guard let stats = arm["stats"] else { throw invalid }
        switch objective {
        case "pnl", "return_pct": return stats[objective]?.doubleValue
        case "max_drawdown_pct": return stats["drawdown_pct"]?.doubleValue.map { -$0 }
        case "sharpe":
            let values = arm["daily"]?.arrayValue?.compactMap { $0["equity"]?.doubleValue } ?? []
            var returns = [Double]()
            for (prior, end) in zip(values, values.dropFirst()) where prior > 0 { returns.append(end / prior - 1) }
            guard returns.count > 1 else { return nil }
            let average = returns.reduce(0,+) / Double(returns.count)
            let variance = returns.reduce(0) { $0 + ($1-average) * ($1-average) } / Double(returns.count-1)
            return variance > 0 && average != 0 ? average / sqrt(variance) * sqrt(252) : nil
        case "profit_factor", "win_rate":
            let sales = arm["fills"]?.arrayValue?.compactMap { $0["realized"]?.doubleValue }.filter { $0 != 0 } ?? []
            let wins = sales.filter { $0 > 0 }
            guard !wins.isEmpty else { return nil }
            if objective == "win_rate" { return Double(wins.count) / Double(sales.count) * 100 }
            let losses = -sales.filter { $0 < 0 }.reduce(0,+)
            return losses > 0 ? wins.reduce(0,+) / losses : nil
        default: throw invalid
        }
    }

    static func robustness(_ snapshot: JSONValue, body: JSONValue, candidate: Bool = false) throws -> JSONValue {
        let keys = ["variant","training_sessions","test_sessions","grid","objective","min_trades","truncated_tail_sessions"]
        guard var config = body.objectValue, Set(config.keys).isSubset(of: keys),
              let history = snapshot["history"], candidate || history["walk_forward"] != nil, let saved = snapshot["result"],
              let train = body["training_sessions"]?.intValue, let test = body["test_sessions"]?.intValue,
              let length = history["sessions"]?.arrayValue?.count, train >= 20, test >= 5, train <= length - test,
              let minimum = (body["min_trades"] ?? .number(5)).intValue, (0...1000).contains(minimum),
              let objective = (body["objective"] ?? .text("sharpe")).stringValue,
              let grid = body["grid"]?.objectValue, (1...2).contains(grid.count), Set(grid.keys).isSubset(of: factors) else { throw invalid }
        guard let id = saved["id"], let hash = saved["input_hash"], hash == snapshot["hash"] else { throw conflict }
        let variant = body["variant"] ?? history["definition"]?["spec"]?["variant"] ?? saved["variants"]?.arrayValue?.first?["id"] ?? .text("top")
        guard variant == .text("top") || variant == .text("all") else { throw invalid }
        let tail = body["truncated_tail_sessions"] ?? .null
        if tail != .null && !(1...60).contains(tail.intValue ?? 0) { throw invalid }
        var changes: [Row] = [[:]], levels = Row()
        for key in grid.keys.sorted() {
            guard let list = grid[key]?.arrayValue, (2...(grid.count == 1 ? 6 : 7)).contains(list.count) else { throw invalid }
            let values = try Set(list.map { value -> Double in
                guard let n = value.doubleValue, n.isFinite, n >= 0, n <= 10000,
                      key != "commission_multiple" || n <= 10, key != "slippage_bps" || n <= 9999 else { throw invalid }
                return n
            }).sorted().map(JSONValue.number)
            levels[key] = .array(values)
            changes = changes.flatMap { row in values.map { row.merging([key: $0]) { _, next in next } } }
        }
        guard changes.count <= 36 else { throw invalid }
        config["grid"] = .object(levels)
        config["variant"] = variant
        config["min_trades"] = .number(Double(minimum))
        config["objective"] = .text(objective)
        config["truncated_tail_sessions"] = tail
        let run = try PortfolioSimulation(history)
        let training = Array(run.sessions.prefix(train)), testing = Array(run.sessions.dropFirst(train).prefix(test))
        let top = variant == .text("top")
        var rows = [JSONValue]()
        var best: (score: Double, count: Int, index: Int, stats: JSONValue)?
        for (i, change) in changes.enumerated() {
            try Task.checkCancellation()
            let (sample, rules) = try run.scenario(change)
            let arm = try sample.replay(training, top: top, override: rules)
            _ = try sample.attribution(arm)
            guard let stats = arm["stats"], let count = stats["sells"]?.intValue else { throw invalid }
            let metric = try score(arm, objective: objective)
            rows.append(.object(["change": .object(change), "index": .number(Double(i)), "stats": stats,
                                 "closed": .number(Double(count)), "score": metric.map(JSONValue.number) ?? .null]))
            guard count >= minimum, let metric, metric.isFinite else { continue }
            if let best, (metric, -count) <= (best.score, -best.count) { continue }
            best = (metric, count, i, stats)
        }
        guard let best else { throw APIError.http(status: 422, detail: "没有参数组合满足最少 \(minimum) 笔已平仓交易及评分条件") }
        let (sample, rules) = try run.scenario(changes[best.index])
        let validation = try sample.replay(testing, top: top, override: rules)
        guard let stats = validation["stats"], let original = stats["return_pct"]?.doubleValue else { throw invalid }
        var truncated = JSONValue.null
        if let n = tail.intValue, n < test {
            let shorter = try sample.replay(Array(testing.dropLast(n)), top: top, override: rules)
            guard let value = shorter["stats"]?["return_pct"]?.doubleValue else { throw invalid }
            truncated = .object(["tail_sessions": tail, "test_return_pct": .number(original), "truncated_return_pct": .number(value),
                                 "return_delta_pct": try round8(original-value)])
        }
        func range(_ days: [String]) -> JSONValue {
            .object(["start": .text(days[0]), "end": .text(days[days.count-1]), "sessions": .number(Double(days.count))])
        }
        let selected: JSONValue = .object(["index": .number(Double(best.index)), "change": .object(changes[best.index]),
                                           "score": .number(best.score), "training_stats": best.stats])
        return .object(["version": .number(1), "run": id, "input_hash": hash, "config": .object(config),
                        "objective": .text(objective), "training": range(training), "testing": range(testing),
                        "grid": .array(rows), "selected": selected, "test_stats": stats, "truncated_check": truncated])
    }
}
