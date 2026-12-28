import Foundation

struct NativeSeries: Sendable {
    typealias Row = [String: JSONValue]
    let symbol: String
    let period: String
    let basis: String
    let code: String
    let zone: TimeZone
    let mainland: Bool
    let closeMinute: Int
    var usesYahoo:Bool { !mainland && symbol.contains(".") && !symbol.hasSuffix(".HK") }

    init?(_ path: String) {
        guard path.hasPrefix("/api/market/series?"), let url = URLComponents(string: path),
              let fields = url.queryItems, fields.allSatisfy({ ["symbol", "period", "adjustment"].contains($0.name) }) else { return nil }
        func get(_ name: String) -> String? { fields.first { $0.name == name }?.value }
        guard let symbol = try? MarketSymbol.normalize(get("symbol") ?? ""), !symbol.contains(":") else { return nil }
        self.code = MarketSymbol.tencentCode(symbol) ?? symbol
        self.symbol = symbol
        period = get("period") ?? "day"
        basis = get("adjustment") ?? "qfq"
        guard ["line","line5","day","week","month","m15","m30","m60"].contains(period), ["raw","qfq"].contains(basis) else { return nil }
        mainland = symbol.wholeMatch(of: /(?:sh|sz|bj)[0-9]{6}/) != nil
        if mainland {
            zone = NativeStrategy.zone
            closeMinute = 900
        } else if symbol.hasSuffix(".HK"), let hk = TimeZone(identifier: "Asia/Hong_Kong") {
            zone = hk
            closeMinute = 970
        } else if symbol.contains(".") {
            let market = symbol.split(separator:".").last
            let sg = market == "SI" || market == "SG"
            let jp = market == "T" || market == "JP"
            guard let local = TimeZone(identifier:sg ? "Asia/Singapore" : jp ? "Asia/Tokyo":"Asia/Seoul") else { return nil }
            zone = local
            closeMinute = sg ? 1020 : 930
        } else if !symbol.contains("."), let ny = TimeZone(identifier: "America/New_York") {
            zone = ny
            closeMinute = 960
        } else { return nil }
    }

    var daily: Bool { ["day", "week", "month"].contains(period) }
    var address: String? {
        if usesYahoo { return yahooAddress }
        if period == "line" || period == "line5" {
            let kind = period == "line5" ? "day" : "minute"
            return "https://web.ifzq.gtimg.cn/appstock/app/\(kind)/query?code=\(code)"
        }
        if daily {
            let kind = code.hasPrefix("us") ? "usfqkline" : "fqkline"
            return "https://web.ifzq.gtimg.cn/appstock/app/\(kind)/get?param=\(code),day,,,540,\(basis == "qfq" ? "qfq" : "bfq")"
        }
        return mainland ? "https://ifzq.gtimg.cn/appstock/app/kline/mkline?param=\(code),\(period),,320" : nil
    }

