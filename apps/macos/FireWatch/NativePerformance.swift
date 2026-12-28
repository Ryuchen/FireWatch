import Foundation
import zlib

enum NativePerformance {
    typealias Row = [String: JSONValue]
    static func risk(_ body: JSONValue?, quick: Bool) throws -> JSONValue {
        let invalid = APIError.http(status: 422, detail: "请检查收益序列、年化周期与置信水平，至少需要两个波动不为零的有效收益。")
        let returns = body?["returns"]?.arrayValue?.compactMap(\.doubleValue).filter(\.isFinite) ?? []
        guard returns.count >= 2, let periods = (body?["periods_per_year"] ?? .number(252)).intValue, periods >= 0,
              let rate = (quick ? JSONValue.number(0) : body?["risk_free"] ?? .number(0)).doubleValue, rate.isFinite,
              let confidence = (body?["confidence"] ?? .number(0.95)).doubleValue, confidence > 0, confidence < 1 else { throw invalid }
        let count = Double(returns.count)
        let mean = returns.reduce(0, +) / count
        let deviation = sqrt(returns.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / (count - 1))
        guard deviation.isFinite, deviation > 0 else { throw invalid }
        let sharpe = (mean - rate) / deviation
        var equity = 1.0, peak = 1.0, drawdown = 0.0
        var wins = 0.0, losses = 0.0, gain = 0.0, loss = 0.0
        for value in returns {
            equity *= 1 + value
            guard equity.isFinite, equity > 0 else { throw invalid }
            peak = max(equity, peak)
            drawdown = max(drawdown, (peak - equity) / peak)
            if value > rate { wins += 1; gain += value - rate }
            if value < rate { losses += 1; loss += rate - value }
        }
        var kelly = 0.0
        if wins > 0 && losses > 0 {
            let p = wins / (wins + losses), b = (gain / wins) / (loss / losses)
            kelly = p - (1 - p) / b
        }
        var result: Row = ["sharpe": .number(sharpe), "max_drawdown": .number(drawdown),
                           "kelly_fraction": .number(kelly), "source": .text("qtmath")]
        let annual = Double(max(1, periods))
        if quick {
            let t = sharpe * sqrt(count)
            result["t_stat"] = .number(t)
            result["verdict"] = .text(sharpe <= 0 ? "no evidence of edge" : t >= 2 ? "edge looks real" : "promising but unproven")
            result["required_years"] = sharpe > 0 ? .number(pow(1.96 / sharpe, 2) / annual) : .null
        } else {
            // Invert the normal CDF on its smaller tail to preserve precision near 1.
            let tail = min(confidence, 1 - confidence)
            var low = 0.0, high = 40.0
            for _ in 0..<64 {
                let mid = (low + high) / 2
                if erfc(mid / sqrt(2.0)) * 0.5 > tail { low = mid } else { high = mid }
            }
            let z = confidence < 0.5 ? -high : high
            result["var"] = .number(z * deviation)
            result["expected_shortfall"] = .number(deviation * exp(-0.5 * z * z) / sqrt(2 * Double.pi) / (1 - confidence))
            result["annualized_sharpe"] = .number(sharpe * sqrt(annual))
            result["volatility_annualized"] = .number(deviation * sqrt(annual))
            result["mean_return"] = .number(mean)
            result["sample_count"] = .number(count)
            result["source_url"] = .text("https://github.com/51bodila/quant-trading-math")
        }
        guard result.values.compactMap(\.doubleValue).allSatisfy(\.isFinite) else { throw invalid }
        return .object(result)
    }

    private struct Day: Decodable {
        let date: String
        let equity, market_value: Double
    }
    private struct Fill: Decodable {
        let date, symbol, side: String
        let amount: Double
        let realized: Double?
    }
    private struct Arm: Decodable {
        struct Stats: Decodable { let open_positions: Int? }
        let id: String
        let daily: [Day]
        let fills: [Fill]
        let stats: Stats
    }
    private struct History: Decodable {
        struct Benchmark: Decodable { let date: String; let close: Double }
        struct Window: Decodable { let training_sessions: Int }
        let capital: Double
        let benchmark: [Benchmark]
        let sessions: [String]
        let walk_forward: Window?
    }

