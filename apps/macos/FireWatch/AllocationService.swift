import Foundation

extension AllocationModel {
    static func weights(_ value: JSONValue?, symbols: [String]? = nil, signed: Bool = false) throws -> [String: Double] {
        if value == nil || value == .null { return [:] }
        guard let row = value?.objectValue else { throw invalid }
        var output = [String: Double]()
        for (raw, item) in row {
            guard let id = try? MarketSymbol.normalize(raw), symbols?.contains(id) != false,
                  let n = item.doubleValue, n.isFinite, signed || n >= 0, output[id] == nil else { throw invalid }
            output[id] = n
        }
        return output
    }

    static func stress(_ weights: [String: Double], _ value: JSONValue?) throws -> JSONValue {
        guard let cases = (value ?? .array([])).arrayValue else { throw invalid }
        return .array(try cases.map { item in
            guard item.objectValue != nil else { throw invalid }
            let name = item["name"]?.stringValue ?? ""
            let shocks = try Self.weights(item["shocks"], signed: true)
            var contributions = Row(), total = 0.0
            for (id,n) in shocks {
                let amount = n * weights[id,default: 0]
                contributions[id] = .number(amount)
                total += amount
            }
            guard total.isFinite else { throw invalid }
            return .object(["name": .text(name.isEmpty ? "未命名情景" : name), "portfolio_return": .number(total),
                            "contributions": .object(contributions)])
        })
    }

    static func rebalance(_ body: JSONValue, target: [String: Double]) throws -> JSONValue {
        let prices = try weights(body["prices"])
        let held = body["holdings"] != nil && body["holdings"] != .null
        let current = try weights(body[held ? "holdings" : "current_weights"])
        let ids = Set(target.keys).union(current.keys).union(prices.keys).sorted()
        let sum = target.values.reduce(0,+)
        guard sum > 0, sum.isFinite, !ids.isEmpty else { throw invalid }
        func setting(_ key: String, _ fallback: Double) throws -> Double {
            if body[key] == nil || body[key] == .null { return fallback }
            guard let n = body[key]?.doubleValue, n >= 0, n.isFinite else { throw invalid }
            return n
        }
        let rate = try setting("commission_rate", 0.0003), minimum = try setting("min_fee", 5)
        let threshold = try setting("min_trade_value", 1000)
        let value = try setting("portfolio_value", held ? setting("cash",0) + ids.reduce(0) {
            $0 + current[$1,default: 0] * prices[$1,default: 0]
        } : -1)
        guard value >= 0, value.isFinite else { throw invalid }
        func rounded(_ x: Double) throws -> JSONValue {
            guard x.isFinite, let n = Double(String(format: "%.2f", x)) else { throw invalid }
            return .number(n)
        }
        var rows = [JSONValue](), volume = 0.0, fees = 0.0
        for id in ids {
            guard let price = prices[id], price > 0 else { throw APIError.http(status: 400, detail: "缺少标的 \(id) 的有效价格") }
            let before = current[id,default: 0] * (held ? price : value)
            let weight = target[id,default: 0] / sum, after = weight * value
            let diff = abs(after-before) < threshold ? 0 : after-before
            let fee = diff == 0 ? 0 : max(minimum,abs(diff)*rate)
            volume += abs(diff)
            fees += fee
            let item: Row = ["symbol": .text(id), "current_weight": .number(value == 0 ? 0 : before/value),
                             "target_weight": .number(weight), "current_value": try rounded(before), "target_value": try rounded(after),
                             "trade_value": try rounded(diff), "trade_shares": try rounded(diff/price),
                             "estimated_fee": try rounded(fee), "direction": .text(diff == 0 ? "hold" : diff > 0 ? "buy" : "sell")]
            rows.append(.object(item))
        }
        return .object(["portfolio_value": try rounded(value), "total_trade_value": try rounded(volume),
                        "estimated_total_fee": try rounded(fees), "orders": .array(rows)])
    }

