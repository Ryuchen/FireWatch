import Foundation

extension NativeFeed {
    private static let sinaRoot = "https://vip.stock.finance.sina.com.cn/quotes_service/"
    private static let center = sinaRoot + "api/json_v2.php/Market_Center."

    func sinaTable(_ kind:String,catalog:AssetRow) async throws -> [JSONValue] {
        let rows:[JSONValue]
        if kind == "etf" {
            let count = try await directoryPage(Self.center+"getHQNodeStockCount?node=etf_hq_fund")
            let list = try await directoryPage(Self.center+"getHQNodeDataSimple?page=1&num=5000&sort=symbol&asc=0&node=etf_hq_fund")
            guard let total = count.intValue ?? count.stringValue.flatMap(Int.init), (1...5000).contains(total),
                  let items = list.arrayValue, items.count == total else { throw APIError.invalidResponse }
            rows = try items.map { try NativeAsset.directoryEntry($0,etf:true,catalog:catalog) }
        } else {
            if let contractLoad {
                rows = try await contractLoad.value
            } else {
                let task = Task { try await self.contracts(catalog) }
                contractLoad = task
                defer { contractLoad = nil }
                rows = try await task.value
            }
        }
        try Task.checkCancellation()
        guard !rows.isEmpty, Set(rows.compactMap { $0["symbol"]?.stringValue }).count == rows.count else { throw APIError.invalidResponse }
        assetTables[kind] = AssetTable(until:.now.advanced(by:.seconds(kind == "etf" ? 20:90)),rows:rows)
        return rows
    }

    func directoryPage(_ url:String) async throws -> JSONValue {
        func read() async throws -> JSONValue {
            try await request(url) { data in
                guard !data.isEmpty else { throw URLError(.zeroByteResource) }
                return try JSONDecoder().decode(JSONValue.self,from:data)
            }
        }
        do { return try await read() }
        catch let error as URLError where [.timedOut,.networkConnectionLost,.cannotConnectToHost,.zeroByteResource].contains(error.code) {
            try await Task.sleep(for:.seconds(1))
            return try await read()
        }
    }

    private func contracts(_ catalog:AssetRow) async throws -> [JSONValue] {
        let nodes = try await request(Self.sinaRoot+"view/js/qihuohangqing.js") { data -> [String] in
            let encoding = String.Encoding(rawValue:CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            guard let script = String(data:data,encoding:encoding),script.contains("ARRFUTURESNODES"),let end = script.firstIndex(of:"}") else {
                throw APIError.invalidResponse
            }
            let source = script[..<end].split(separator:"\n").filter { !$0.trimmingCharacters(in:.whitespaces).hasPrefix("//") }.joined()
            guard ["czce","dce","shfe","cffex","gfex"].allSatisfy(source.contains) else { throw APIError.invalidResponse }
            let nodes = source.matches(of:/'([a-z0-9_]{1,20}_qh)'/).map { String($0.1) }
            guard (50...160).contains(nodes.count), Set(nodes).count == nodes.count else { throw APIError.invalidResponse }
            return nodes
        }
        var rows = [JSONValue]()
        for start in stride(from:0,to:nodes.count,by:4) {
            try await withThrowingTaskGroup(of:[JSONValue].self) { group in
                for node in nodes.dropFirst(start).prefix(4) {
                    group.addTask {
                        let response = try await self.directoryPage(Self.center+"getHQFuturesData?page=1&num=100&sort=position&asc=0&node="+node+"&base=futures")
                        guard let list = response.arrayValue, list.count < 100 else { throw APIError.invalidResponse }
                        return try list.compactMap { item in
                            guard let code = item["symbol"]?.stringValue else { throw APIError.invalidResponse }
                            if code.wholeMatch(of:/[A-Za-z]{1,4}0/) != nil { return nil }
                            return try NativeAsset.directoryEntry(item,etf:false,catalog:catalog)
                        }
                    }
                }
                for try await part in group { rows += part }
            }
        }
        guard !rows.isEmpty,Set(rows.compactMap { $0["symbol"]?.stringValue }).count == rows.count else { throw APIError.invalidResponse }
        return rows
    }
}

extension NativeAsset {
    static func directoryEntry(_ item:JSONValue,etf:Bool,catalog:Row) throws -> JSONValue {
        guard let code = item["symbol"]?.stringValue, let name = item["name"]?.stringValue, !name.isEmpty,
              etf ? code.wholeMatch(of:/(?:sh5|sz1)[0-9]{5}/) != nil : code.wholeMatch(of:/[a-zA-Z]{1,4}[0-9]{3,4}/) != nil else {
            throw APIError.invalidResponse
        }
        let ref = try NativeAsset(etf ? code:"FUT:"+code,catalog:catalog)
        var row = ref.base
        row["name"] = .text(name)
        row["source"] = .text(etf ? "sina_etf":"sina_futures")
        row["currency"] = .text("CNY")
        row["quote_currency"] = .text("CNY")
        for (key,fieldName) in ["price":"trade","open":"open","high":"high","low":"low","volume":"volume",
                                "open_interest":"position","turnover_amount":"amount"] {
            let raw = field(item[fieldName])
            row[key] = raw.doubleValue == 0 && ["price","open","high","low"].contains(key) ? .null : raw
        }
        if etf {
            let (key,label) = category(name)
            row["category"] = .text(key)
            row["category_label"] = .text(label)
            row["previous_close"] = field(item["settlement"])
        } else {
            row["prev_settle"] = field(item["presettlement"])
            row["prev_close"] = field(item["preclose"])
            row["previous_close"] = row["prev_settle"]
            row["change_basis"] = .text("prev_settle")
            if let day = item["tradedate"]?.stringValue,let time = item["ticktime"]?.stringValue {
                row["trading_date"] = .text(day)
                row["tick_time"] = .text(time)
            }
        }
        if let price = row["price"]?.doubleValue, let base = row["previous_close"]?.doubleValue,base > 0 {
            row["change_amount"] = .number(price-base)
            row["change_pct"] = .number((price/base-1)*100)
        }
        return .object(row)
    }
}