    static func unpack(_ bytes: Data) throws -> Data {
        guard !bytes.isEmpty, bytes.count < 128 * 1024 * 1024 else { throw APIError.invalidResponse }
        var stream = z_stream()
        guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw APIError.invalidResponse }
        defer { inflateEnd(&stream) }
        var output = Data()
        try bytes.withUnsafeBytes { raw in
            stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = UInt32(raw.count)
            var block = [UInt8](repeating: 0, count: 65536)
            while true {
                try Task.checkCancellation()
                let status = block.withUnsafeMutableBufferPointer { buffer in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = UInt32(buffer.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                guard status == Z_OK || status == Z_STREAM_END, output.count < 256 * 1024 * 1024 else {
                    throw APIError.invalidResponse
                }
                output.append(contentsOf: block.prefix(block.count - Int(stream.avail_out)))
                if status == Z_STREAM_END {
                    guard stream.avail_in == 0 else { throw APIError.invalidResponse }
                    break
                }
            }
        }
        return output
    }

    static func detail(input: Data, archived: Data) throws -> JSONValue {
        let decoder = JSONDecoder()
        let history = try decoder.decode(History.self, from: unpack(input))
        var report = try decoder.decode(Row.self, from: unpack(archived))
        func analyze(_ variants: [JSONValue], start: Int) throws -> JSONValue {
            guard (0..<history.sessions.count).contains(start) else { throw APIError.invalidResponse }
            let sessions = Array(history.sessions.dropFirst(start))
            var results = Row()
            for value in variants {
                try Task.checkCancellation()
                let arm = try decoder.decode(Arm.self, from: JSONEncoder().encode(value))
                results[arm.id] = try analyzeArm(arm, history: history, sessions: sessions)
            }
            return .object(results)
        }
        guard let variants = report["variants"]?.arrayValue else { throw APIError.invalidResponse }
        var stats: Row = ["version": .number(1), "assumptions": .object(["annualization_sessions": .number(252),
            "risk_free_rate": .number(0), "var_confidence": .number(0.95)]), "variants": try analyze(variants, start: 0)]
        if let walk = report["walk_forward"], walk != .null {
            guard let selected = walk["selected"], let alternatives = walk["alternatives"]?.arrayValue,
                  let start = history.walk_forward?.training_sessions else { throw APIError.invalidResponse }
            stats["walk_forward"] = try analyze([selected] + alternatives, start: start)
        }
        report["performance"] = .object(stats)
        if report["walk_forward"] == nil { report["walk_forward"] = .null }
        return .object(report)
    }

    private static func mean(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        var sum = 0.0, correction = 0.0
        for value in values {
            let adjusted = value - correction
            let next = sum + adjusted
            correction = (next - sum) - adjusted
            sum = next
        }
        return sum / Double(values.count)
    }

    private static func variance(_ values: [Double]) -> Double? {
        guard values.count > 1, let avg = mean(values) else { return nil }
        return values.reduce(0) { $0 + ($1 - avg) * ($1 - avg) } / Double(values.count - 1)
    }

    private static func n(_ value: Double?, _ scale: Double = 1) -> JSONValue {
        guard let value, (value * scale).isFinite else { return .null }
        return .number(value * scale)
    }

    private static func ratio(_ value: Double?, _ by: Double?) -> Double? {
        guard let value, let by, by != 0, (value / by).isFinite else { return nil }
        return value / by
    }

    private static func trades(_ arm: Arm, sessions: [String]) -> Row {
        let indexes = Dictionary(sessions.enumerated().map { ($1, $0) }, uniquingKeysWith: { _, last in last })
        var opens = [String: [String]](), closed = [Double](), holding = [Double]()
        for fill in arm.fills {
            if fill.side == "buy" { opens[fill.symbol, default: []].append(fill.date) }
            else if let first = opens[fill.symbol]?.first {
                opens[fill.symbol]?.removeFirst()
                closed.append(fill.realized ?? 0)
                if let a = indexes[first], let b = indexes[fill.date] { holding.append(Double(b - a)) }
            }
        }
        let wins = closed.filter { $0 > 0 }, losses = closed.filter { $0 < 0 }
        return ["closed": n(Double(closed.count)), "open": n(Double(arm.stats.open_positions ?? 0)),
                "win_rate_pct": n(ratio(Double(wins.count), Double(closed.count)), 100),
                "payoff_ratio": n(ratio(mean(wins), mean(losses).map(abs))),
                "profit_factor": n(ratio(wins.reduce(0,+), abs(losses.reduce(0,+)))),
                "expectancy_cents": n(mean(closed)), "average_win_cents": n(mean(wins)), "average_loss_cents": n(mean(losses)),
                "average_holding_sessions": n(mean(holding))]
    }

    private static func analyzeArm(_ arm: Arm, history: History, sessions: [String]) throws -> JSONValue {
        let capital = history.capital, rows = arm.daily
        guard let first = sessions.first else { throw APIError.invalidResponse }
        let closes = Dictionary(history.benchmark.map { ($0.date, $0.close) }, uniquingKeysWith: { _, last in last })
        let dates = closes.keys.sorted()
        let opening = dates.last(where: { $0 < first }).flatMap { closes[$0] }.flatMap { $0 > 0 ? $0 : nil }
        var changes = [String: Double]()
        for (a,b) in zip(dates, dates.dropFirst()) {
            if let prev = closes[a], let next = closes[b], min(prev,next) > 0 { changes[b] = next / prev - 1 }
        }
        let benchmark = sessions.compactMap { changes[$0] }
        var series = [JSONValue](), periods = [String: Double](), valid = [Double](), exposures = [Double]()
        var previous = capital, peak = capital, peakIndex = -1, troughIndex = -1
        var episodes = [Row]()
        func finish(_ end: Int?) {
            let duration = (end ?? rows.count) - peakIndex
            episodes.append(["peak_day": peakIndex < 0 ? .null : .text(rows[peakIndex].date),
                             "trough_day": .text(rows[troughIndex].date), "recovery_day": end.map { .text(rows[$0].date) } ?? .null,
                             "depth_pct": n(ratio(peak - rows[troughIndex].equity, peak), 100),
                             "duration_sessions": n(Double(duration)), "recovery_sessions": n(end.map { Double($0 - troughIndex) })])
        }
        for (i,row) in rows.enumerated() {
            let equity = row.equity
            if equity >= peak {
                if troughIndex >= 0 { finish(i); troughIndex = -1 }
                peak = equity
                peakIndex = i
            } else if troughIndex < 0 || equity < rows[troughIndex].equity { troughIndex = i }
            let change = previous > 0 ? equity / previous - 1 : nil
            let month = String(row.date.prefix(7))
            periods[month, default: 1] *= 1 + (change ?? 0)
            if let change { valid.append(change) }
            let exposure = equity > 0 ? row.market_value / equity * 100 : nil
            if let exposure { exposures.append(exposure) }
            let benchmarkReturn = opening != nil && i < sessions.count ? changes[sessions[i]] : nil
            let item: Row = ["date": .text(row.date), "equity": n(equity), "return_pct": n(change, 100),
                             "strategy_index": n(capital > 0 ? equity / capital : nil, 100),
                             "drawdown_pct": n(peak > 0 ? (peak - equity) / peak : nil, 100),
                             "exposure_pct": n(exposure), "benchmark_return_pct": n(benchmarkReturn, 100),
                             "benchmark_index": n(ratio(closes[row.date], opening), 100)]
            series.append(.object(item))
            previous = equity
        }
        if troughIndex >= 0 { finish(nil) }
        episodes.sort { a,b in
            for key in ["depth_pct","duration_sessions"] {
                let x = a[key]?.doubleValue ?? 0, y = b[key]?.doubleValue ?? 0
                if x != y { return x > y }
            }
            return (a["trough_day"]?.stringValue ?? "") < (b["trough_day"]?.stringValue ?? "")
        }
        let worst = Array(episodes.prefix(5))
        let drawdown = worst.first?["depth_pct"]?.doubleValue ?? 0
        let duration = worst.compactMap { $0["duration_sessions"]?.intValue }.max() ?? 0
        let scale = sqrt(252.0), avg = mean(valid), sd = variance(valid).map(sqrt)
        let downside = mean(valid.map { min(0, $0) * min(0, $0) }).map(sqrt)
        let total = rows.last.flatMap { capital > 0 ? $0.equity / capital - 1 : nil }
        let annual = total.flatMap { $0 > -1 && !valid.isEmpty ? pow(1 + $0, 252 / Double(valid.count)) - 1 : nil }
        let avgEquity = mean(rows.map(\.equity))
        let amounts = arm.fills.reduce(0.0) { $0 + $1.amount }
        var summary: Row = ["total_return_pct": n(total,100), "annualized_return_pct": n(annual,100),
            "annualized_volatility_pct": n(sd,scale * 100), "sharpe": n(ratio(avg,sd),scale), "sortino": n(ratio(avg,downside),scale),
            "calmar": n(ratio(annual.map { $0 * 100 },drawdown)), "max_drawdown_pct": n(drawdown),
            "max_drawdown_duration_sessions": n(Double(duration)), "average_exposure_pct": n(mean(exposures)),
            "positive_day_pct": n(ratio(Double(valid.filter { $0 > 0 }.count), Double(valid.count)),100),
            "one_sided_turnover_pct": n(ratio(amounts / 2, avgEquity),100),
            "benchmark_total_return_pct": n(series.last?["benchmark_index"]?.doubleValue.map { $0 - 100 })]
        var beta, alpha, tracking, information, risk, conditional: Double?
        if opening != nil, valid.count == rows.count, valid.count == sessions.count, benchmark.count == sessions.count,
           valid.count >= 2, let avg, let reference = mean(benchmark) {
            let pairs = zip(valid,benchmark)
            let cov = pairs.reduce(0.0) { $0 + ($1.0 - avg) * ($1.1 - reference) } / Double(valid.count - 1)
            beta = ratio(cov,variance(benchmark))
            alpha = beta.map { (avg - $0 * reference) * 252 }
            let active = pairs.map { $0 - $1 }
            let spread = variance(active).map(sqrt)
            tracking = spread.map { $0 * scale }
            information = ratio(mean(active),spread).map { $0 * scale }
        }
        if valid.count >= 20 {
            let sorted = valid.sorted()
            let last = max(0, Int(ceil((1 - 0.95) * Double(sorted.count))) - 1)
            risk = max(0,-sorted[last])
            conditional = mean(Array(sorted[...last])).map { max(0,-$0) }
        }
        summary["beta"] = n(beta)
        summary["alpha_annualized_pct"] = n(alpha,100)
        summary["tracking_error_pct"] = n(tracking,100)
        summary["information_ratio"] = n(information)
        summary["var_95_pct"] = n(risk,100)
        summary["cvar_95_pct"] = n(conditional,100)
        let stats = trades(arm, sessions: sessions)
        var unavailable = Row()
        for (keys, reason) in [(["sharpe","sortino"],"收益序列没有可计算的非零离散度"), (["calmar"],"最大回撤为零或年化收益不可用"),
            (["var_95_pct","cvar_95_pct"],"至少需要 20 个日收益样本"), (["beta","alpha_annualized_pct"],"基准日期不完整或基准收益方差为零"),
            (["information_ratio"],"基准日期不完整或超额收益离散度为零"),
            (["win_rate_pct","payoff_ratio","profit_factor","expectancy_cents","average_holding_sessions"],"没有足够的已平仓盈利与亏损回合")] {
            for key in keys where (summary[key] ?? stats[key]) == .null { unavailable[key] = .text(reason) }
        }
        let monthly = periods.sorted { $0.key < $1.key }.map { month, value in
            JSONValue.object(["month": .text(month), "return_pct": n(((value - 1) * 1e10).rounded(.toNearestOrEven) / 1e8)])
        }
        return .object(["version": .number(1), "summary": .object(summary), "trades": .object(stats),
                        "series": .array(series), "monthly": .array(monthly), "drawdowns": .array(worst.map(JSONValue.object)),
                        "unavailable": .object(unavailable)])
    }
}
