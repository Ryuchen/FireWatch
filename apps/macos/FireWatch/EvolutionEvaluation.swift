import Foundation

struct EvolutionEvaluation: Sendable {
    typealias Row = NativeEvolution.Row
    let archive: PortfolioOperation
    let metrics, gate: JSONValue
    let key, definition, name: String

    static func gate(_ result: JSONValue, limits: JSONValue) throws -> JSONValue {
        let stats = result["oos"]?["stats"]
        guard let profit = stats?["return_pct"]?.doubleValue, let loss = stats?["drawdown_pct"]?.doubleValue,
              let ratio = result["robust"]?["positive_train_ratio"]?.doubleValue,
              let holdout = result["shadow"]?["stats"]?["return_pct"]?.doubleValue else { throw APIError.invalidResponse }
        let sharpe = result["oos"]?["sharpe"]?.doubleValue
        let values: [(String,String,Double?,String)] = [
            ("min_oos_trades","样本外平仓笔数",stats?["sells"]?.doubleValue,"≥"),
            ("min_oos_return_pct","样本外净收益率%",profit,">"),
            ("min_oos_sharpe","样本外年化 Sharpe",sharpe,"≥"),
            ("max_oos_drawdown_pct","样本外最大回撤%",loss,"≤"),
            ("min_robust_positive_ratio","训练期参数邻域正收益占比",ratio,"≥"),
            ("min_stress_return_pct","双倍成本压力下收益%",result["stress"]?["return_pct"]?.doubleValue,"≥"),
            ("shadow_min_return_pct","影子窗口收益%",holdout,"≥")]
        var failures = [JSONValue]()
        let checks = try values.map { key,label,value,op -> JSONValue in
            guard let bound = limits[key]?.doubleValue, bound.isFinite else { throw APIError.invalidResponse }
            let pass = value.map { op == "≤" ? $0 <= bound : op == ">" ? $0 > bound : $0 >= bound } ?? false
            let threshold = "\(op) \(bound)"
            if !pass { failures.append(.text("\(label) 实测 \(value.map { String($0) } ?? "数据不足")，要求 \(threshold)")) }
            return .object(["key":.text(key),"label":.text(label),"threshold":.text(threshold),
                            "passed":.bool(pass),"value":value.map(JSONValue.number) ?? .null])
        }
        let score = 2 * (sharpe ?? -2) + 0.15 * profit + 0.1 * holdout + 2 * ratio - 0.05 * loss
        return .object(["checks":.array(checks),"reasons":.array(failures),"policy":.text("code-hard-gate-v1"),
                        "passed":.bool(failures.isEmpty),"score":.number((score*1e6).rounded(.toNearestOrEven)/1e6)])
    }

