import Foundation

extension PortfolioSimulation {
    func benchmarkReturn(_ days: [String]) throws -> JSONValue {
        guard let first = days.first, let last = days.last,
              let prior = benchmark.keys.filter({ $0 < first }).max(),
              let start = benchmark[prior], let end = benchmark[last] else { throw Self.invalid }
        return try Self.round8((end / start - 1) * 100)
    }

    private func arms(_ days: [String]) throws -> [JSONValue] {
        try [false, true].map { try replay(days, top: $0) }
    }

    private func walk(_ options: JSONValue) throws -> JSONValue {
        guard var result = options.objectValue, options["version"] == .number(1),
              let training = options["training_sessions"]?.intValue, let testing = options["test_sessions"]?.intValue,
              training >= 5, testing >= 2, training <= sessions.count - testing else { throw Self.invalid }
        var folds = [Row](), schedule = [String: String]()
        for split in stride(from: training, to: sessions.count, by: testing) {
            let end = min(sessions.count, split + testing)
            let runs = try arms(Array(sessions[split-training..<split]))
            guard let all = runs[0]["stats"], let top = runs[1]["stats"],
                  let a = all["pnl"]?.intValue, let b = top["pnl"]?.intValue,
                  let da = all["drawdown_pct"]?.doubleValue, let db = top["drawdown_pct"]?.doubleValue else { throw Self.invalid }
            let winner = b > a || (a == b && db < da) ? "top" : "all"
            for day in sessions[split..<end] { schedule[day] = winner }
            folds.append(["training_start": .text(sessions[split-training]), "training_end": .text(sessions[split-1]),
                          "test_start": .text(sessions[split]), "test_end": .text(sessions[end-1]),
                          "test_sessions": .number(Double(end-split)), "selected": .text(winner),
                          "training": .object(["all": all, "top": top])])
        }
        let test = Array(sessions.dropFirst(training))
        let selected = try replay(test, top: false, schedule: schedule)
        guard let daily = selected["daily"]?.arrayValue, daily.count == test.count else { throw Self.invalid }
        var previous = Double(capital)
        for i in folds.indices {
            let offset = min(daily.count, (i+1)*testing) - 1
            guard let equity = daily[offset]["equity"]?.doubleValue, previous > 0 else { throw Self.invalid }
            folds[i]["start_equity"] = .number(previous)
            folds[i]["end_equity"] = .number(equity)
            folds[i]["pnl"] = .number(equity - previous)
            folds[i]["return_pct"] = try Self.round8((equity / previous - 1) * 100)
            previous = equity
        }
        result["fixed_membership_dated"] = .bool(!groups.isEmpty && groups.allSatisfy {
            $0["as_of"]?.stringValue != nil && $0["membership"] == nil
        })
        result["benchmark_pct"] = try benchmarkReturn(test)
        result["folds"] = .array(folds.map(JSONValue.object))
        result["selected"] = selected
        result["alternatives"] = .array(try arms(test))
        return .object(result)
    }

    var rankGaps: Row {
        signals.filter { !$0.value.gaps.isEmpty }.mapValues { day in
            .object(day.gaps.mapValues { .array($0.map(JSONValue.text)) })
        }
    }

    func compare(inputHash: JSONValue) throws -> Row {
        let fields = ["start","end","capital","label","source","names","sessions","coverage","groups","definition","comparison_base","ranking_policy"]
        var report = history.objectValue?.filter { fields.contains($0.key) } ?? [:]
        report["input_hash"] = inputHash
        report["engine"] = .number(Double(engine))
        report["rules"] = history["definition"]?["spec"]?["rules"] ?? .object(rules)
        report["benchmark_pct"] = try benchmarkReturn(sessions)
        report["signals"] = .object(signals.mapValues { day in .array(day.rows.filter(\.enter).map { .object($0.row) }) })
        report["variants"] = .array(try arms(sessions))
        if history["ranking_policy"] != nil {
            report["rank_gaps"] = .object(rankGaps)
        }
        if let options = history["walk_forward"] { report["walk_forward"] = try walk(options) }
        if template != "breakout" { report["factor_catalog"] = try NativeWorkspace.resource("StrategyCatalog")["factor_catalog"] }
        return report
    }
}

extension PortfolioHistory {
    static func marketHash(_ history: JSONValue) throws -> JSONValue {
        guard let row = history.objectValue else { throw invalid }
        return digest(try encoded(.object(row.filter { marketKeys.contains($0.key) })))
    }

    static func comparisonBase(_ snapshot: JSONValue, variant: JSONValue?) throws -> JSONValue {
        guard let result = snapshot["result"], let history = snapshot["history"],
              let id = result["id"], let variant, [.text("all"), .text("top")].contains(variant),
              let arm = result["variants"]?.arrayValue?.first(where: { $0["id"] == variant }),
              let version = arm["strategy_version"], let stats = arm["stats"], let rules = result["rules"] else { throw invalid }
        let definition = result["definition"]
        guard definition == nil || definition?["spec"]?["variant"] == variant else { throw invalid }
        let spec = try definition?["spec"] ?? .object([
            "variant": variant, "require_complete_ranking": .bool(result["ranking_policy"] != nil && variant == .text("top")),
            "entry_day": .text("daily"), "plan": NativeStrategy.plan(nil), "rules": rules])
        return .object(["run": id, "name": definition?["name"] ?? .text("内置放量突破"),
                        "revision": definition?["revision"] ?? .null, "spec": spec,
                        "strategy_version": version, "stats": stats, "market_hash": try marketHash(history)])
    }
}