    static func optimize(_ body: JSONValue, workspace: NativeWorkspace, feed: NativeFeed?) async throws -> JSONValue {
        guard let method = (body["method"] ?? .text("max_sharpe")).stringValue,
              let title = try NativeWorkspace.resource("AllocationCatalog")["models"]?[method]?["title"],
              let window = (body["lookback_days"] ?? .number(252)).intValue, (20...1500).contains(window),
              let rate = (body["risk_free_rate"] ?? .number(0)).doubleValue else { throw invalid }
        let db = try WorkspaceDatabase(file: workspace.database, write: false)
        let directory = try PortfolioHistory.directory(db)
        let symbols = try PortfolioHistory.resolve(body["symbols"]?.arrayValue, directory: directory, limit: 40)
        guard symbols.count >= 2 else { throw invalid }
        var data = body["series"]?.objectValue ?? [:]
        if data.isEmpty {
            let now = Date()
            let from = now.addingTimeInterval(-Double(window*2)*86400).ISO8601Format(PortfolioHistory.dayFormat)
            for id in symbols {
                try Task.checkCancellation()
                guard let query = NativeSeries("/api/market/series?symbol=\(id)&period=day&adjustment=qfq") else { throw invalid }
                let series: JSONValue?
                if let feed {
                    do { series = try await feed.series(query) }
                    catch {
                        try Task.checkCancellation()
                        throw error
                    }
                }
                else { series = try query.cached(workspace, cutoff: now) }
                guard let bars = series?["rows"]?.arrayValue else { throw PortfolioHistory.Missing.market }
                data[id] = .array(bars.filter { ($0["time"]?.stringValue ?? "") >= from })
            }
        }
        let model = try AllocationModel(symbols, series: data, rate: rate)
        let (vector, metrics, frontier) = try model.evaluate(method, body: body)
        let weights = Dictionary(uniqueKeysWithValues: zip(symbols,vector))
        let names = Dictionary(uniqueKeysWithValues: symbols.map { ($0, JSONValue.text(directory[$0] ?? $0)) })
        let expected = Dictionary(uniqueKeysWithValues: zip(symbols,model.mu.map(JSONValue.number)))
        let target = try Self.weights(body["target_weights"], symbols: symbols)
        _ = try Self.weights(body["current_weights"], symbols: symbols)
        var plan = JSONValue.null, stress = JSONValue.null
        if (body["current_weights"]?.objectValue != nil || body["holdings"]?.objectValue != nil),
           body["prices"]?.objectValue?.isEmpty == false {
            plan = try rebalance(body, target: target.isEmpty ? weights : target)
        }
        if let cases = body["scenarios"], cases != .null, cases.arrayValue?.isEmpty != true {
            stress = try Self.stress(weights, cases)
        }
        guard let first = model.dates.first, let last = model.dates.last else { throw invalid }
        let matrix = model.cov.map { JSONValue.array($0.map(JSONValue.number)) }
        let result: Row = ["method": .text(method), "method_title": title, "symbols": .array(symbols.map(JSONValue.text)),
                           "names": .object(names), "weights": .object(weights.mapValues(JSONValue.number)),
                           "sample_start": .text(first), "sample_end": .text(last), "sample_sessions": .number(Double(model.dates.count)),
                           "expected_annual_returns": .object(expected), "covariance_matrix": .array(matrix),
                           "metrics": metrics, "frontier": frontier, "rebalance": plan, "stress": stress]
        return .object(result)
    }
}

extension PortfolioHistory {
    static func symbols(_ path: String, body: JSONValue?, db: WorkspaceDatabase) throws -> JSONValue {
        let directory = try directory(db)
        if path == "/api/symbols/resolve" {
            let raw = body?["values"] ?? body?["text"]
            guard let list = raw?.arrayValue ?? raw?.stringValue.map({ [.text($0)] }) else { throw invalid }
            var items = [JSONValue](), names = Row(), ids = [JSONValue]()
            for item in list {
                guard let value = item.stringValue else { throw invalid }
                for part in value.split(whereSeparator: { $0.isWhitespace || ",，、;；".contains($0) }) {
                    let token = JSONValue.text(String(part))
                    guard items.count < 100, let id = try resolve([token], directory: directory, limit: 1).first else { throw invalid }
                    let name = JSONValue.text(directory[id] ?? id)
                    items.append(.object(["input": token, "symbol": .text(id), "name": name]))
                    if names[id] == nil { ids.append(.text(id)) }
                    names[id] = name
                }
            }
            guard !items.isEmpty else { throw invalid }
            return .object(["items": .array(items), "names": .object(names), "symbols": .array(ids)])
        }
        let fields = URLComponents(string: path)?.queryItems ?? []
        let text = fields.first { $0.name == "q" }?.value ?? ""
        guard let limit = Int(fields.first { $0.name == "limit" }?.value ?? "12"), (1...30).contains(limit),
              text.unicodeScalars.count <= 40 else { throw APIError.http(status: 422, detail: "查询参数无效") }
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var matches = [(Int,Int,String,String)]()
        if !term.isEmpty {
            for (id,name) in directory where !MarketSymbol.isIndex(id) {
                let lower = name.lowercased(), symbol = id.lowercased()
                let score: Int
                if lower == term || symbol == term { score = 0 }
                else if lower.hasPrefix(term) || symbol.hasPrefix(term) { score = 1 }
                else if lower.contains(term) { score = 2 }
                else { continue }
                matches.append((score,name.unicodeScalars.count,id,name))
            }
        }
        return .object(["results": .array(matches.sorted(by: <).prefix(limit).map {
            .object(["symbol": .text($0.2), "name": .text($0.3)])
        })])
    }
}
