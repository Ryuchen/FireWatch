import Foundation

extension NativeAsset {
    var yahoo:String? {
        if let key = info["meta"]?["yahoo"]?.stringValue { return key }
        let indices = ["N225.JP":"^N225","NKVI.JP":"^NKVI.OS","KOSPI.KR":"^KS11","KOSPI200.KR":"^KS200",
                       "KOSDAQ.KR":"^KQ11","STI.SG":"^STI","FSTM.SG":"FSTM.SI","SGDOW.SG":"^SGDOW",
                       "HSI.HK":"^HSI","HSCEI.HK":"^HSCE","IXIC":"^IXIC","DJI":"^DJI","INX":"^GSPC"]
        if let code = indices[symbol] { return code }
        guard ["equity","index","etf"].contains(kind) else { return nil }
        if NativeFeed.domestic(symbol) {
            return String(symbol.dropFirst(2))+"."+(symbol.hasPrefix("sh") ? "SS":symbol.prefix(2).uppercased())
        }
        return symbol
    }

    static func bar(_ time:String,_ values:[JSONValue?]) -> JSONValue? {
        guard values.count == 5, let open = NativeObservatory.number(values[0]),let high = NativeObservatory.number(values[1]),
              let low = NativeObservatory.number(values[2]),let close = NativeObservatory.number(values[3]),
              low > 0,low <= min(open,close),high >= max(open,close), !time.isEmpty else { return nil }
        return .object(["time":.text(time),"open":.number(open),"high":.number(high),"low":.number(low),
                        "close":.number(close),"volume":field(values[4])])
    }

    func chart(_ root:JSONValue, period:String, adjusted:Bool) throws -> JSONValue {
        guard let result = root["chart"]?["result"]?.arrayValue?.first, let meta = result["meta"],
              let expected = yahoo, meta["symbol"]?.stringValue?.uppercased() == expected.uppercased(),
              let currency = meta["currency"]?.stringValue else { throw APIError.invalidResponse }
        let daily = ["day","week","month"].contains(period)
        let calendar = meta["exchangeTimezoneName"]?.stringValue.flatMap(TimeZone.init(identifier:))
        let stamps = result["timestamp"]?.arrayValue ?? []
        let prices = result["indicators"]?["quote"]?.arrayValue?.first
        let adj = result["indicators"]?["adjclose"]?.arrayValue?.first?["adjclose"]?.arrayValue
        let fields = ["open","high","low","close","volume"].map { prices?[$0]?.arrayValue ?? [] }
        var rows = [JSONValue]()
        let date = Date.ISO8601FormatStyle(timeZone:calendar ?? .gmt).year().month().day()
        for (i,stamp) in stamps.enumerated() {
            guard let t = stamp.doubleValue,(1...32_503_680_000).contains(t) else { continue }
            var sample = fields.map { $0.indices.contains(i) ? $0[i] : JSONValue.null }
            if adjusted {
                guard let adj,adj.indices.contains(i),let target = adj[i].doubleValue,target>0,
                      let close = sample[3].doubleValue,close>0 else { continue }
                for j in 0..<4 {
                    if let n = sample[j].doubleValue { sample[j] = .number(n * target / close) }
                }
            }
            let at = Date(timeIntervalSince1970:t)
            let key = daily ? at.ISO8601Format(date):at.ISO8601Format()
            if let row = Self.bar(key,sample) {
                if rows.last?["time"] == .text(key) { rows.removeLast() }
                rows.append(row)
            }
        }
        var info:Row = ["symbol":.text(symbol),"rows":.array(rows),"period":.text(period),"currency":.text(currency),
                        "source":.text("yahoo"),"adjustment":.text(adjusted ? "qfq":"raw"),"qc_violations":.array([])]
        if let price = meta["regularMarketPrice"]?.doubleValue, price>0 {
            var q = base
            q["price"] = .number(price)
            q["source"] = .text("yahoo")
            q["name"] = meta["shortName"] ?? q["name"]
            q["as_of"] = Self.timestamp(meta["regularMarketTime"]?.doubleValue)
            q["currency"] = .text(currency)
            q["quote_currency"] = .text(currency)
            q["change_basis"] = .text("prev_close")
            // chartPreviousClose predates the entire range, sometimes by several years.
            var previous = (meta["regularMarketPreviousClose"] ?? meta["previousClose"])?.doubleValue
            if previous == nil, period=="day" {
                let last = meta["regularMarketTime"]?.doubleValue ?? stamps.last?.doubleValue
                if let last, (1...32_503_680_000).contains(last) {
                    let session = Date(timeIntervalSince1970:last).ISO8601Format(date)
                    for i in stamps.indices.reversed() {
                        guard let t = stamps[i].doubleValue, (1...last).contains(t),
                              Date(timeIntervalSince1970:t).ISO8601Format(date) < session,
                              fields[3].indices.contains(i), let value = fields[3][i].doubleValue, value>0 else { continue }
                        previous = value
                        break
                    }
                }
            }
            if let prev = previous,prev>0 {
                q["previous_close"] = .number(prev)
                q["change_pct"] = meta["regularMarketChangePercent"] ?? .number((price-prev)/prev*100)
                info["previous_close"] = .number(prev)
            }
            for (field,key) in ["volume":"regularMarketVolume","high":"regularMarketDayHigh","low":"regularMarketDayLow"] {
                q[field] = Self.field(meta[key])
            }
            info["quote"] = .object(q)
        }
        return .object(info)
    }
}

