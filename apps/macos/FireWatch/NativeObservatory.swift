import Foundation
import CryptoKit

enum NativeObservatory {
    typealias Row = [String:JSONValue]
    case overview(String), members(String,Int,Int), watch

    init?(_ path:String, method:String) {
        guard path.hasPrefix("/api/market/observatory/"), let url = URLComponents(string:path) else { return nil }
        func arg(_ key:String) -> String? { url.queryItems?.first { $0.name == key }?.value }
        switch (method,url.path) {
        case ("GET","/api/market/observatory/overview"): self = .overview(arg("market")?.uppercased() ?? "CN")
        case ("POST","/api/market/observatory/watchlist-enrich"): self = .watch
        case ("GET","/api/market/observatory/board-members"):
            self = .members(arg("board") ?? "",Int(arg("offset") ?? "0") ?? -1,Int(arg("limit") ?? "100") ?? -1)
        default: return nil
        }
    }

    static func number(_ source:JSONValue?) -> Double? {
        guard let n = source?.doubleValue ?? source?.stringValue.flatMap(Double.init), n.isFinite, abs(n) < 1e24 else { return nil }
        return n
    }

    static func board(_ item:JSONValue) throws -> JSONValue {
        guard let code = item["code"]?.stringValue, code.wholeMatch(of:/pt[A-Za-z0-9]{6,16}/) != nil,
              let name = item["name"]?.stringValue?.trimmingCharacters(in:.whitespacesAndNewlines),
              (1...120).contains(name.count) else { throw APIError.invalidResponse }
        var result: Row = ["board_id":.text(code),"source_board_id":.text(code),"canonical_board_id":.text(code),
                           "name":.text(name),"source":.text("tencent")]
        for (field,key) in ["price":"zxj","change_pct":"zdf","pct_5d":"zdf_d5","pct_20d":"zdf_d20",
                            "turnover_amount":"turnover","main_inflow":"zljlr","turnover_pct":"hsl"] {
            let multiplier = ["turnover","zljlr"].contains(key) ? 10000.0 : 1
            result[field] = number(item[key]).map { .number($0*multiplier) } ?? .null
        }
        if let pair = item["zgb"]?.stringValue?.wholeMatch(of:/([0-9]+)\/([0-9]+)/),
           let up = Int(pair.1), let count = Int(pair.2), up <= count, count <= 30000 {
            result["up_count"] = .number(Double(up))
            result["member_count"] = .number(Double(count))
        }
        if let lead = item["lzg"], let id = lead["code"]?.stringValue, NativeFeed.domestic(id) {
            result["lead"] = .object(["symbol":.text(id),"name":lead["name"] ?? .text(id),
                "price":number(lead["zxj"]).map(JSONValue.number) ?? .null,
                "change_pct":number(lead["zdf"]).map(JSONValue.number) ?? .null])
        }
        return .object(result)
    }