    private func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = format
        return f
    }

    func latest(_ now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let hm = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        let day = hm < closeMinute ? calendar.startOfDay(for: now).addingTimeInterval(-1) : now
        return day.ISO8601Format(.init(timeZone: zone).year().month().day())
    }

    private static func number(_ value: JSONValue) -> Double? {
        guard let n = value.doubleValue ?? value.stringValue.flatMap(Double.init), n.isFinite else { return nil }
        return n
    }

    private func line(_ node: JSONValue, cutoff: Date) throws -> JSONValue {
        let quote = node["qt"]?[code]?.arrayValue ?? []
        let previous = quote.count > 4 ? Self.number(quote[4]) : nil
        let days: [JSONValue]
        if period == "line5" {
            days = node["data"]?.arrayValue ?? node["data"]?.objectValue?.map { .object(["date": .text($0.key), "data": $0.value]) } ?? []
        } else { days = [node["data"] ?? .null] }
        let input = formatter("yyyyMMddHHmm"), output = formatter("yyyy-MM-dd'T'HH:mmxxx")
        var points = [Date: (Double, Double, Double?)]()
        for entry in days {
            var day = entry["date"]?.stringValue ?? ""
            if day.isEmpty, quote.count > 30, let stamp = quote[30].stringValue {
                day = stamp.prefix(10).replacingOccurrences(of: "-", with: "")
            }
            guard day.wholeMatch(of: /[0-9]{8}/) != nil else { continue }
            for item in entry["data"]?.arrayValue ?? [] {
                guard let parts = item.stringValue?.split(whereSeparator: \.isWhitespace), parts.count >= 3,
                      parts[0].wholeMatch(of: /(?:[01][0-9]|2[0-3])[0-5][0-9]/) != nil,
                      let price = Double(parts[1]), price.isFinite, price > 0,
                      let volume = Double(parts[2]), volume.isFinite, volume >= 0, volume < 1e25,
                      let time = input.date(from: day + parts[0]), time <= cutoff else { continue }
                if mainland && !(("0930"..."1130").contains(String(parts[0])) || ("1300"..."1500").contains(String(parts[0]))) { continue }
                points[time] = (price, volume, parts.count >= 4 ? Double(parts[3]) : nil)
            }
        }
        var totals = [String: Double]()
        let unit = mainland && !symbol.hasPrefix("sh688") && !symbol.hasPrefix("sh689") ? 100.0 : 1.0
        let rows: [Row] = points.sorted { $0.key < $1.key }.map { date, point in
            let (price, total, amount) = point
            let stamp = output.string(from: date), day = String(stamp.prefix(10))
            let prior = totals.updateValue(total, forKey: day) ?? 0
            var row: Row = ["time": .text(stamp), "close": .number(price), "avg_price": .null,
                            "volume": total >= prior ? .number((total - prior) * unit) : .null]
            if let amount, amount != 0, total > 0 {
                let avg = amount / (total * unit)
                if avg.isFinite { row["avg_price"] = .number(avg) }
            }
            if period == "line5" { row["trading_date"] = .text(day) }
            return row
        }
        return try result(rows, actual: "raw", source: address, previous: previous.flatMap { $0 > 0 ? $0 : nil })
    }

    func parse(_ data: Data, workspace: NativeWorkspace, cutoff: Date, window:ClosedRange<String>? = nil) throws -> JSONValue {
        guard let node = try JSONDecoder().decode(JSONValue.self, from: data)["data"]?[code] else { throw APIError.invalidResponse }
        if period == "line" || period == "line5" { return try line(node, cutoff: cutoff) }
        let adjusted = daily && node["qfqday"]?.arrayValue?.isEmpty == false
        let actual = adjusted ? "qfq" : "raw"
        if window != nil && (period != "day" || actual != basis) { throw APIError.invalidResponse }
        let field = daily ? (adjusted ? "qfqday" : "day") : period
        guard let values = node[field]?.arrayValue, values.count <= 5000 else { throw APIError.invalidResponse }
        let input = formatter(daily ? "yyyy-MM-dd" : "yyyyMMddHHmm")
        let output = formatter("yyyy-MM-dd'T'HH:mmxxx")
        var last = latest(cutoff)
        if daily, mainland, let quote = node["qt"]?[code]?.arrayValue, quote.count > 30 {
            let parser = formatter("yyyyMMddHHmmss")
            guard let stamp = quote[30].stringValue, let reported = parser.date(from:stamp),
                  parser.string(from:reported) == stamp else { throw APIError.invalidResponse }
            last = min(last,latest(reported))
        }
        var rows = [String: Row]()
        for value in values {
            guard let fields = value.arrayValue, fields.count >= 6, let stamp = fields[0].stringValue,
                  let date = input.date(from: stamp), input.string(from: date) == stamp,
                  daily ? stamp <= last : date <= cutoff, window?.contains(stamp) ?? true,
                  let open = Self.number(fields[1]), let close = Self.number(fields[2]),
                  let high = Self.number(fields[3]), let low = Self.number(fields[4]),
                  let volume = Self.number(fields[5]), volume >= 0, volume < 1e25,
                  low > 0, low <= min(open,close), high >= max(open,close) else { continue }
            let key = daily ? stamp : output.string(from: date)
            rows[key] = ["time": .text(key), "open": .number(open), "close": .number(close), "high": .number(high),
                         "low": .number(low), "volume": .number(volume * (mainland ? 100 : 1))]
        }
        guard !rows.isEmpty, !(window == nil && daily && mainland && !adjusted && rows.count == 1) else { throw APIError.invalidResponse }
        if daily { return try merged(rows, actual: actual, workspace: workspace, cutoff: cutoff) }
        return try result(rows.sorted { $0.key < $1.key }.map(\.value), actual: actual, source: address)
    }

    func cached(_ workspace: NativeWorkspace, cutoff: Date) throws -> JSONValue? {
        guard daily else { return nil }
        for requested in (basis == "qfq" && (mainland || MarketSymbol.isIndex(symbol)) ? ["qfq", "raw"] : [basis]) {
            do { return try merged([:], actual: requested, workspace: workspace, cutoff: cutoff) }
            catch APIError.offline { continue }
        }
        return nil
    }

    var yahooAddress:String? {
        guard !mainland, let ref = try? NativeAsset(symbol,catalog:[:]) else { return nil }
        return ref.chartAddress(period:daily ? "day":period)
    }

    func importChart(_ chart:JSONValue, workspace:NativeWorkspace, cutoff:Date) throws -> JSONValue {
        guard let input = chart["rows"]?.arrayValue, !input.isEmpty, chart["symbol"] == .text(symbol),
              let actual = chart["adjustment"]?.stringValue else { throw APIError.invalidResponse }
        if !MarketSymbol.isIndex(symbol) {
            guard chart["currency"] == .text(try MarketSymbol.tradingCurrency(symbol)) else { throw APIError.invalidResponse }
        }
        guard daily else { return chart }
        let last = latest(cutoff)
        var fresh = [String:Row]()
        for item in input {
            guard let row = item.objectValue, let stamp = item["time"]?.stringValue, stamp <= last,
                  let volume = item["volume"]?.doubleValue, volume >= 0, volume < 1e25 else { continue }
            fresh[stamp] = row
        }
        guard !fresh.isEmpty, var result = try merged(fresh,actual:actual,workspace:workspace,cutoff:cutoff,provider:"yahoo").objectValue else {
            throw APIError.invalidResponse
        }
        result["quote"] = chart["quote"]
        result["currency"] = chart["currency"]
        return .object(result)
    }

    private func merged(_ fresh: [String: Row], actual: String, workspace: NativeWorkspace, cutoff: Date, provider:String = "tencent") throws -> JSONValue {
        let write = !fresh.isEmpty
        let db = try WorkspaceDatabase(file: workspace.marketURL, write: write)
        let args = [symbol, actual]
        var newerSync: String?
        let bars = try db.transaction(write: write, schema: 0) {
            if write {
                // A late backfill may fill gaps, but cannot replace a newer closing snapshot.
                let stamp = cutoff.ISO8601Format(.init(timeZoneSeparator: .colon, includingFractionalSeconds: true, timeZone: NativeStrategy.zone))
                newerSync = try db.rows("""
                    SELECT synced_at FROM bar_coverage WHERE symbol=? AND basis=? AND julianday(synced_at)>julianday(?)
                    """, args + [stamp]).first?["synced_at"]?.stringValue
                let payload = String(decoding: try JSONEncoder().encode(Array(fresh.values)), as: UTF8.self)
                try db.rows("""
                    INSERT INTO bars(symbol,basis,ts,open,high,low,close,volume,provider)
                    SELECT ?,?,value->>'time',value->>'open',value->>'high',value->>'low',value->>'close',value->>'volume',?
                    FROM json_each(?) WHERE true
                    ON CONFLICT(symbol,basis,ts) DO UPDATE SET open=excluded.open,high=excluded.high,low=excluded.low,
                    close=excluded.close,volume=excluded.volume,provider=excluded.provider
                    WHERE ?='1' AND (excluded.provider=bars.provider OR ?='1')
                    """, args + [provider,payload,newerSync == nil ? "1":"0",mainland ? "1":"0"])
                try db.rows("""
                    INSERT INTO adj_factors(symbol,ts,factor,provider)
                    SELECT r.symbol,r.ts,q.close/r.close,r.provider FROM bars r
                    JOIN bars q ON q.symbol=r.symbol AND q.ts=r.ts AND q.basis='qfq'
                    WHERE r.symbol=? AND r.basis='raw' AND r.provider=? AND q.provider=r.provider
                    AND r.close>0 AND q.close>0
                    ON CONFLICT(symbol,ts) DO UPDATE SET factor=excluded.factor,provider=excluded.provider
                    WHERE adj_factors.provider=excluded.provider AND adj_factors.factor!=excluded.factor
                    """,[symbol,provider])
                try db.rows("""
                    INSERT OR REPLACE INTO bar_coverage(symbol,basis,first_ts,last_ts,rows,provider,synced_at)
                    SELECT symbol,basis,min(ts),max(ts),count(*),CASE WHEN min(provider)=max(provider) THEN min(provider) ELSE 'mixed' END,? FROM bars WHERE symbol=? AND basis=? GROUP BY symbol,basis
                    """, [newerSync ?? stamp] + args)
            }
            return try db.rows("""
                SELECT ts AS time,open,high,low,close,volume,amount,provider FROM bars
                WHERE symbol=? AND basis=? AND ts<=? ORDER BY ts
                """, args + [latest(cutoff)])
        }
        var all = fresh
        let origin = fresh.isEmpty ? bars.last?["provider"] : .text(provider)
        for row in bars {
            guard let key = row["time"]?.stringValue else { throw APIError.invalidResponse }
            if !mainland && row["provider"] != origin { continue }
            if newerSync != nil || all[key] == nil { all[key] = row.filter { $0.key != "provider" } }
        }
        if all.isEmpty { throw APIError.offline }
        let includesStored = newerSync != nil || all.count > fresh.count
        let source = fresh.isEmpty ? "warehouse" : (provider == "yahoo" ? yahooAddress:address).map { $0 + (includesStored ? " +warehouse" : "") }
        let sorted = all.sorted { $0.key < $1.key }.map(\.value)
        return try result(period == "day" ? sorted : rollup(sorted), actual: actual, source: source)
    }

    private func rollup(_ bars: [Row]) throws -> [Row] {
        var groups = [Row](), last = ""
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = zone
        let format = Date.ISO8601FormatStyle(timeZone: zone).year().month().day()
        for row in bars {
            guard let stamp = row["time"]?.stringValue, let date = try? Date(stamp, strategy: format) else { throw APIError.invalidResponse }
            let parts = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
            let key = period == "week" ? "\(parts.yearForWeekOfYear ?? 0)-\(parts.weekOfYear ?? 0)" : String(stamp.prefix(7))
            if key != last { groups.append(row); last = key; continue }
            guard var previous = groups.popLast() else { throw APIError.invalidResponse }
            previous["time"] = row["time"]
            previous["close"] = row["close"]
            for field in ["high","low","volume"] {
                guard let a = previous[field]?.doubleValue, let b = row[field]?.doubleValue else { throw APIError.invalidResponse }
                previous[field] = .number(field == "high" ? max(a,b) : field == "low" ? min(a,b) : a + b)
            }
            groups.append(previous)
        }
        return groups
    }

    private func checks(_ rows: [Row]) -> [JSONValue] {
        let band: (String, Double)
        switch String(symbol.prefix(4)) {
        case "sh60", "sz00": band = ("main", 0.1)
        case "sh68": band = ("star", 0.2)
        case "sz30": band = ("chinext", 0.2)
        case "bj43","bj83","bj87","bj88","bj92": band = ("bse", 0.3)
        default: return []
        }
        var flags = [JSONValue]()
        for (a,b) in zip(rows,rows.dropFirst()) {
            guard let prior = a["close"]?.doubleValue, let close = b["close"]?.doubleValue,
                  abs(close - prior) > prior * band.1 + 0.005000001 else { continue }
            flags.append(.object(["time": b["time"] ?? .null, "close": .number(close), "previous_close": .number(prior),
                                  "limit": .number(band.1), "board": .text(band.0)]))
        }
        return flags
    }

    private func result(_ rows: [Row], actual: String, source: String?, previous: Double? = nil) throws -> JSONValue {
        guard !rows.isEmpty, let source else { throw APIError.invalidResponse }
        return .object(["symbol": .text(symbol), "period": .text(period), "adjustment": .text(actual),
                        "source": .text(source), "stale": .bool(source == "warehouse"), "rows": .array(rows.map(JSONValue.object)),
                        "previous_close": previous.map(JSONValue.number) ?? .null,
                        "qc_violations": .array(period == "day" && actual == "raw" ? checks(rows) : [])])
    }
}
