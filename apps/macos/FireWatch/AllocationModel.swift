import Foundation

struct AllocationModel {
    typealias Vector = [Double]
    typealias Matrix = [Vector]
    typealias Row = [String: JSONValue]
    static let invalid = APIError.http(status: 400, detail: "请核对标的、行情、权重及优化参数。")
    let symbols: [String]
    let dates: [String]
    let returns: Matrix
    let mu: Vector
    let cov: Matrix
    let rf: Double

    init(_ symbols: [String], series: Row, rate: Double) throws {
        guard (2...40).contains(symbols.count), rate.isFinite else { throw Self.invalid }
        self.symbols = symbols
        rf = rate
        let closes = try symbols.map { symbol -> [String: Double] in
            guard let bars = series[symbol]?.arrayValue else { throw Self.invalid }
            var values = [String: Double]()
            for bar in bars {
                guard let date = (bar["date"] ?? bar["time"])?.stringValue, date.count >= 10,
                      let n = bar["close"]?.doubleValue ?? bar["close"]?.stringValue.flatMap(Double.init),
                      n.isFinite && n > 0 else { continue }
                values[String(date.prefix(10))] = n
            }
            return values
        }
        let days = closes.dropFirst().reduce(Set(closes[0].keys)) { $0.intersection($1.keys) }.sorted()
        guard days.count >= 21 else { throw APIError.http(status: 400, detail: "共同交易日不足 21 天，无法计算协方差") }
        dates = Array(days.dropFirst())
        let rows = try zip(days, days.dropFirst()).map { before, after in
            try closes.map { values -> Double in
                guard let a = values[before], let b = values[after], (b/a).isFinite else { throw Self.invalid }
                return b/a - 1
            }
        }
        returns = rows
        let mean = symbols.indices.map { i in rows.reduce(0.0) { $0 + $1[i] } / Double(rows.count) }
        mu = mean.map { $0 * 252 }
        var cov = Matrix(repeating: Vector(repeating: 0, count: symbols.count), count: symbols.count)
        for i in symbols.indices {
            for j in 0...i {
                var sum = 0.0
                for row in rows { sum += (row[i] - mean[i]) * (row[j] - mean[j]) }
                let entry = sum / Double(rows.count - 1) * 252 + (i == j ? 1e-10 : 0)
                guard entry.isFinite else { throw Self.invalid }
                cov[i][j] = entry
                cov[j][i] = entry
            }
        }
        self.cov = cov
    }

    private func dot(_ a: Vector, _ b: Vector) -> Double {
        var sum = 0.0
        for i in a.indices { sum += a[i] * b[i] }
        return sum
    }

    private func product(_ w: Vector) -> Vector { cov.map { dot($0,w) } }

    // Project onto nonnegative weights whose sum is one.
    private func project(_ v: Vector) throws -> Vector {
        var sum = 0.0, shift = 0.0
        for (i,x) in v.sorted(by: >).enumerated() {
            sum += x
            let threshold = (sum-1) / Double(i+1)
            if x > threshold { shift = threshold }
        }
        let w = v.map { max(0,$0-shift) }
        guard abs(w.reduce(0,+)-1) < 1e-6 else { throw Self.invalid }
        return w
    }

    // Solve the regularized covariance system with partial pivoting.
    private func solve(_ matrix: Matrix, _ rhs: Vector) throws -> Vector {
        var rows = matrix, x = rhs
        for i in x.indices {
            guard let pivot = (i..<x.count).max(by: { abs(rows[$0][i]) < abs(rows[$1][i]) }),
                  abs(rows[pivot][i]) > 0 else { throw Self.invalid }
            rows.swapAt(i,pivot)
            x.swapAt(i,pivot)
            let scale = rows[i][i]
            for j in i..<x.count { rows[i][j] /= scale }
            x[i] /= scale
            for k in x.indices where k != i {
                let factor = rows[k][i]
                for j in i..<x.count { rows[k][j] -= factor * rows[i][j] }
                x[k] -= factor * x[i]
            }
        }
        guard x.allSatisfy(\.isFinite) else { throw Self.invalid }
        return x
    }

    private func sharpe(_ expected: Vector) throws -> Vector {
        var w = try project(expected)
        let excess = expected.map { $0 - rf }
        for _ in 0..<800 {
            try Task.checkCancellation()
            let marginal = product(w)
            let vol = sqrt(max(dot(w,marginal),1e-16))
            let ratio = dot(excess,w)/vol
            let gradient = w.indices.map { (excess[$0] - ratio * marginal[$0] / vol) / vol }
            let candidate = try project(w.indices.map { w[$0] + 0.15 * gradient[$0] })
            let next = (dot(expected,candidate)-rf) / sqrt(max(dot(candidate,product(candidate)),1e-16))
            if next >= ratio - 1e-9 { w = candidate }
            else { w = try project(w.indices.map { w[$0] - 0.05 * gradient[$0] }) }
        }
        return w
    }

    private func parity() throws -> Vector {
        let equal = 1.0 / Double(mu.count)
        var w = Vector(repeating: equal, count: mu.count)
        for _ in 0..<500 {
            try Task.checkCancellation()
            let prior = w
            for i in w.indices {
                let variance = cov[i][i]
                var c = 0.0
                for j in w.indices where i != j { c += cov[i][j] * w[j] }
                w[i] = (-c + sqrt(c*c + 4*variance*equal)) / (2*variance)
            }
            let total = w.reduce(0,+)
            guard total > 0, total.isFinite else { throw Self.invalid }
            w = w.map { $0 / total }
            if w.indices.allSatisfy({ abs(w[$0]-prior[$0]) < 1e-10 }) { break }
        }
        return w
    }