    static func breadth(_ items:[JSONValue], east:Bool) throws -> JSONValue {
        var moves = [Double](), turnover = 0.0, limitUp = 0, limitDown = 0
        var buckets = Array(repeating:0,count:5)
        var seen = Set<String>()
        for item in items {
            let code: String
            if east {
                guard let ticker = item["f12"]?.stringValue, let m = item["f13"]?.intValue, [0,1].contains(m) else {
                    throw APIError.invalidResponse
                }
                code = (m == 1 ? "sh" : "sz") + ticker
            } else { code = item["code"]?.stringValue ?? "" }
            guard NativeFeed.domestic(code), seen.insert(code).inserted else { throw APIError.invalidResponse }
            guard let price = number(item[east ? "f2":"zxj"]), price > 0,
                  let pct = number(item[east ? "f3":"zdf"]) else { continue }
            moves.append(pct)
            buckets[pct >= 5 ? 0 : pct > 0 ? 1 : pct == 0 ? 2 : pct > -5 ? 3 : 4] += 1
            if let amount = number(item[east ? "f6":"turnover"]) { turnover += amount * (east ? 1 : 10000) }
            let previous: Double?
            if east { previous = number(item["f18"]) }
            else if let delta = number(item["zd"]) { previous = price - delta }
            else { previous = pct > -99 ? price / (1+pct/100) : nil }
            guard let previous, previous > 0, previous < 1e9, price < 1e9 else { continue }
            let st = item[east ? "f14":"name"]?.stringValue?.uppercased().contains("ST") == true
            let rate = code.hasPrefix("bj") ? 30 : code.hasPrefix("sh68") || code.hasPrefix("sz30") ? 20 : st ? 5 : 10
            let cents = Int((previous*100).rounded(.toNearestOrEven))
            let last = Int((price*100).rounded(.toNearestOrEven))
            if last == (cents*(100+rate)+50)/100 { limitUp += 1 }
            else if last == (cents*(100-rate)+50)/100 { limitDown += 1 }
        }
        moves.sort()
        guard !moves.isEmpty else { throw APIError.invalidResponse }
        let median = (moves[(moves.count-1)/2]+moves[moves.count/2])/2
        let labels = [("gte5","≥5%"),("up","0~5%"),("flat","平盘"),("down","-5~0%"),("lte5","≤-5%")]
        let list = zip(labels,buckets).map { pair,count in
            JSONValue.object(["key":.text(pair.0),"label":.text(pair.1),"count":.number(Double(count))])
        }
        let counts = ["up":buckets[0]+buckets[1],"down":buckets[3]+buckets[4],"flat":buckets[2],"traded":moves.count,
                      "unquoted":items.count-moves.count,"total":items.count,"strong_up":buckets[0],
                      "strong_down":buckets[4],"limit_up":limitUp,"limit_down":limitDown]
        var result = counts.mapValues { JSONValue.number(Double($0)) }
        result["median_pct"] = .number((median*10000).rounded(.toNearestOrEven)/10000)
        result["turnover_amount"] = .number((turnover*100).rounded(.toNearestOrEven)/100)
        result["buckets"] = .array(list)
        result["source"] = .text(east ? "eastmoney":"tencent")
        return .object(result)
    }

    static func ranked(_ rows:[JSONValue]) -> [JSONValue] {
        rows.sorted { ($0["change_pct"]?.doubleValue ?? -.infinity) > ($1["change_pct"]?.doubleValue ?? -.infinity) }
    }
}

