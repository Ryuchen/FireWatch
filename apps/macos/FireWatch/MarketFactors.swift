import Foundation

extension Indicators {
    /// Same completed daily bars, window and evidence as the research engine.
    static func snapshot(series: JSONValue) throws -> JSONValue {
        guard let rows = series["rows"]?.arrayValue else { throw APIError.invalidResponse }
        let bars = try rows.suffix(260).map { row in
            guard let bar = Bar(value: row), row["volume"]?.doubleValue != nil else { throw APIError.invalidResponse }
            return bar
        }
        var report = ["symbol": series["symbol"] ?? .null, "source": series["source"] ?? .null,
                      "adjustment": series["adjustment"] ?? .null, "stale": series["stale"] ?? .null]
        report["as_of"] = bars.last.map { .text($0.time) } ?? .null
        report["factors"] = .object(snapshot(bars: bars))
        return .object(report)
    }

    static func snapshot(bars: [Bar], parameters: JSONValue? = nil) -> [String: JSONValue] {
        guard let last = bars.last else { return [:] }
        func number(_ n: Double?) -> JSONValue { n.map(JSONValue.number) ?? .null }
        func roc(_ days: Int) -> JSONValue {
            guard bars.count > days, bars[bars.count - 1 - days].close > 0 else { return .null }
            return .number((last.close / bars[bars.count - 1 - days].close - 1) * 100)
        }
        func mean(_ n: Int) -> Double? {
            guard bars.count >= n else { return nil }
            return bars.suffix(n).reduce(0) { $0 + $1.close } / Double(n)
        }
        let close = bars.map(\.close)
        let a = mean(5), b = mean(10), c = mean(20)
        let bullish: Bool
        if let a, let b, let c { bullish = last.close > a && a > b && b > c } else { bullish = false }
        let signal = macd(bars: bars, fast: parameters?["fast"]?.intValue ?? 12, slow: parameters?["slow"]?.intValue ?? 26)
        let dif = signal.lines[0].values
        let previous = number(dif.dropLast().last ?? nil)
        let strength = number(rsi(bars: bars, spans: [14]).lines[0].values.last ?? nil)
        // Historical research snapshots update K and D simultaneously. Charts use the new K.
        let k = kdj(bars: bars, usePreviousK: true).lines
        let period = parameters?["period"]?.intValue
        let band = period ?? 20
        let multiple = parameters?["multiple"]?.doubleValue ?? 2
        let middle = mean(band)
        let distance = middle.map { center in
            multiple * sqrt(close.suffix(band).reduce(0) { $0 + ($1 - center) * ($1 - center) } / Double(band))
        }
        let upper = middle.flatMap { m in distance.map { m + $0 } }
        let lower = middle.flatMap { m in distance.map { m - $0 } }
        var width = JSONValue.null
        if let upper, let lower, let c = middle, c != 0 { width = .number((upper - lower) / c * 100) }
        let range = atr(bars: bars).lines[0].values.last ?? nil
        let volume = obv(bars: bars).lines[0].values
        var delta = JSONValue.null
        if let current = volume.last ?? nil, let old = volume.dropLast(5).last ?? nil { delta = .number(current - old) }
        let prior = bars.dropLast().suffix(20)
        let sum = prior.reduce(0) { $0 + $1.volume }
        return [
            "date": .text(last.time), "close": .number(last.close), "current_index": .number(Double(bars.count - 1)),
            "ma5": number(a), "ma10": number(b), "ma20": number(c), "ma_bullish": .bool(bullish),
            "ema12": number(ema(close, span: 12).last ?? nil), "ema26": number(ema(close, span: 26).last ?? nil),
            "macd_dif": number(dif.last ?? nil), "macd_dea": number(signal.lines[1].values.last ?? nil),
            "macd_hist": number(signal.bars?.values.last ?? nil), "previous_macd_dif": previous,
            "strategy_macd_dif": number(dif.last ?? nil), "previous_strategy_macd_dif": previous,
            "roc5": roc(5), "roc20": roc(20), "rsi14": strength, "strategy_rsi": period.map { number(rsi(bars: bars, spans: [$0]).lines[0].values.last ?? nil) } ?? strength,
            "kdj_k": number(k[0].values.last ?? nil), "kdj_d": number(k[1].values.last ?? nil),
            "kdj_j": number(k[2].values.last ?? nil), "wr14": number(wr(bars: bars).lines[0].values.last ?? nil),
            "cci14": number(cci(bars: bars).lines[0].values.last ?? nil),
            "boll_middle": number(middle), "boll_upper": number(upper), "boll_lower": number(lower),
            "strategy_boll_middle": number(middle), "strategy_boll_lower": number(lower), "boll_width_pct": width,
            "atr14": number(range), "atr14_pct": last.close > 0 ? number(range.map { $0 / last.close * 100 }) : .null,
            "adx14": number(dmi(bars: bars).lines[2].values.last ?? nil),
            "rvol20": prior.count == 20 && sum > 0 ? .number(last.volume / (sum / 20)) : .null,
            "obv": number(volume.last ?? nil), "obv_delta5": delta
        ]
    }
}