extension NativeAsset {
    func chartAddress(period:String) -> String? {
        let ranges = ["day":"1d&range=2y","week":"1wk&range=5y","month":"1mo&range=10y",
                      "m15":"15m&range=1mo","15m":"15m&range=1mo","m30":"30m&range=5d",
                      "m60":"60m&range=5d","1h":"1h&range=1mo"]
        guard let ticker = yahoo?.addingPercentEncoding(withAllowedCharacters:.alphanumerics),
              let range = ranges[period] else { return nil }
        return "https://query1.finance.yahoo.com/v8/finance/chart/"+ticker+"?interval="+range+"&includeAdjustedClose=true"
    }
}

extension NativeFeed {
    func yahoo(_ ref:NativeAsset, period:String, adjusted:Bool = false) async throws -> JSONValue {
        guard let url = ref.chartAddress(period:period) else { throw NativeAsset.invalid }
        return try await ref.chart(jsonRequest(url),period:period,adjusted:adjusted)
    }

    func assetBars(_ ref:NativeAsset,period:String) async throws -> JSONValue {
        guard ["day","week","month","m15","m30","m60","15m","1h","4h","m5"].contains(period) else { throw NativeAsset.invalid }
        let symbol = ref.symbol
        func response(_ rows:[JSONValue], _ source:String,_ currency:String) throws -> JSONValue {
            guard !rows.isEmpty else { throw APIError.invalidResponse }
            return .object(["symbol":.text(symbol),"asset_class":.text(ref.kind),"currency":.text(currency),
                            "rows":.array(Array(rows.suffix(500))),"adjustment":.text("raw"),"source":.text(source)])
        }
        do {
            if let native = ref.native, native.wholeMatch(of:/(?:nf|hf)_[A-Za-z0-9]+/) != nil {
                let id = String(native.dropFirst(3))
                let base = "https://stock2.finance.sina.com.cn/futures/api/jsonp.php/"
                let target:String
                if native.hasPrefix("hf_") && period == "day" {
                    target = "var%20_g=/GlobalFuturesService.getGlobalFuturesDailyKLine?symbol="+id
                } else if native.hasPrefix("nf_") && period == "day" {
                    target = "var%20_"+id+"2026=/InnerFuturesNewService.getDailyKLine?symbol="+id
                } else if native.hasPrefix("nf_"),["m5","m15","m30","m60"].contains(period) {
                    target = "=/InnerFuturesNewService.getFewMinLine?symbol="+id+"&type="+String(period.dropFirst())
                } else { throw NativeAsset.invalid }
                let list = try await request(base+target) { data -> [JSONValue] in
                    guard let text = String(data:data,encoding:.utf8),let start = text.firstIndex(of:"["),let end = text.lastIndex(of:"]"),
                          start < end else { throw APIError.invalidResponse }
                    return try JSONDecoder().decode([JSONValue].self,from:Data(text[start...end].utf8))
                }
                let rows = list.compactMap { value -> JSONValue? in
                    guard let d = (value["d"] ?? value["date"])?.stringValue,
                          (try? PortfolioHistory.parseDay(String(d.prefix(10)))) != nil else { return nil }
                    let time = period == "day" ? String(d.prefix(10)):d.replacingOccurrences(of:" ",with:"T")+"+08:00"
                    return NativeAsset.bar(time,[value["o"] ?? value["open"],value["h"] ?? value["high"],
                        value["l"] ?? value["low"],value["c"] ?? value["close"],value["v"] ?? value["volume"]])
                }
                return try response(rows,"sina_futures",native.hasPrefix("nf_") ? "CNY":"USD")
            }
            if let pair = ref.info["meta"]?["binance"]?.stringValue {
                let intervals = ["day":"1d","week":"1w","m5":"5m","m15":"15m","15m":"15m","m30":"30m","m60":"1h","1h":"1h","4h":"4h"]
                guard let interval = intervals[period] else { throw NativeAsset.invalid }
                let root = try await jsonRequest("https://api.binance.com/api/v3/klines?symbol="+pair+"&interval="+interval+"&limit=500")
                let rows = (root.arrayValue ?? []).compactMap { row -> JSONValue? in
                    guard let cols = row.arrayValue,cols.count>=6,let ms = cols[0].doubleValue,
                          let stamp = NativeAsset.timestamp(ms/1000).stringValue else { return nil }
                    return NativeAsset.bar(period=="day" ? String(stamp.prefix(10)):stamp,Array(cols[1...5]))
                }
                return try response(rows,"binance","USDT")
            }
            if let query = NativeSeries("/api/market/series?symbol="+symbol+"&period="+period+"&adjustment=raw") {
                return try await series(query)
            }
        } catch { try Task.checkCancellation() }
        let data = try await yahoo(ref,period:period)
        guard data["rows"]?.arrayValue?.isEmpty == false else { throw APIError.http(status:502,detail:"该周期暂无有效行情。") }
        return data
    }

