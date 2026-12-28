import Foundation

extension NativeFeed {
    typealias AssetRow = [String:JSONValue]

    struct AssetTable {
        let until: ContinuousClock.Instant
        let rows: [JSONValue]
        var missing: [JSONValue] = []
        var fallback: String?
        var closeDay: String?
        let fetched = NativeObservatory.stamp()

        func fresh(at now:Date) -> Bool {
            guard until > .now else { return false }
            guard let closeDay else { return true }
            return (try? NativeAsset.fundCloseDay(now)) == closeDay
        }
    }

    func jsonRequest(_ address:String) async throws -> JSONValue {
        try await request(address) { try JSONDecoder().decode(JSONValue.self,from:$0) }
    }

    private func sinaQuotes(_ assets:[NativeAsset]) async throws -> AssetRow {
        let symbols = Set(assets.compactMap(\.native))
        guard !symbols.isEmpty, symbols.allSatisfy({ $0.wholeMatch(of:/(?:nf|hf)_[a-zA-Z0-9]+/) != nil }) else {
            throw NativeAsset.invalid
        }
        return try await request("https://hq.sinajs.cn/list="+symbols.sorted().joined(separator:",")) { data in
            let encoding = String.Encoding(rawValue:CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            guard let text = String(data:data,encoding:encoding) else { throw APIError.invalidResponse }
            var out = AssetRow()
            for match in text.matches(of:/hq_str_((?:nf|hf)_[a-zA-Z0-9]+)="([^"]*)"/) {
                let fields = match.2.split(separator:",",omittingEmptySubsequences:false).map(String.init)
                for ref in assets where ref.native == String(match.1) { out[ref.symbol] = ref.sina(fields) }
            }
            guard !out.isEmpty else { throw APIError.invalidResponse }
            return out
        }
    }

    private func cryptoBatch(_ refs:[NativeAsset], coin:Bool) async throws -> AssetRow {
        var result = AssetRow()
        let symbols = Set(refs.compactMap { $0.info["meta"]?[coin ? "coingecko":"binance"]?.stringValue })
        guard !symbols.isEmpty else { return result }
        if coin {
            let ids = symbols.sorted().joined(separator:",")
            let root = try await jsonRequest("https://api.coingecko.com/api/v3/simple/price?ids=" + ids
                + "&vs_currencies=usd&include_24hr_change=true&include_24hr_vol=true&include_last_updated_at=true")
            for ref in refs {
                if let id = ref.info["meta"]?["coingecko"]?.stringValue, let row = root[id] {
                    result[ref.symbol] = ref.cryptoQuote(row,coin:true)
                }
            }
        } else {
            let codes = String(decoding:try JSONEncoder().encode(symbols.sorted()),as:UTF8.self)
            guard let encoded = codes.addingPercentEncoding(withAllowedCharacters:.alphanumerics) else { throw NativeAsset.invalid }
            let root = try await jsonRequest("https://api.binance.com/api/v3/ticker/24hr?symbols="+encoded)
            for item in root.arrayValue ?? [] {
                guard let key = item["symbol"]?.stringValue,
                      let ref = refs.first(where:{ $0.info["meta"]?["binance"] == .text(key) }) else { continue }
                result[ref.symbol] = ref.cryptoQuote(item,coin:false)
            }
        }
        if result.isEmpty { throw APIError.invalidResponse }
        return result
    }

    func assetQuotes(_ refs:[NativeAsset], comparison:Bool = false) async throws -> (AssetRow,[JSONValue]) {
        var output = AssetRow(), checks = [JSONValue]()
        let stock = refs.filter { ["equity","index","etf"].contains($0.kind) }
        if !stock.isEmpty {
            let value = try await enrich(stock.map(\.symbol))
            output = value["quotes"]?.objectValue ?? [:]
        }
        let futures = refs.filter { $0.native != nil }
        for start in stride(from:0,to:futures.count,by:40) {
            let batch = Array(futures[start..<min(futures.count,start+40)])
            do { output.merge(try await sinaQuotes(batch)) { _,new in new } }
            catch { try Task.checkCancellation() }
        }
        let coins = refs.filter { $0.kind == "crypto" }
        for coin in [false,true] {
            let pending = coins.filter { comparison || output[$0.symbol] == nil }
            guard !pending.isEmpty else { continue }
            let result:AssetRow
            do { result = try await cryptoBatch(pending,coin:coin) }
            catch { try Task.checkCancellation(); result = [:] }
            output.merge(result) { first,_ in first }
            if comparison, let ref = pending.first {
                var row = result[ref.symbol]?.objectValue ?? [:]
                row["available"] = .bool(!row.isEmpty)
                row["adapter"] = .text(coin ? "coingecko":"binance")
                if row["available"] == .bool(false) { row["reason"] = .text("未取得报价") }
                checks.append(.object(row))
            }
        }
        let deadline = ContinuousClock.now.advanced(by:.seconds(5))
        for ref in refs where (output[ref.symbol] == nil || (comparison && ref.kind=="crypto")) && ref.yahoo != nil {
            try Task.checkCancellation()
            do {
                guard ContinuousClock.now < deadline else { break }
                let result = try await yahoo(ref,period:"day")
                guard var quote = result["quote"]?.objectValue else { throw APIError.invalidResponse }
                if output[ref.symbol] == nil { output[ref.symbol] = .object(quote) }
                if comparison && ref.kind == "crypto" {
                    quote["available"] = .bool(true)
                    quote["adapter"] = .text("yahoo")
                    checks.append(.object(quote))
                }
            } catch {
                try Task.checkCancellation()
                if comparison && ref.kind == "crypto" {
                    checks.append(.object(["adapter":.text("yahoo"),"available":.bool(false),"reason":.text("未取得报价")]))
                }
            }
        }
        for ref in refs {
            guard var row = output[ref.symbol]?.objectValue else { continue }
            row["asset_class"] = .text(ref.kind)
            if ref.kind == "etf", let name = row["name"]?.stringValue {
                let (key,label) = NativeAsset.category(name)
                row["category"] = .text(key)
                row["category_label"] = .text(label)
            }
            output[ref.symbol] = .object(row)
        }
        return (output,checks)
    }

    private func pushTable(isETF:Bool, catalog:AssetRow) async throws -> [JSONValue] {
        let fields = isETF ? "b:MK0021,b:MK0022,b:MK0023,b:MK0024,b:MK0827":"m:113,m:114,m:115,m:142,m:220,m:225"
        var rows = [JSONValue](), seen = Set<String>()
        var expected:Int?
        var received = 0
        for page in 1...40 {
            var data:JSONValue?
            let query = "/api/qt/clist/get?pz=200&po=1&np=1&fltt=2&invt=2&fid=f6&fs=\(fields)&pn=\(page)"
                + "&fields=f12,f13,f14,f2,f3,f4,f5,f6,f8,f15,f16,f17,f18,f62,f108,f124"
            let hosts = ["push2.eastmoney.com","31.push2.eastmoney.com","push2delay.eastmoney.com"]
            for host in hosts {
                do {
                    let response = try await jsonRequest("https://"+host+query)
                    if response["rc"]?.intValue == 0, let page = response["data"], page["diff"]?.arrayValue?.isEmpty == false,
                       page["total"]?.intValue != nil, expected == nil || page["total"]?.intValue == expected {
                        data = page
                        break
                    }
                } catch { try Task.checkCancellation() }
            }
            guard let total = data?["total"]?.intValue, (1...8000).contains(total),
                  expected == nil || total == expected,let list = data?["diff"]?.arrayValue,!list.isEmpty else {
                throw APIError.invalidResponse
            }
            expected = total
            for item in list {
                guard let id = item["f12"]?.stringValue,seen.insert(id).inserted else { throw APIError.invalidResponse }
                if let row = try NativeAsset.east(item,isETF:isETF,catalog:catalog) { rows.append(row) }
            }
            received += list.count
            if received >= total { break }
        }
        guard !rows.isEmpty,received == expected else { throw APIError.invalidResponse }
        return rows
    }

    private func eastTable(_ kind:String, category:String, catalog:AssetRow) async throws -> AssetTable {
        if kind == "futures" {
            do {
                let rows = try await eastContracts(catalog)
                return AssetTable(until:.now.advanced(by:.seconds(15)),rows:rows)
            } catch { try Task.checkCancellation() }
        }
        do {
            let rows = try await pushTable(isETF:kind == "etf",catalog:catalog)
            return AssetTable(until:.now.advanced(by:.seconds(20)),rows:rows)
        } catch {
            try Task.checkCancellation()
            guard kind == "etf",category != "money" else { throw error }
            return try await eastFundClose(catalog,now:Date())
        }
    }

    private func assetList(_ kind:String, category:String, key:String, ascending:Bool, offset:Int, limit:Int,
                           catalog:AssetRow) async throws -> JSONValue {
        func page(_ table:AssetTable, stale:String? = nil) -> JSONValue {
            assetPage(table,kind:kind,category:category == "contracts" && table.fallback != nil ? "main_fallback":category,
                      key:key,ascending:ascending,offset:offset,limit:limit,stale:stale)
        }
        var note:String?
        if kind == "etf" || (kind == "futures" && category == "contracts") {
            if let previous = assetTables[kind],previous.closeDay == nil || category != "money" {
                if previous.fresh(at:Date()) { return page(previous) }
                if offset > 0 { return page(previous,stale:"当前页沿用前页快照，请返回首页刷新。") }
            }
            do {
                let table = try await eastTable(kind,category:category,catalog:catalog)
                guard table.fresh(at:Date()) else { throw APIError.invalidResponse }
                assetTables[kind] = table
                return page(table)
            } catch {
                try Task.checkCancellation()
                do {
                    _ = try await sinaTable(kind,catalog:catalog)
                    guard let table = assetTables[kind] else { throw APIError.invalidResponse }
                    return page(table)
                } catch {
                    try Task.checkCancellation()
                    if let old = assetTables[kind],old.fallback == nil,old.closeDay == nil || category != "money" {
                        return page(old,stale:"数据源不可用，显示过期快照。")
                    }
                    note = kind == "etf" ? "全量目录不可用，仅显示本机 ETF 样本。" : "全部合约源不可用，仅显示主力连续合约。"
                }
            }
        }
        let group = kind == "futures" ? (["international","global","intl"].contains(category) ? "international":"main") : kind
        let symbols = kind == "etf" ? (catalog["etf"]?.objectValue?.keys.sorted() ?? []) :
            (catalog[group]?.arrayValue?.compactMap(\.stringValue) ?? [])
        let refs = try symbols.map { try NativeAsset($0,hint:kind,catalog:catalog) }
        let (quotes,_) = try await assetQuotes(refs)
        let rows = symbols.compactMap { quotes[$0] }
        let missing = symbols.filter { quotes[$0] == nil }.map(JSONValue.text)
        guard !rows.isEmpty else { throw APIError.http(status:502,detail:"当前资产行情源没有可用报价。") }
        let table = AssetTable(until:.now.advanced(by:.seconds(15)),rows:rows,missing:missing,fallback:note)
        if note != nil { assetTables[kind] = table }
        return page(table)
    }

    private func assetPage(_ table:AssetTable,kind:String,category:String,key:String,ascending:Bool,offset:Int,limit:Int,
                           stale:String?) -> JSONValue {
        let items = table.rows
        let close = table.closeDay.map { "东方财富 · \($0) 场内基金收盘市价。货币理财请切换分类查看。此表不提供市价涨跌幅和成交额。" }
        let note = [table.fallback,close,stale].compactMap { $0 }.joined()
        var list = items
        if kind == "etf" && category != "all" { list = list.filter { $0["category"] == .text(category) } }
        if kind == "crypto" && category != "all" { list = list.filter { $0["instrument"] == .text(category.uppercased()) } }
        list.sort { a,b in
            if a[key] == b[key] { return (a["symbol"]?.stringValue ?? "") < (b["symbol"]?.stringValue ?? "") }
            if key == "name" {
                let x = a[key]?.stringValue ?? "", y = b[key]?.stringValue ?? ""
                return ascending ? x < y : x > y
            }
            guard let x = a[key]?.doubleValue else { return false }
            guard let y = b[key]?.doubleValue else { return true }
            return ascending ? x < y : x > y
        }
        let sources = Set(items.compactMap { $0["source"]?.stringValue }).sorted()
        return .object(["rows":.array(Array(list.dropFirst(offset).prefix(limit))),"total":.number(Double(list.count)),
                        "category":.text(category),"asset_class":.text(kind),"offset":.number(Double(offset)),"limit":.number(Double(limit)),
                        "partial":.bool(stale != nil || !table.missing.isEmpty || table.fallback != nil),
                        "missing":.array(table.missing),"stale":.bool(stale != nil),
                        "source":.text(sources.joined(separator:" / ")),"sources":.array(sources.map(JSONValue.text)),
                        "note":note.isEmpty ? .null:.text(note),"as_of":stale != nil ? .null : .text(table.closeDay.map { $0+"T15:00:00+08:00" } ?? table.fetched)])
    }

    func assets(_ path:String,method:String,body:JSONValue?) async throws -> JSONValue {
        guard let url = URLComponents(string:path) else { throw NativeAsset.invalid }
        func param(_ key:String) -> String? { url.queryItems?.first { $0.name == key }?.value }
        let catalog = try NativeWorkspace.resource("AssetCatalog")
        switch (method,url.path) {
        case ("POST","/api/market/assets/quotes"):
            guard let list = body?["symbols"]?.arrayValue, list.count <= 200 else { throw NativeAsset.invalid }
            let refs = try list.map { try NativeAsset($0.stringValue ?? "",hint:body?["asset_class"]?.stringValue,catalog:catalog) }
            let (result,_) = try await assetQuotes(refs)
            let missing = refs.filter { result[$0.symbol] == nil }.map { JSONValue.text($0.symbol) }
            return .object(["quotes":.object(result),"missing":.array(missing),"partial":.bool(!missing.isEmpty),
                            "as_of":.text(NativeObservatory.stamp())])
        case ("GET","/api/market/assets/list"):
            let category = param("category") ?? "all", key = param("sort") ?? "change_pct", order = param("direction") ?? "desc"
            guard let kind = param("asset_class"), ["etf","futures","crypto","commodity"].contains(kind),
                  category.wholeMatch(of:/[A-Za-z_]{0,24}/) != nil, ["asc","desc"].contains(order),
                  ["","price","name","volume","turnover_amount","main_inflow","change_pct"].contains(key),
                  let offset = Int(param("offset") ?? "0"), (0...100000).contains(offset),
                  let limit = Int(param("limit") ?? "50"), (1...200).contains(limit) else { throw NativeAsset.invalid }
            return try await assetList(kind,category:category.isEmpty ? "all":category,key:key.isEmpty ? "change_pct":key,
                                       ascending:order=="asc",offset:offset,limit:limit,catalog:catalog)
        case ("GET","/api/market/assets/detail"),("GET","/api/market/assets/bars"):
            let ref = try NativeAsset(param("symbol") ?? "",hint:param("asset_class"),catalog:catalog)
            if url.path.hasSuffix("/detail") { return try await assetDetail(ref,catalog:catalog) }
            guard param("adjustment") ?? "raw" == "raw" else { throw NativeAsset.invalid }
            return try await assetBars(ref,period:param("period") ?? "day")
        default: throw NativeAsset.invalid
        }
    }
}
