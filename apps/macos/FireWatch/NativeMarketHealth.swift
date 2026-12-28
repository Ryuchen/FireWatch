import Foundation
import OSLog

extension NativeFeed {
    private static let services = [
        ("tencent","腾讯财经",6,["CN","HK","US","JP","KR"],["quote","bars","intraday","pool"]),
        ("eastmoney","东方财富",3,["CN","HK"],["quote","pool"]),
        ("sina_directory","新浪行情目录",3,["CN"],["pool"]),
        ("sina_futures","新浪期货",3,["CN","GLOBAL"],["quote","bars"]),
        ("yahoo","Yahoo Finance",2,["CN","HK","US","JP","KR","SG","GLOBAL"],["quote","bars"]),
        ("binance","Binance",8,["GLOBAL"],["quote","bars"]),
        ("coingecko","CoinGecko",1,["GLOBAL"],["quote"])
    ]

    func recordHost(_ host:String, success:Bool) {
        let name:String
        switch host {
        case "query1.finance.yahoo.com": name = "yahoo"
        case "api.binance.com": name = "binance"
        case "api.coingecko.com": name = "coingecko"
        case "hq.sinajs.cn","stock2.finance.sina.com.cn": name = "sina_futures"
        case "vip.stock.finance.sina.com.cn": name = "sina_directory"
        case "www.sse.com.cn": name = "sse"
        default: name = host.hasSuffix(".eastmoney.com") ? "eastmoney":"tencent"
        }
        var state = recentStatus[name] ?? ["provider":.text(name)]
        state["ok"] = .bool(success)
        state["errors"] = .number(success ? 0 : (state["errors"]?.doubleValue ?? 0)+1)
        if success { state["last_ok"] = .text(NativeObservatory.stamp()) }
        state["last_error"] = success ? .null:.text("请求失败或数据格式异常")
        recentStatus[name] = state
    }

    func marketInfo(_ path:String) throws -> JSONValue? {
        switch path {
        case "/api/market/providers":
            let items = Self.services.map { id,name,rate,markets,actions -> JSONValue in
                let capabilities = actions.map { action -> JSONValue in
                    let regions = id == "tencent" && action != "quote" ? ["CN","HK","US"]:markets
                    return .object(["name":.text(action),"markets":.array(regions.map(JSONValue.text)),
                                    "delay_seconds":.number(id=="yahoo" && action=="quote" ? 15:0),
                                    "realtime":.text(action=="quote" ? "poll":"none")])
                }
                return .object(["id":.text(id),"name":.text(name),"license":.text("公开接口"),"requires_key":.bool(false),
                                "rate_limit":.number(Double(rate)),"burst":.number(1),"capabilities":.array(capabilities)])
            }
            return .object(["providers":.array(items),"adapter_health":.object(recentStatus.mapValues(JSONValue.object))])
        case "/api/market/warehouse":
            guard var result = try workspace.warehouse().objectValue else { throw APIError.invalidResponse }
            let prior = result["health"]?.arrayValue ?? []
            result["health"] = .array(prior.filter { recentStatus[$0["provider"]?.stringValue ?? ""] == nil }
                + recentStatus.keys.sorted().compactMap { recentStatus[$0].map(JSONValue.object) })
            return .object(result)
        case "/api/market/feeds":
            let db = try WorkspaceDatabase(file:workspace.marketURL,write:false)
            var detail = AssetRow(), diverged = [JSONValue]()
            let rows = try db.rows("""
                SELECT symbol,primary_provider AS "primary",secondary_provider AS secondary,diff_pct,state,checked_at
                FROM feed_agreement ORDER BY symbol
                """)
            for var row in rows {
                guard let id = row["symbol"]?.stringValue, subscription.contains(id) else { continue }
                row["delay_seconds"] = .number(row["secondary"] == .text("yahoo") ? 15:0)
                detail[id] = .object(row)
                if row["state"] == .text("diverge") { diverged.append(.text(id)) }
            }
            return .object(["rounds":.number(Double(healthRounds)),"watched":.number(Double(subscription.count)),
                            "detail":.object(detail),"diverged":.array(diverged)])
        default: return nil
        }
    }