extension NativeObservatory {
    static func save(_ items:[JSONValue], board:String, at stamp:String, workspace:NativeWorkspace) throws {
        guard !items.isEmpty else { throw APIError.invalidResponse }
        let directory = foreign[board]
        let market = directory?.market ?? "CN"
        var symbols = Set<String>()
        let data = try items.map { item -> JSONValue in
            if let directory {
                let result = try foreignSecurity(item,market:directory.market)
                guard let symbol = result["symbol"]?.stringValue, symbols.insert(symbol).inserted else { throw APIError.invalidResponse }
                return result
            }
            guard let id = item["code"]?.stringValue, NativeFeed.domestic(id), !MarketSymbol.isIndex(id),
                  symbols.insert(id).inserted, let name = item["name"]?.stringValue,
                  (1...120).contains(name.count) else { throw APIError.invalidResponse }
            var kind = item["stock_type"]?.stringValue ?? ""
            if kind.wholeMatch(of:/[A-Za-z0-9_-]{1,40}/) == nil { kind = "" }
            if kind == "GP" || kind.isEmpty {
                if id.hasPrefix("sh688") || id.hasPrefix("sh689") { kind = "GP-A-KCB" }
                else if id.hasPrefix("sz30") { kind = "GP-A-CYB" }
                else if id.hasPrefix("bj") { kind = "GP-A-BJ" }
            }
            return .object(["symbol":.text(id),"name":.text(name),"kind":.text(kind)])
        }
        let payload = String(decoding:try JSONEncoder().encode(data),as:UTF8.self)
        let db = try WorkspaceDatabase(file:workspace.database,write:true)
        try db.transaction(write:true) {
            if board == "cn-all" || directory != nil {
                try db.rows("""
                    INSERT INTO catalog_boards(id,name,market,kind,listed) VALUES(?,?,?,'market',?)
                    ON CONFLICT(id) DO NOTHING
                    """,[board,directory?.name ?? "沪深京 A 股",market,stamp])
            }
            guard let record = try db.rows("SELECT kind,name,updated FROM catalog_boards WHERE id=? AND market=? AND active=1",[board,market]).first
            else { throw APIError.invalidResponse }
            if let previous = record["updated"]?.stringValue, previous >= stamp { return }
            try db.rows("""
                INSERT INTO catalog_securities(symbol,name,market,currency,exchange,instrument,source_code,updated)
                SELECT value->>'symbol',value->>'name',?3,?4,coalesce(value->>'exchange',substr(value->>'symbol',1,2)),
                       value->>'kind',coalesce(value->>'source',value->>'symbol'),?2 FROM json_each(?1) WHERE true
                ON CONFLICT(symbol) DO UPDATE SET
                  name=CASE WHEN excluded.name=excluded.symbol THEN catalog_securities.name ELSE excluded.name END,
                  instrument=CASE WHEN excluded.instrument IN ('','GP') AND catalog_securities.instrument!=''
                    THEN catalog_securities.instrument ELSE excluded.instrument END, updated=excluded.updated
                WHERE catalog_securities.updated<=excluded.updated AND catalog_securities.market=?3
                """,[payload,stamp,market,market == "CN" ? "CNY":market == "HK" ? "HKD":"USD"])
            try db.rows("DELETE FROM catalog_members WHERE board=?",[board])
            try db.rows("INSERT INTO catalog_members SELECT ?,value->>'symbol' FROM json_each(?)",[board,payload])
            guard db.changes == items.count else { throw APIError.invalidResponse }
            let n = String(items.count)
            try db.rows("UPDATE catalog_boards SET updated=?,expected=? WHERE id=?",[stamp,n,board])
            try db.rows("""
                INSERT INTO catalog_coverage(id,total,count,updated,attempted,error) VALUES(?1,?2,?2,?3,?3,NULL)
                ON CONFLICT(id) DO UPDATE SET total=?2,count=?2,updated=?3,attempted=?3,error=NULL
                """,[board,n,stamp])
            if record["kind"] == .text("gn"), let name = record["name"]?.stringValue {
                let json = try JSONEncoder().encode(symbols.sorted())
                let hash = SHA256.hash(data:json).map { String(format:"%02x",$0) }.joined()
                try db.rows("INSERT OR IGNORE INTO catalog_concept_lists VALUES(?,?,?)",[hash,n,String(decoding:json,as:UTF8.self)])
                try db.rows("INSERT INTO catalog_concept_history VALUES(?,?,?,?)",[board,stamp,name,hash])
            }
        }
    }

    static func stamp() -> String {
        Date().ISO8601Format(.init(includingFractionalSeconds:true)).replacingOccurrences(of:"Z",with:"000+00:00")
    }

    static func saveBoards(_ boards:[JSONValue], kind:String, workspace:NativeWorkspace) throws {
        let db = try WorkspaceDatabase(file:workspace.database,write:true)
        let time = stamp()
        try db.transaction(write:true) {
            for item in boards {
                guard let id = item["board_id"]?.stringValue, let name = item["name"]?.stringValue else { throw APIError.invalidResponse }
                try db.rows("""
                    INSERT INTO catalog_boards(id,name,market,kind,expected,listed) VALUES(?,?,'CN',?,NULLIF(?,''),?)
                    ON CONFLICT(id) DO UPDATE SET active=1,name=excluded.name,listed=excluded.listed,
                    expected=coalesce(excluded.expected,catalog_boards.expected)
                    WHERE catalog_boards.kind=excluded.kind AND catalog_boards.market='CN'
                    """,[id,name,kind,item["member_count"]?.intValue.map(String.init) ?? "",time])
            }
        }
    }
}

extension NativeFeed {
    private static let rankRoot = "https://proxy.finance.qq.com/cgi/cgi-bin/rank/"