    func assetDetail(_ ref:NativeAsset,catalog:AssetRow) async throws -> JSONValue {
        let id = ref.symbol
        var legs = [(ref,"intl",ref.info["name"]?.stringValue ?? id)]
        if ref.kind == "commodity",let meta = ref.info["meta"]?["catalog"] {
            for (key,label) in [("cn_futures","cn_name"),("etf","etf_name")] {
                if let item = meta[key]?.stringValue {
                    legs.append((try NativeAsset(item,catalog:catalog),key,meta[label]?.stringValue ?? item))
                }
            }
        }
        let (quotes,checks) = try await assetQuotes(legs.map { $0.0 },comparison:true)
        let q = quotes[id]
        var detail = ref.base
        detail["quote"] = q ?? .null
        for k in ["name","currency","category","category_label"] where q?[k] != nil { detail[k] = q?[k] }
        detail["source"] = q?["source"]
        detail["as_of"] = q?["as_of"]
        do {
            let chart = try await assetBars(ref,period:"day")
            detail["bars"] = chart["rows"]
            detail["bars_meta"] = .object(["source":chart["source"] ?? .null,"currency":chart["currency"] ?? .null,"adjustment":.text("raw")])
        } catch {
            try Task.checkCancellation()
            guard q != nil else { throw error }
            detail["bars"] = .array([])
            detail["bars_meta"] = .object(["error":.text("未取得日线数据。")])
        }
        detail["partial"] = .bool(quotes.count < legs.count || detail["bars"]?.arrayValue?.isEmpty != false)
        switch ref.kind {
        case "futures":
            let meta = ref.info["meta"]
            let key = meta?["product"]?.stringValue ?? String(id.dropFirst(4))
            var contract:AssetRow = ["margin":.null]
            contract["instrument"] = ref.info["instrument"]
            contract["unit_label"] = ref.info["unit_label"]
            contract["exchange"] = meta?["exchange"] ?? .text("国际期货")
            contract["multiplier"] = meta?["multiplier"]
            for k in ["prev_settle","open_interest","change_basis"] { contract[k] = q?[k] ?? .null }
            detail["contract"] = .object(contract)
            detail["related"] = catalog["related"]?[key] ?? .array([])
        case "commodity":
            detail["linkage"] = .array(legs.map { asset,kind,label in
                var row = quotes[asset.symbol]?.objectValue ?? [:]
                row["symbol"] = .text(asset.symbol)
                row["leg"] = .text(kind)
                row["label"] = .text(label)
                row["available"] = .bool(quotes[asset.symbol] != nil)
                return .object(row)
            })
            if let cn = legs.first(where:{ $0.1=="cn_futures" })?.0.symbol,
               let x = quotes[cn]?["change_pct"]?.doubleValue,let y = q?["change_pct"]?.doubleValue {
                detail["link_spread_pct"] = .number(((x-y)*10000).rounded()/10000)
            }
            detail["link_note"] = .text("联动差为涨跌幅百分点之差，价格单位与币种可能不同。")
        case "crypto":
            detail["sources_comparison"] = .array(checks.map { check in
                guard var row = check.objectValue,let price = check["price"]?.doubleValue else { return check }
                let values = checks.filter { $0["currency"] == check["currency"] }.compactMap { $0["price"]?.doubleValue }.sorted()
                let n = values.count
                let median = (values[n/2]+values[(n-1)/2])/2
                row["median_price"] = .number(median)
                row["deviation_pct"] = .number((price-median)/median*100)
                return .object(row)
            })
        default: break
        }
        return .object(detail)
    }
}
