import Foundation

extension NativeObservatory {
    typealias Directory = (market:String,name:String,group:String,size:Int)
    static let foreign:[String:Directory] = [
        "hk-main":("HK","港股主板","main",20),"hk-gem":("HK","港股创业板","gem_all",100),
        "us-tech":("US","美股科技股","tec",100),"us-cdr":("US","美股中概股","cdr",100)
    ]

    static func foreignSecurity(_ item:JSONValue,market:String) throws -> JSONValue {
        guard let code = item["code"]?.stringValue,let name = item["name"]?.stringValue else { throw APIError.invalidResponse }
        let symbol:String, exchange:String
        if market=="HK",let match = code.wholeMatch(of:/(?:hk)?([0-9]{1,5})/),let n = Int(match.1),n > 0 {
            symbol = String(format:"%04d.HK",n)
            exchange = "HK"
        } else if market=="US",let match = code.wholeMatch(of:/us([A-Z][A-Z0-9-]{0,9})(?:\.([A-Z0-9]+))?/) {
            symbol = String(match.1)
            exchange = match.2.map(String.init) ?? ""
        } else { throw APIError.invalidResponse }
        guard !MarketSymbol.isIndex(symbol) else { throw APIError.invalidResponse }
        let title = name.trimmingCharacters(in:.whitespacesAndNewlines)
        let kind = item["stock_type"]?.stringValue ?? ""
        return .object(["symbol":.text(symbol),"exchange":.text(exchange),"source":.text(code),
                        "name":.text(title.isEmpty || title=="None" ? symbol:String(title.prefix(120))),
                        "kind":.text(kind.wholeMatch(of:/[A-Za-z0-9_-]{1,40}/) == nil ? "":kind)])
    }
}

extension NativeFeed {
    func foreignRank(_ entry:NativeObservatory.Directory,offset:Int) async throws -> (Int,[JSONValue]) {
        let gem = entry.group=="gem_all", hk = entry.market=="HK"
        let base = "https://proxy.finance.qq.com/cgi/cgi-bin/rank/"+entry.market.lowercased()+"/getList"
        let url = gem ? "https://stock.gtimg.cn/data/hk_rank.php?board=gem_all&metric=price&pageSize=100&reqPage=\(offset/100+1)&order=desc&var_name=list_data"
            : base+"?board_type=\(entry.group)&sort_type=price&direct=down&count=\(entry.size)&offset=\(offset)"+(hk ? "&_appver=11.17.0":"")
        return try await request(url) { data in
            var input = data
            if gem {
                var raw = String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
                guard raw.hasPrefix("list_data=") else { throw APIError.invalidResponse }
                if raw.last == ";" { raw.removeLast() }
                input = Data(raw.dropFirst(10).utf8)
            }
            let root = try JSONDecoder().decode(JSONValue.self,from:input)
            guard root["code"]?.intValue == 0, let page = root["data"],
                  let total = page[gem ? "stock_count":"total"]?.intValue,(1...30000).contains(total),
                  page[gem ? "page":"offset"]?.intValue == (gem ? offset/100:offset),
                  let list = page[gem ? "page_data":"rank_list"]?.arrayValue,
                  list.count == min(entry.size,total-offset) else { throw APIError.invalidResponse }
            if !gem { return (total,list) }
            return (total,try list.map {
                guard let fields = $0.stringValue?.split(separator:"~",maxSplits:2,omittingEmptySubsequences:false),
                      fields.count >= 2 else { throw APIError.invalidResponse }
                return .object(["code":.text(String(fields[0])),"name":.text(String(fields[1])),"stock_type":.text("GP")])
            })
        }
    }

    func refreshForeign(_ market:String) async throws {
        let db = try WorkspaceDatabase(file:workspace.database,write:false)
        for id in NativeObservatory.foreign.keys.sorted() where NativeObservatory.foreign[id]?.market == market {
            let valid = try db.rows("SELECT 1 FROM catalog_coverage WHERE id=? AND count=total AND count>0 AND julianday(updated)>julianday('now','-1 day')",[id])
            if !valid.isEmpty { continue }
            let stamp = NativeObservatory.stamp()
            let items = try await fullRank(id)
            try Task.checkCancellation()
            try NativeObservatory.save(items,board:id,at:stamp,workspace:workspace)
        }
    }
}