    private func rankings(_ kind:String, limit:Int) async throws -> [JSONValue] {
        let address = Self.rankRoot + "pt/getRank?board_type=\(kind)&sort_type=priceRatio&direct=down&offset=0&count=100"
        let rows = try await request(address) { data -> [JSONValue] in
            let root = try JSONDecoder().decode(JSONValue.self,from:data)
            guard root["code"]?.intValue == 0, let list = root["data"]?["rank_list"]?.arrayValue,
                  (1...100).contains(list.count) else { throw APIError.invalidResponse }
            let rows = try list.map(NativeObservatory.board)
            guard Set(rows.compactMap { $0["board_id"]?.stringValue }).count == rows.count else { throw APIError.invalidResponse }
            return rows
        }
        try NativeObservatory.saveBoards(rows,kind:kind,workspace:workspace)
        return Array(NativeObservatory.ranked(rows).prefix(limit))
    }

    private func rankPage(_ group:String, offset:Int, east:Bool) async throws -> (Int,[JSONValue]) {
        if let directory = NativeObservatory.foreign[group] { return try await foreignRank(directory,offset:offset) }
        let target = east
            ? "https://push2.eastmoney.com/api/qt/clist/get?pz=100&po=1&np=1&fltt=2&invt=2&fid=f3&fs=m:0+t:6,m:0+t:80,m:1+t:2,m:1+t:23&fields=f12,f13,f14,f2,f3,f6,f18&pn=\(offset/100+1)"
            : Self.rankRoot + "hs/getBoardRankList?board_code=\(group)&sort_type=priceRatio&direct=down&offset=\(offset)&count=200&_appver=11.17.0"
        return try await request(target) { data in
            let root = try JSONDecoder().decode(JSONValue.self,from:data)
            guard root[east ? "rc":"code"]?.intValue == 0, let value = root["data"],
                  let total = value["total"]?.intValue, (1...30000).contains(total),
                  east || value["offset"]?.intValue == offset,
                  let rows = value[east ? "diff":"rank_list"]?.arrayValue, rows.count == min(east ? 100:200,total-offset)
            else { throw APIError.invalidResponse }
            return (total,rows)
        }
    }

    func fullRank(_ group:String, east:Bool = false) async throws -> [JSONValue] {
        let (total,first) = try await rankPage(group,offset:0,east:east)
        var list = first
        let size = NativeObservatory.foreign[group]?.size ?? (east ? 100:200)
        let deadline = ContinuousClock.now.advanced(by:.seconds(group == "hk-main" ? 100:30))
        while list.count < total {
            try Task.checkCancellation()
            guard .now < deadline else { throw APIError.offline }
            let start = list.count
            let pages = try await withThrowingTaskGroup(of:(Int,[JSONValue]).self) { tasks in
                for offset in stride(from:start,to:min(total,start+size*4),by:size) {
                    tasks.addTask {
                        let (n,rows) = try await self.rankPage(group,offset:offset,east:east)
                        guard n == total else { throw APIError.invalidResponse }
                        return (offset,rows)
                    }
                }
                var batch = [(Int,[JSONValue])]()
                for try await page in tasks { batch.append(page) }
                return batch.sorted { $0.0 < $1.0 }
            }
            for page in pages { list.append(contentsOf:page.1) }
        }
        return list
    }

    private func breadth() async throws -> JSONValue {
        let time = NativeObservatory.stamp()
        let result: JSONValue
        let items:[JSONValue]
        do {
            items = try await fullRank("aStock")
            result = try NativeObservatory.breadth(items,east:false)
        } catch {
            try Task.checkCancellation()
            return try NativeObservatory.breadth(await fullRank("aStock",east:true),east:true)
        }
        try NativeObservatory.save(items,board:"cn-all",at:time,workspace:workspace)
        return result
    }