    private func alternate(_ keys:[String]) async throws -> AssetRow {
        var codes = [String:String]()
        for id in keys {
            if Self.domestic(id) { codes[(id.hasPrefix("sh") ? "1.":"0.")+id.dropFirst(2)] = id }
            else if id.hasSuffix(".HK"),let n = Int(id.dropLast(3)) { codes[String(format:"128.%05d",n)] = id }
        }
        guard !codes.isEmpty else { return [:] }
        let target = "https://push2.eastmoney.com/api/qt/ulist.np/get?fltt=2&invt=2&secids="+codes.keys.sorted().joined(separator:",")
            + "&fields=f2,f3,f5,f6,f12,f13,f14,f15,f16,f17,f18,f20,f21,f124"
        let result = try await jsonRequest(target)
        guard let items = result["data"]?["diff"]?.arrayValue else { throw APIError.invalidResponse }
        var quotes = AssetRow()
        for item in items {
            guard let m = item["f13"]?.intValue,let code = item["f12"]?.stringValue,
                  let id = codes["\(m)."+code], let price = item["f2"]?.doubleValue,price>0,
                  let prev = item["f18"]?.doubleValue,prev>0,let v = item["f5"]?.doubleValue,v>=0,
                  let time = item["f124"]?.doubleValue,time>0,time <= Date().timeIntervalSince1970+10 else { continue }
            var row:AssetRow = ["symbol":.text(id),"name":item["f14"] ?? .text(id),"price":.number(price),
                "previous_close":.number(prev),"source":.text("eastmoney"),"currency":.text(m==128 ? "HKD":"CNY"),
                "as_of":NativeAsset.timestamp(time),"stale":.bool(Date().timeIntervalSince1970-time>60),
                "volume":.number(v*(m==128 ? 1:100))]
            row["change_pct"] = .number(item["f3"]?.doubleValue ?? (price/prev-1)*100)
            for (k,key) in ["open":"f17","high":"f15","low":"f16","turnover_amount":"f6","market_cap":"f20","float_cap":"f21"] {
                row[k] = NativeAsset.field(item[key])
            }
            quotes[id] = .object(row)
        }
        return quotes
    }

    private func twin(_ id:String) async throws -> Quote? {
        guard let code = MarketSymbol.tencentCode(id), code.hasPrefix("hk") || code.hasPrefix("us") else { return nil }
        let hk = code.hasPrefix("hk")
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(identifier:hk ? "Asia/Hong_Kong":"America/New_York") ?? .gmt
        let now = Date()
        let minute = calendar.component(.hour,from:now)*60 + calendar.component(.minute,from:now)
        guard !calendar.isDateInWeekend(now),(570..<(hk ? 970:960)).contains(minute),
              !hk || !(720..<780).contains(minute) else { return nil }
        return try await request("https://qt.gtimg.cn/q=r_"+code) { data in
            try Self.decodeQuotes(data,wanted:[id],at:now).first(where:{ $0["realtime"] == .bool(true) }).flatMap(Quote.init(value:))
        }
    }

    func pollQuotes(_ symbols:Set<String>) async -> [Quote] {
        let regular = symbols.filter { MarketSymbol.tencentCode($0) != nil }
        var output = [String:Quote]()
        let list = regular.sorted()
        for start in stride(from:0,to:list.count,by:120) {
            guard subscription == symbols, !Task.isCancelled else { return [] }
            let group = Set(list[start..<min(list.count,start+120)])
            do { for q in try await quotes(group) { output[q.symbol] = q } }
            catch { if Task.isCancelled { return [] } }
        }
        guard symbols == subscription else { return [] }
        let extra = symbols.subtracting(regular)
        if !extra.isEmpty && nextExtra <= .now {
            nextExtra = .now.advanced(by:.seconds(15))
            do {
                let catalog = try NativeWorkspace.resource("AssetCatalog")
                let refs = extra.compactMap { try? NativeAsset($0,catalog:catalog) }
                let (rows,_) = try await assetQuotes(refs)
                guard subscription == symbols else { return [] }
                extras = rows.compactMapValues(Quote.init(value:))
            } catch { if Task.isCancelled { return [] } }
        }
        output.merge(extras) { first,_ in first }
        if nextCheck <= .now && !regular.isEmpty {
            let sample = (0..<min(list.count,4)).map { list[(healthRounds*4+$0)%list.count] }
            nextCheck = .now.advanced(by:.seconds(30))
            healthRounds += 1
            let rows = (try? await alternate(sample)) ?? [:]
            var changes = [(String,String,String?,Double?,String)]()
            for id in sample {
                if Task.isCancelled || subscription != symbols { return [] }
                if let tick = try? await twin(id),tick.asOf >= (output[id]?.asOf ?? "") { output[id] = tick }
                var other = rows[id].flatMap(Quote.init(value:))
                if other == nil, !Self.domestic(id),let ref = try? NativeAsset(id,catalog:[:]),
                   let snapshot = try? await yahoo(ref,period:"day") {
                    other = snapshot["quote"].flatMap(Quote.init(value:))
                }
                guard let q = output[id],let price = q.price,price>0 else {
                    if let other { output[id] = other }
                    continue
                }
                let diff = other?.price.map { abs($0/price-1) }
                let state = diff.map { $0 <= 0.005 ? "agree":"diverge" } ?? "single_channel"
                changes.append((id,q.source,other?.source,diff.map { ($0*100000).rounded()/1000 },state))
            }
            guard !Task.isCancelled,subscription == symbols else { return [] }
            do {
                let db = try WorkspaceDatabase(file:workspace.marketURL,write:true)
                try db.transaction(write:true,schema:0) {
                    for (id,primary,secondary,diff,state) in changes {
                        try db.rows("""
                            INSERT OR REPLACE INTO feed_agreement(symbol,primary_provider,secondary_provider,diff_pct,state,checked_at)
                            VALUES(?,?,NULLIF(?,''),NULLIF(?,''),?,?)
                            """,[id,primary,secondary ?? "",diff.map { String($0) } ?? "",state,NativeObservatory.stamp()])
                    }
                }
            } catch { Logger(subsystem:"FireWatch",category:"market").error("行情通道对照记录保存失败。") }
        }
        return Array(output.values)
    }
}