    static func moments(_ values: [Double]) -> (Double,Double) {
        guard values.count >= 2 else { return (0,0) }
        let mean = values.reduce(0,+) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1-mean)*($1-mean) } / Double(values.count-1)
        return (mean,sqrt(variance))
    }

    static func regime(_ history: JSONValue) -> JSONValue {
        let bars = history["benchmark"]?.arrayValue ?? []
        var result: Row = ["as_of":bars.last?["date"] ?? .null,"benchmark":.text(PortfolioHistory.benchmark),
                           "source":history["source"] ?? .null,"tag":.text("unknown"),"label":.text("基准样本不足")]
        let prices = bars.compactMap { $0["close"]?.doubleValue }.filter { $0 > 0 }.suffix(21)
        guard prices.count == 21, let first = prices.first, let last = prices.last else { return .object(result) }
        let gain = (last / first - 1)*100
        let vol = moments(zip(prices,prices.dropFirst()).map { $1/$0-1 }).1 * sqrt(252)*100
        let kind = gain >= 3 && vol < 35 ? ("trend_up","趋势走强") : gain <= -3 ? ("trend_down","趋势走弱")
            : vol >= 30 ? ("volatile_range","高波震荡") : ("calm_range","低波震荡")
        result["tag"] = .text(kind.0)
        result["label"] = .text(kind.1)
        result["ret_20d_pct"] = .number((gain*1e4).rounded()/1e4)
        result["vol_20d_pct"] = .number((vol*1e4).rounded()/1e4)
        return .object(result)
    }

    init(_ market: JSONValue, spec: JSONValue, config: JSONValue, label: String) throws {
        guard var row = market.objectValue, let train = config["training_sessions"]?.intValue,
              let shadow = config["shadow_sessions"]?.intValue, let limits = config["gate"],
              let variant = spec["variant"], let hold = spec["rules"]?["hold_sessions"]?.intValue,
              let slip = spec["rules"]?["slippage_bps"]?.doubleValue else { throw PortfolioHistory.invalid }
        name = label
        definition = UUID().uuidString.lowercased()
        key = UUID().uuidString.lowercased()
        row["definition"] = .object(["id":.text(definition),"name":.text(label),"revision":.number(1),"spec":spec,"source":.null])
        row["label"] = .text(label)
        row["ranking_policy"] = spec["require_complete_ranking"] == .bool(true) ? .text("complete-members-v1") : nil
        let history = JSONValue.object(row), sim = try PortfolioSimulation(history)
        let days = sim.sessions
        guard train >= 20, shadow >= 5, train <= days.count-10-shadow else { throw PortfolioHistory.invalid }
        let oos = Array(days.dropFirst(train).dropLast(shadow))
        let data = try PortfolioHistory.encoded(history), hash = PortfolioHistory.digest(data)
        var report = try sim.compare(inputHash:hash)
        report["id"] = .text(key)
        report["created"] = .text(Date().ISO8601Format(PortfolioHistory.stampFormat))
        let output = JSONValue.object(report)
        archive = try .save(output,PortfolioHistory.pack(data),PortfolioHistory.pack(JSONEncoder().encode(output)))
        func slice(_ days:[String], _ rules:Row? = nil) throws -> JSONValue {
            try Task.checkCancellation()
            let arm = try sim.replay(days,top:variant == .text("top"),override:rules)
            var prior = Double(sim.capital), returns = [Double]()
            for day in arm["daily"]?.arrayValue ?? [] {
                guard let equity = day["equity"]?.doubleValue, equity > 0 else { continue }
                returns.append(equity/prior-1)
                prior = equity
            }
            let (mean,sd) = Self.moments(returns)
            let window = JSONValue.object(["start":.text(days[0]),"end":.text(days[days.count-1]),"sessions":.number(Double(days.count))])
            return .object(["stats":arm["stats"] ?? .null,"window":window,
                            "sharpe":sd > 0 ? .number((mean/sd*sqrt(252)*1e6).rounded(.toNearestOrEven)/1e6) : .null])
        }
        let cost = JSONValue.number(min(9000,max(slip+10,slip*2)))
        let stress = try slice(oos,sim.scenario(["slippage_bps":cost,"commission_multiple":.number(2)]).1)
        var levels = Set([-2,-1,0,2].map { max(1,min(60,hold+$0)) })
        if levels.count < 3 { levels.insert(min(60,hold+5)) }
        let grid = JSONValue.array(levels.sorted().map { .number(Double($0)) })
        let options:Row = ["variant":variant,"training_sessions":.number(Double(train)),"test_sessions":.number(Double(oos.count)),
                           "grid":.object(["hold_sessions":grid]),"objective":.text("pnl"),"min_trades":.number(0)]
        let snapshot = JSONValue.object(["history":history,"result":output,"hash":hash])
        let robust = try PortfolioSimulation.robustness(snapshot,body:.object(options),candidate:true)
        guard let tests = robust["grid"]?.arrayValue, tests.count == levels.count,
              let full = report["variants"]?.arrayValue?.first(where: { $0["id"] == variant })?["stats"]?.objectValue else {
            throw APIError.invalidResponse
        }
        let positive = tests.filter { ($0["stats"]?["return_pct"]?.doubleValue ?? 0) > 0 }.count
        var facts:Row = ["train":try slice(Array(days.prefix(train))),"oos":try slice(oos),"shadow":try slice(Array(days.suffix(shadow))),
                         "definition_id":.text(definition),"definition_revision":.number(1),"definition_name":.text(name)]
        facts["stress"] = .object(["slippage_bps":cost,"return_pct":stress["stats"]?["return_pct"] ?? .null,"window":stress["window"] ?? .null])
        facts["robust"] = .object(["run_id":.text(key),"positive_train_ratio":.number((Double(positive)*1e4/Double(tests.count)).rounded()/1e4),
                                  "levels":grid,"scenario_count":.number(Double(tests.count)),"grid_selected":robust["selected"] ?? .null,
                                  "grid_test_return_pct":robust["test_stats"]?["return_pct"] ?? .null])
        facts["full"] = .object(full.merging(["window":.object(["start":row["start"] ?? .null,"end":row["end"] ?? .null,
                                      "sessions":.number(Double(days.count))])]) { _,new in new })
        facts["benchmark_oos_pct"] = try sim.benchmarkReturn(oos)
        facts["benchmark_full_pct"] = report["benchmark_pct"]
        for key in ["engine","input_hash","source","coverage"] { facts[key] = report[key] }
        metrics = .object(facts)
        gate = try Self.gate(metrics,limits:limits)
    }
}