    private func posterior(_ body: JSONValue) throws -> Vector {
        let tau = body["tau"]?.doubleValue ?? 0.05
        let aversion = body["risk_aversion"]?.doubleValue ?? 2.5
        let market = try Self.weights(body["market_weights"], symbols: symbols)
        let total = market.values.reduce(0,+)
        guard tau > 0, aversion > 0, total.isFinite, let views = (body["views"] ?? .array([])).arrayValue else { throw Self.invalid }
        let w = symbols.map { total > 0 ? (market[$0] ?? 0)/total : 1.0/Double(symbols.count) }
        let prior = product(w).map { $0 * aversion }
        if views.isEmpty { return prior }
        // Multiply the posterior normal equations by tau * covariance to avoid two inversions.
        var a = mu.indices.map { i in mu.indices.map { i == $0 ? 1.0 : 0.0 } }
        var b = prior
        for view in views {
            guard let list = view["symbols"]?.arrayValue, !list.isEmpty, let weights = view["weights"]?.arrayValue,
                  weights.count == list.count, let expected = view["expected_return"]?.doubleValue, expected.isFinite,
                  let confidence = (view["confidence"] ?? .number(0.5)).doubleValue, confidence > 0, confidence <= 1 else { throw Self.invalid }
            var p = Vector(repeating: 0, count: mu.count)
            for (asset, weight) in zip(list,weights) {
                guard let name = asset.stringValue, let i = try symbols.firstIndex(of: MarketSymbol.normalize(name)),
                      let n = weight.doubleValue, n.isFinite else { throw Self.invalid }
                p[i] = n
            }
            let tp = product(p).map { $0 * tau }
            let omega = max(dot(p,tp),1e-10) * (1-confidence)/confidence
            if omega == 0 { continue } // Pseudoinverse of a zero diagonal entry is zero.
            for i in mu.indices {
                let ratio = tp[i]/omega
                b[i] += ratio * expected
                for j in mu.indices { a[i][j] += ratio * p[j] }
            }
        }
        return try solve(a,b)
    }

    func evaluate(_ method: String, body: JSONValue) throws -> (Vector, JSONValue, JSONValue) {
        let ones = Vector(repeating: 1.0, count: mu.count)
        let minimum = try solve(cov,ones).map { max(0,$0) }
        let low = try project(minimum.reduce(0,+) <= 1e-12 ? ones : minimum)
        let high = try sharpe(mu)
        let w: Vector
        switch method {
        case "min_variance": w = low
        case "max_sharpe": w = high
        case "kelly":
            let raw = try solve(cov, mu.map { $0-rf }).map { max(0,$0) }
            w = try raw.reduce(0,+) <= 1e-12 ? parity() : project(raw)
        case "risk_parity": w = try parity()
        case "black_litterman": w = try sharpe(posterior(body))
        default: throw Self.invalid
        }
        var points = [(Double,Double)]()
        for i in 0..<12 {
            let t = Double(i)/11
            let mixed = try project(mu.indices.map { (1-t)*low[$0] + t*high[$0] })
            points.append((sqrt(max(dot(mixed,product(mixed)),0)),dot(mu,mixed)))
        }
        let frontier = points.sorted { $0.0 < $1.0 }.map { pair in
            JSONValue.object(["expected_return": .number(pair.1), "volatility": .number(pair.0)])
        }
        return (w,metrics(w),.array(frontier))
    }

    private func metrics(_ w: Vector) -> JSONValue {
        let ret = dot(mu,w), marginal = product(w)
        let risk = dot(w,marginal), vol = sqrt(max(risk,0)), hhi = dot(w,w)
        let sigma = w.indices.map { sqrt(cov[$0][$0]) }
        let shares = w.indices.map { risk > 1e-16 ? w[$0]*marginal[$0]/risk : 1/Double(w.count) }
        let values = returns.map { dot($0,w) }.sorted()
        let offset = Double(values.count-1) * (1-0.95)
        let i = Int(offset)
        let cutoff = values[i] + (values[i+1]-values[i]) * (offset-Double(i))
        let tail = values.prefix { $0 <= cutoff }
        let loss = max(0,-cutoff), conditional = max(0,-tail.reduce(0,+)/Double(tail.count))
        let estimate: JSONValue = .object(["confidence": .number(0.95), "var_daily": .number(loss), "cvar_daily": .number(conditional),
                                          "var_annualized": .number(loss*sqrt(252)), "cvar_annualized": .number(conditional*sqrt(252))])
        return .object(["expected_return": .number(ret), "volatility": .number(vol),
                        "sharpe": vol > 1e-12 ? .number((ret-rf)/vol) : .null,
                        "diversification_ratio": vol > 1e-12 ? .number(dot(w,sigma)/vol) : .null,
                        "concentration_hhi": .number(hhi), "effective_bets": .number(1/hhi),
                        "max_weight": .number(w.max() ?? 0), "min_weight": .number(w.min() ?? 0),
                        "risk_contributions": .array(shares.map(JSONValue.number)), "var_cvar": estimate])
    }
}