    private func overview() async throws -> JSONValue {
        if let hit = overviewCache, hit.until > .now { return hit.value }
        if let task = overviewTask { return try await task.value }
        let task = Task<JSONValue,Error> {
            async let hy = try? rankings("hy",limit:31)
            async let gn = try? rankings("gn",limit:12)
            async let full = try? breadth()
            let (industries,concepts,summary) = await (hy,gn,full)
            try Task.checkCancellation()
            var warnings = [JSONValue]()
            if industries == nil { warnings.append(.text("一级行业排行暂未返回数据")) }
            if concepts == nil { warnings.append(.text("概念热点排行暂未返回数据")) }
            if summary == nil { warnings.append(.text("全市场宽度未取得完整数据，未做估算。")) }
            if summary?["source"] == .text("eastmoney") { warnings.append(.text("备用源仅含沪深 A 股，未覆盖北交所。")) }
            if industries == nil && concepts == nil && summary == nil {
                guard var old = overviewCache?.value.objectValue else { throw APIError.http(status:502,detail:"观测数据暂不可用，请稍后重试。") }
                old["stale"] = .bool(true)
                old["warnings"] = .array(warnings+[.text("当前为上次成功快照。")])
                return .object(old)
            }
            return .object(["market":.text("CN"),"as_of":.text(NativeObservatory.stamp()),"source":summary?["source"] ?? .text("tencent"),
                            "breadth":summary ?? .null,"industries":.array(industries ?? []),"concepts":.array(concepts ?? []),
                            "stale":.bool(false),"warnings":.array(warnings)])
        }
        overviewTask = task
        defer { overviewTask = nil }
        let value = try await task.value
        if value["stale"] == .bool(false) { overviewCache = (.now.advanced(by:.seconds(20)),value) }
        return value
    }
}

extension NativeFeed {
    func observe(_ query:NativeObservatory, body:JSONValue?) async throws -> JSONValue {
        let invalid = APIError.http(status:422,detail:"请核对市场、证券代码和分页范围。")
        switch query {
        case .overview(let market):
            if market == "CN" { return try await overview() }
            guard ["HK","US","JP","SG","KR"].contains(market) else { throw invalid }
            return .object(["market":.text(market),"as_of":.text(NativeObservatory.stamp()),"source":.text("tencent"),
                            "stale":.bool(false),"industries":.array([]),"concepts":.array([]),"breadth":.null,
                            "warnings":.array([.text("全市场宽度与板块排行仅覆盖 A 股。")])])
        case .watch:
            guard let rows = body?["symbols"]?.arrayValue, rows.count <= 200 else { throw invalid }
            let catalog = try NativeWorkspace.resource("AssetCatalog")
            let refs = rows.compactMap { try? NativeAsset($0.stringValue ?? "",catalog:catalog) }
            let (quotes,_) = try await assetQuotes(refs)
            var output = try await classifications(refs.map(\.symbol),quotes:quotes)
            var classes = AssetRow()
            for ref in refs { classes[ref.symbol] = .text(ref.kind) }
            output["asset_classes"] = .object(classes)
            let missing = rows.filter { item in
                guard let raw = item.stringValue,let symbol = try? MarketSymbol.normalize(raw) else { return true }
                return quotes[symbol] == nil
            }
            output["partial"] = .bool(!missing.isEmpty)
            output["missing"] = .array(missing)
            return .object(output)
        case .members(let id,let offset,let limit):
            guard id.wholeMatch(of:/[A-Za-z0-9:_-]{1,80}/) != nil, (0...30000).contains(offset), (1...200).contains(limit) else { throw invalid }
            let db = try WorkspaceDatabase(file:workspace.database,write:false)
            guard let meta = try db.rows("SELECT name,kind,market,updated FROM catalog_boards WHERE id=? AND active=1",[id]).first else {
                throw APIError.http(status:404,detail:"本地目录未收录该板块。")
            }
            var stale = false
            let time = NativeObservatory.stamp()
            if id.wholeMatch(of:/pt[A-Za-z0-9]{6,16}/) != nil,
               meta["updated"]?.stringValue?.prefix(10) != time.prefix(10) {
                do { try NativeObservatory.save(await fullRank(id),board:id,at:time,workspace:workspace) }
                catch {
                    try Task.checkCancellation()
                    guard meta["updated"]?.stringValue != nil else { throw error }
                    stale = true
                }
            }
            let (total,list) = try db.transaction(write:false) {
                let count = try db.rows("SELECT COUNT(*) AS n FROM catalog_members WHERE board=?",[id]).first?["n"]
                let list = try db.rows("""
                    SELECT m.symbol,s.name FROM catalog_members m JOIN catalog_securities s ON s.symbol=m.symbol
                    WHERE m.board=? ORDER BY m.symbol LIMIT ? OFFSET ?
                    """,[id,String(limit),String(offset)])
                return (count,list)
            }
            let enriched = try await enrich(list.compactMap { $0["symbol"]?.stringValue })
            var rows = [JSONValue](), missing = 0
            for row in list {
                guard let id = row["symbol"]?.stringValue else { throw APIError.invalidResponse }
                var record = enriched["quotes"]?[id]?.objectValue ?? [:]
                record["symbol"] = .text(id)
                record["name"] = row["name"]
                record["industry"] = enriched["industries"]?[id]?["name"] ?? .text("")
                if record["price"]?.doubleValue == nil { missing += 1 }
                rows.append(.object(record))
            }
            return .object(["board_id":.text(id),"market":meta["market"] ?? .null,"name":meta["name"] ?? .null,
                            "kind":meta["kind"] ?? .null,"total":total ?? .null,"offset":.number(Double(offset)),
                            "limit":.number(Double(limit)),"rows":.array(NativeObservatory.ranked(rows)),
                            "missing_quotes":.number(Double(missing)),"source":.text(stale ? "本地旧目录 · 腾讯财经":"腾讯财经"),
                            "stale":.bool(stale),"partial":.bool(missing>0),"as_of":.text(NativeObservatory.stamp())])
        }
    }

