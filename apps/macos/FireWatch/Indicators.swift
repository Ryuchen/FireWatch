import Foundation

struct StudyLine: Identifiable, Equatable {
    let label: String
    let values: [Double?]
    var id: String { label }
}

struct StudyResult: Equatable {
    let lines: [StudyLine]
    let bars: StudyLine?
    let bounds: ClosedRange<Double>?
    let levels: [Double]
}

enum PriceStudy: String, CaseIterable, Identifiable {
    case none, ma, ema, boll
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "无"
        case .ma: return "MA"
        case .ema: return "EMA"
        case .boll: return "BOLL"
        }
    }
}

enum LowerStudy: String, CaseIterable, Identifiable {
    case none, macd, rsi, kdj
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "无"
        case .macd: return "MACD"
        case .rsi: return "RSI"
        case .kdj: return "KDJ"
        }
    }
}

enum Indicators {
    static func sma(_ values: [Double], span: Int) -> [Double?] {
        guard span > 0 else { return values.map { _ in nil } }
        var result: [Double?] = []
        var seed: Double = 0
        for (index, value) in values.enumerated() {
            if !value.isFinite { seed = 0; result.append(nil); continue }
            seed += value
            if index < span - 1 { result.append(nil); continue }
            if index >= span { seed -= values[index - span] }
            result.append(seed / Double(span))
        }
        return result
    }

    static func ema(_ values: [Double], span: Int) -> [Double?] {
        guard span > 0 else { return values.map { _ in nil } }
        let alpha = 2.0 / (Double(span) + 1)
        var result: [Double?] = []
        var count = 0
        var seed: Double = 0
        var current: Double?
        for value in values {
            if !value.isFinite { count = 0; seed = 0; current = nil; result.append(nil); continue }
            if count < span - 1 { seed += value; count += 1; result.append(nil); continue }
            if count == span - 1 { seed += value; current = seed / Double(span); count += 1 }
            else if let last = current { current = last + (value - last) * alpha }
            result.append(current)
        }
        return result
    }

    static func priceStudy(bars: [Bar], kind: PriceStudy) -> [StudyLine] {
        let closes = bars.map(\.close)
        switch kind {
        case .none: return []
        case .ma:
            return [5, 10, 20].map { span in
                StudyLine(label: "MA\(span)", values: sma(closes, span: span))
            }
        case .ema:
            return [12, 26].map { span in
                StudyLine(label: "EMA\(span)", values: ema(closes, span: span))
            }
        case .boll:
            let mean = sma(closes, span: 20)
            let bands = mean.enumerated().map { index, value -> Double? in
                guard let value, index >= 19 else { return nil }
                let sample = closes[(index - 19)...index]
                let variance = sample.reduce(0) { $0 + ($1 - value) * ($1 - value) } / 20
                return sqrt(variance) * 2
            }
            let upper = zip(mean, bands).map { a, b -> Double? in
                guard let a, let b else { return nil }
                return a + b
            }
            let lower = zip(mean, bands).map { a, b -> Double? in
                guard let a, let b else { return nil }
                return a - b
            }
            return [
                StudyLine(label: "BOLL中轨", values: mean),
                StudyLine(label: "上轨", values: upper),
                StudyLine(label: "下轨", values: lower),
            ]
        }
    }

    static func macd(bars: [Bar]) -> StudyResult {
        let closes = bars.map(\.close)
        let dif = zip(ema(closes, span: 12), ema(closes, span: 26)).map { a, b -> Double? in
            guard let a, let b else { return nil }
            return a - b
        }
        let dea = ema(dif.compactMap { $0 }, span: 9)
        let barsValue = zip(dif, dea).map { a, b -> Double? in
            guard let a, let b else { return nil }
            return (a - b) * 2
        }
        return StudyResult(
            lines: [StudyLine(label: "DIF", values: dif), StudyLine(label: "DEA", values: dea)],
            bars: StudyLine(label: "MACD", values: barsValue),
            bounds: nil,
            levels: [0]
        )
    }

    static func rsi(bars: [Bar], spans: [Int] = [6, 12, 24]) -> StudyResult {
        let closes = bars.map(\.close)
        let changes = closes.enumerated().map { index, value -> Double? in
            guard index > 0 else { return nil }
            return value - closes[index - 1]
        }
        let gains = changes.map { $0.map { max($0, 0) } }
        let losses = changes.map { $0.map { max(-$0, 0) } }
        let lines = spans.map { span -> StudyLine in
            let up = wilder(gains, span: span)
            let down = wilder(losses, span: span)
            let values = zip(up, down).map { gain, loss -> Double? in
                guard let gain, let loss else { return nil }
                let sum = gain + loss
                return sum == 0 ? 50 : gain / sum * 100
            }
            return StudyLine(label: "RSI\(span)", values: values)
        }
        return StudyResult(lines: lines, bars: nil, bounds: 0...100, levels: [30, 70])
    }

    static func kdj(bars: [Bar]) -> StudyResult {
        let rsv = bars.enumerated().map { index, bar -> Double? in
            guard index >= 8 else { return nil }
            let sample = bars[(index - 8)...index]
            let high = sample.map(\.high).max() ?? bar.high
            let low = sample.map(\.low).min() ?? bar.low
            return high == low ? 50 : (bar.close - low) / (high - low) * 100
        }
        var k: Double = 50
        var d: Double = 50
        var points: [(k: Double, d: Double, j: Double)?] = []
        for value in rsv {
            guard let value else { points.append(nil); continue }
            k = (2 * k + value) / 3
            d = (2 * d + k) / 3
            points.append((k: k, d: d, j: 3 * k - 2 * d))
        }
        return StudyResult(
            lines: [
                StudyLine(label: "K", values: points.map { $0?.k }),
                StudyLine(label: "D", values: points.map { $0?.d }),
                StudyLine(label: "J", values: points.map { $0?.j }),
            ],
            bars: nil,
            bounds: 0...100,
            levels: [20, 80]
        )
    }

    static func wilder(_ values: [Double?], span: Int) -> [Double?] {
        guard span > 0 else { return values.map { _ in nil } }
        let alpha = 1.0 / Double(span)
        var result: [Double?] = []
        var count = 0
        var seed: Double = 0
        var current: Double?
        for value in values {
            guard let value, value.isFinite else { count = 0; seed = 0; current = nil; result.append(nil); continue }
            if count < span - 1 { seed += value; count += 1; result.append(nil); continue }
            if count == span - 1 { seed += value; current = seed / Double(span); count += 1 }
            else if let last = current { current = last + (value - last) * alpha }
            result.append(current)
        }
        return result
    }

    static func lowerStudy(bars: [Bar], kind: LowerStudy) -> StudyResult {
        switch kind {
        case .none: return StudyResult(lines: [], bars: nil, bounds: nil, levels: [])
        case .macd: return macd(bars: bars)
        case .rsi: return rsi(bars: bars)
        case .kdj: return kdj(bars: bars)
        }
    }
}