    func enrich(_ input:[String]) async throws -> JSONValue {
        var quotes = NativeObservatory.Row(), classes = NativeObservatory.Row()
        var missing = Set<String>(), ids = Set<String>()
        for item in input {
            guard let id = try? MarketSymbol.normalize(item), MarketSymbol.tencentCode(id) != nil else {
                missing.insert(item)
                continue
            }
            ids.insert(id)
            classes[id] = .text(MarketSymbol.isIndex(id) ? "index" : NativeLedger.isETF(id) ? "etf" : "equity")
        }
        let order = ids.sorted()
        for start in stride(from:0,to:order.count,by:50) {
            let group = Set(order[start..<min(start+50,order.count)])
            do {
                for row in try await quoteDocuments(group) {
                    if let id = row["symbol"]?.stringValue { quotes[id] = row }
                }
            } catch { try Task.checkCancellation(); missing.formUnion(group) }
        }
        missing.formUnion(ids.subtracting(quotes.keys))
        var result = try await classifications(order,quotes:quotes)
        result["asset_classes"] = .object(classes)
        result["missing"] = .array(missing.sorted().map(JSONValue.text))
        result["partial"] = .bool(!missing.isEmpty)
        return .object(result)
    }

    private func classifications(_ order:[String],quotes:AssetRow) async throws -> AssetRow {
        var industry = AssetRow()
        let db = try WorkspaceDatabase(file:workspace.database,write:false)
        let symbols = String(decoding:try JSONEncoder().encode(order),as:UTF8.self)
        let records = try db.rows("""
            SELECT m.symbol,b.id AS board_id,b.name FROM catalog_members m JOIN catalog_boards b ON b.id=m.board
            WHERE b.active=1 AND b.kind='hy' AND m.symbol IN (SELECT value FROM json_each(?)) ORDER BY b.id
            """,[symbols])
        for row in records {
            if let id = row["symbol"]?.stringValue, industry[id] == nil { industry[id] = .object(row) }
        }
        let sources = Set(quotes.values.compactMap { $0["source"]?.stringValue })
        return ["as_of":.text(NativeObservatory.stamp()),"quotes":.object(quotes),"industries":.object(industry),
                "source":.text(sources.sorted().joined(separator:" / "))]
    }
}
