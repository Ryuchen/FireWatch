import Foundation

struct CompanyQuery: Sendable {
    typealias Row = [String: JSONValue]
    let reportDate: String?
    var intel: Bool { ["reports","dividends","business"].contains(section) }
    let section: String
    let symbol: String
    let code: String
    let cn: Bool
    let hk: Bool
    let cutoff: String
    static let f10 = "https://emweb.securities.eastmoney.com"
    static let failure = APIError.http(status: 502, detail: "资料源暂未返回可用数据")

    init?(_ path: String, at: Date = Date()) {
        guard path.hasPrefix("/api/market/"), let url = URLComponents(string: path) else { return nil }
        let parts = url.path.split(separator:"/").map(String.init)
        let field: String, raw: String?
        reportDate = url.queryItems?.first { $0.name == "report_date" }?.value
        if let reportDate, (try? PortfolioHistory.parseDay(reportDate)) == nil { return nil }
        if parts.count == 4, parts[2] == "company-intel", ["reports","dividends","business"].contains(parts[3]) {
            field = parts[3]
            raw = url.queryItems?.first { $0.name == "symbol" }?.value
        } else if parts.count == 4, parts[2] == "fundamentals" {
            field = "fundamentals"
            raw = parts[3]
        } else {
            guard url.path == "/api/market/disclosures" || (parts.count == 4 && parts[2] == "company" &&
                  ["profile","financials","holders","flow","news"].contains(parts[3])) else { return nil }
            field = parts.last ?? ""
            raw = url.queryItems?.first(where: { $0.name == "symbol" })?.value
        }
        guard let raw, let id = try? MarketSymbol.normalize(raw), !MarketSymbol.isIndex(id),
              let query = NativeSeries("/api/market/series?symbol=\(id)&period=day") else { return nil }
        symbol = id
        section = String(field)
        cn = query.mainland
        hk = id.hasSuffix(".HK")
        if cn { code = id.dropFirst(2) + "." + id.prefix(2).uppercased() }
        else if hk { code = String(("00000" + id.dropLast(3)).suffix(5)) + ".HK" }
        else { code = id }
        let zone = field == "news" ? NativeStrategy.zone : query.zone
        cutoff = at.ISO8601Format(.init(timeZone: zone).year().month().day())
    }

    func matches(_ row: JSONValue) -> Bool { row[cn || hk ? "SECUCODE" : "SECURITY_CODE"] == .text(code) }

    func source() -> String {
        if section == "flow" {
            if cn { return "https://data.eastmoney.com/zjlx/\(symbol.dropFirst(2)).html" }
            if hk { return "https://quote.eastmoney.com/hk/\(code.dropLast(3)).html" }
            return "https://quote.eastmoney.com/us/\(symbol).html"
        }
        if cn {
            let page = section == "profile" ? "CompanySurvey" : section == "holders" ? "ShareholderResearch" : "NewFinanceAnalysis"
            return "\(Self.f10)/PC_HSF10/\(page)/Index?code=\(symbol.uppercased())"
        }
        if hk {
            let page = section == "profile" ? "CoreReading" : section == "holders" ? "MajorShareholder" : "FinancialAnalysis"
            return "\(Self.f10)/PC_HKF10/pages/home/index.html?code=\(code.dropLast(3))&type=web#/\(page)"
        }
        let page = section == "profile" ? "gsgk" : section == "holders" ? "gbgd" : "cwfx"
        return "\(Self.f10)/PC_USF10/pages/index.html?code=\(symbol)&type=web#/\(page)"
    }

    func clean(_ field: JSONValue?, _ limit: Int = 240) -> JSONValue {
        guard var value = field?.stringValue else { return .null }
        for (escaped,text) in [("&lt;","<"),("&gt;",">"),("&nbsp;"," "),("&quot;","\""),("&#39;","'"),("&amp;","&")] {
            value = value.replacingOccurrences(of: escaped, with: text)
        }
        let text = value.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? .null : .text(String(text.unicodeScalars.prefix(limit)))
    }

    func number(_ field: JSONValue?) -> JSONValue {
        guard let value = field?.doubleValue ?? field?.stringValue.flatMap(Double.init), value.isFinite else { return .null }
        return .number(value)
    }

    func day(_ value: JSONValue?) -> JSONValue {
        guard let text = value?.stringValue else { return .null }
        let date = String(text.prefix(10))
        guard date <= cutoff, (try? PortfolioHistory.parseDay(date)) != nil else { return .null }
        return .text(date)
    }

    func link(_ value: JSONValue?, news: Bool = false) -> JSONValue {
        guard let raw = value?.stringValue, !raw.contains(where: { $0.isWhitespace || $0 == "\\" }),
              var url = URLComponents(string: raw.contains("://") ? raw : "https://" + raw),
              ["https","http"].contains(url.scheme?.lowercased()), url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased(), host.wholeMatch(of: /[\w.-]+\.[a-zA-Z]{2,}/) != nil,
              !news || host == "eastmoney.com" || host.hasSuffix(".eastmoney.com") else { return .null }
        url.scheme = "https"
        url.host = host
        url.fragment = nil
        return url.string.map(JSONValue.text) ?? .null
    }

    func profile(_ rows: [JSONValue], _ listings: [JSONValue]) -> JSONValue {
        guard let row = rows.first(where: matches) else { return .null }
        let listing = listings.first(where: matches)
        func first(_ a: String, _ b: String) -> JSONValue {
            clean(row[a]) == .null ? clean(row[b]) : clean(row[a])
        }
        func date(_ key: String) -> JSONValue {
            day(listing?[key]?.stringValue == nil ? row[key] : listing?[key])
        }
        return .object(["name": clean(row["ORG_NAME"]), "short_name": clean(row["SECURITY_NAME_ABBR"]),
                        "english_name": first("ORG_NAME_EN","ORG_EN_ABBR"), "industry": first("INDUSTRYCSRC1","BELONG_INDUSTRY"),
                        "exchange": first("TRADE_MARKET","BELONG_MARKET"), "founded": date("FOUND_DATE"), "listed": date("LISTING_DATE"),
                        "employees": number(row["EMP_NUM"]), "chair": clean(row["CHAIRMAN"]), "address": clean(row["ADDRESS"]),
                        "site": link(row["ORG_WEB"]), "description": clean(row["ORG_PROFILE"],1600), "business": clean(row["BUSINESS_SCOPE"],1100)])
    }

    func recent(_ rows: [JSONValue], _ limit: Int) -> JSONValue {
        .array(Array(rows.sorted { ($0["date"]?.stringValue ?? "") > ($1["date"]?.stringValue ?? "") }.prefix(limit)))
    }

    func financials(_ rows: [JSONValue]) -> JSONValue {
        let fields = cn ? ["revenue":"TOTALOPERATEREVE","revenue_yoy":"TOTALOPERATEREVETZ","profit":"PARENTNETPROFIT",
                           "profit_yoy":"PARENTNETPROFITTZ","adjusted_profit":"KCFJCXSYJLR","eps":"EPSJB","roe":"ROEJQ",
                           "gross_margin":"XSMLL","debt_ratio":"ZCFZL","cash_per_share":"MGJYXJJE"] :
            ["revenue":"OPERATE_INCOME","revenue_yoy":"OPERATE_INCOME_YOY","profit":hk ? "HOLDER_PROFIT" : "PARENT_HOLDER_NETPROFIT",
             "profit_yoy":hk ? "HOLDER_PROFIT_YOY" : "PARENT_HOLDER_NETPROFIT_YOY","eps":"BASIC_EPS","roe":"ROE_AVG",
             "gross_margin":"GROSS_PROFIT_RATIO","debt_ratio":"DEBT_ASSET_RATIO","cash_per_share":"PER_NETCASH_OPERATE"]
        var seen = Set<String>(), items = [JSONValue]()
        for row in rows where matches(row) {
            let published = day(row["NOTICE_DATE"])
            guard let end = day(row["REPORT_DATE"]).stringValue,
                  row["NOTICE_DATE"]?.stringValue?.isEmpty != false || published != .null,
                  let label = ["REPORT_DATE_NAME","REPORT_DATA_TYPE","REPORT_TYPE"].compactMap({ clean(row[$0]).stringValue }).first else { continue }
            var item = fields.mapValues { number(row[$0]) }
            guard item.values.contains(where: { $0 != .null }), seen.insert(end+label).inserted else { continue }
            item["date"] = .text(end)
            item["kind"] = .text(label)
            item["published"] = published
            item["currency"] = clean(row["CURRENCY_ABBR"]?.stringValue == nil ? row["CURRENCY"] : row["CURRENCY_ABBR"])
            items.append(.object(item))
        }
        return recent(items,8)
    }

    func flow(_ data: JSONValue?, market: String, ticker: String) throws -> JSONValue {
        guard let data, data != .null else { return .array([]) }
        let place = data["market"]?.stringValue ?? data["market"]?.intValue.map(String.init)
        guard place == market, data["code"] == .text(ticker) else { throw Self.failure }
        var records = Row()
        for row in data["klines"]?.arrayValue ?? [] {
            guard let parts = row.stringValue?.components(separatedBy: ","), parts.count == 11,
                  let date = day(.text(parts[0])).stringValue else { continue }
            var item = Row(), ratios = Row()
            for (i,key) in ["main","small","medium","large","extra_large"].enumerated() {
                item[key] = number(.text(parts[i+1]))
                ratios[key] = number(.text(parts[i+6]))
            }
            guard item["main"] != .null else { continue }
            item["ratios"] = .object(ratios)
            item["date"] = .text(date)
            records[date] = .object(item)
        }
        return recent(Array(records.values),120)
    }

    func news(_ rows: [JSONValue], names: [String]) throws -> JSONValue {
        let patterns = try names.filter { !$0.isEmpty }.map { name in
            try NSRegularExpression(pattern: "(?<![A-Za-z0-9])"+NSRegularExpression.escapedPattern(for:name)+"(?![A-Za-z0-9])",options:.caseInsensitive)
        }
        var seen = Set<String>(), items = [JSONValue]()
        for row in rows {
            guard let title = clean(row["title"]).stringValue, day(row["date"]) != .null, let date = row["date"]?.stringValue,
                  let url = link(row["url"],news:true).stringValue else { continue }
            let text = title + " " + (clean(row["content"],3000).stringValue ?? "")
            guard patterns.contains(where: { $0.firstMatch(in:text,range:NSRange(text.startIndex..., in:text)) != nil }),
                  seen.insert(url).inserted else { continue }
            items.append(.object(["title":.text(title),"date":.text(String(date.prefix(19))),"url":.text(url),"media":clean(row["mediaName"])]))
        }
        return recent(items,12)
    }
}

extension CompanyQuery {
    func domesticHolders(_ data: JSONValue) -> Row {
        var counts = [JSONValue]()
        for row in data["gdrs"]?.arrayValue ?? [] where matches(row) {
            let stamp = day(row["END_DATE"]), n = number(row["HOLDER_TOTAL_NUM"])
            guard stamp != .null, (n.doubleValue ?? 0) > 0 else { continue }
            counts.append(.object(["date": stamp, "count": n, "change_pct": number(row["TOTAL_NUM_RATIO"]),
                                   "average_shares": number(row["AVG_FREE_SHARES"])]))
        }
        func panel(_ key: String, _ ratio: String) -> JSONValue {
            var positions = [JSONValue]()
            for row in data[key]?.arrayValue ?? [] where matches(row) {
                let date = day(row["END_DATE"]), name = clean(row["HOLDER_NAME"])
                guard date != .null, name != .null else { continue }
                let delta = number(row["HOLD_NUM_CHANGE"])
                positions.append(.object(["date": date, "name": name, "rank": number(row["HOLDER_RANK"]),
                                          "shares": number(row["HOLD_NUM"]), "ratio": number(row[ratio]), "change": delta,
                                          "note": delta == .null ? clean(row["HOLD_NUM_CHANGE"]) : .null]))
            }
            let latest = positions.compactMap { $0["date"]?.stringValue }.max()
            let ordered = positions.filter { $0["date"]?.stringValue == latest }.sorted {
                ($0["rank"]?.doubleValue ?? 99) < ($1["rank"]?.doubleValue ?? 99)
            }
            return .array(Array(ordered.prefix(10)))
        }
        return ["counts": recent(counts,10), "positions": panel("sdgd","HOLD_NUM_RATIO"),
                "float_positions": panel("sdltgd","FREE_HOLDNUM_RATIO")]
    }

    func holders(_ rows: [JSONValue], event: Bool = false) -> JSONValue {
        var values = [JSONValue]()
        for row in rows where matches(row) {
            let date = day(row[event ? "EVENT_DATE" : "REPORT_DATE"]), name = clean(row[hk ? "HOLDER_NAME" : "ORG_NAME"])
            guard date != .null, name != .null else { continue }
            let shares = hk ? (event ? "AFTER_HOLD_SHARES" : "TOTAL_SHARES") : "HOLD_SHARES"
            let ratio = hk ? (event ? "AFTER_HOLD_RATIO" : "TOTAL_SHARES_RATIO") : "HOLD_RATIO"
            values.append(.object(["date": date, "name": name, "shares": number(row[shares]), "ratio": number(row[ratio]),
                                   "change": hk && !event ? .null : number(row["CHANGE_SHARES"]),
                                   "note": clean(row[event ? "CHANGE_TYPE" : "EQUITY_TYPE"])]))
        }
        if !event {
            let last = values.compactMap { $0["date"]?.stringValue }.max()
            values = values.filter { $0["date"]?.stringValue == last }
        }
        return .array(Array(values.prefix(12)))
    }

    func fetch(_ load: @escaping NativeFeed.Loader) async throws -> JSONValue {
        func get(_ address: String, _ params: [String:String], news: Bool = false) async throws -> JSONValue {
            guard var url = URLComponents(string: address) else { throw Self.failure }
            url.queryItems = params.sorted { $0.key < $1.key }.map { URLQueryItem(name:$0.key,value:$0.value) }
            guard let target = url.url, target.scheme == "https", target.host?.hasSuffix(".eastmoney.com") == true else { throw Self.failure }
            var request = URLRequest(url: target, timeoutInterval: 6)
            request.setValue("Mozilla/5.0", forHTTPHeaderField:"User-Agent")
            let referer = intel ? intelSource : (news ? "https://www.eastmoney.com/" : "https://quote.eastmoney.com/")
            request.setValue(referer, forHTTPHeaderField:"Referer")
            var bytes = try await load(request)
            try Task.checkCancellation()
            if news {
                guard var value = String(data: bytes, encoding: .utf8)?.trimmingCharacters(in:.whitespacesAndNewlines) else { throw Self.failure }
                if value.hasSuffix(";") { value.removeLast() }
                guard value.hasPrefix("firewatch("), value.hasSuffix(")") else { throw Self.failure }
                bytes = Data(value.dropFirst(10).dropLast().utf8)
            }
            let json = try JSONDecoder().decode(JSONValue.self, from: bytes)
            guard json.objectValue != nil else { throw Self.failure }
            return json
        }
        if intel {
            guard cn else { throw Self.failure }
            let (endpoint,params) = intelRequest
            return try intelResponse(await get(endpoint,params))
        }
        func mainland(_ route: String) async throws -> JSONValue {
            var params = ["code":symbol.uppercased()]
            if route.contains("Finance") { params["type"] = "0" }
            return try await get(Self.f10 + "/PC_HSF10/" + route,params)
        }
        func international(_ report: String, _ sort: String, _ size: Int = 12) async throws -> [JSONValue] {
            let field = hk ? "SECUCODE" : "SECURITY_CODE"
            let data = try await get("https://datacenter.eastmoney.com/securities/api/data/v1/get",
                ["reportName":report, "filter":"(\(field)=\"\(code)\")", "columns":"ALL", "pageNumber":"1",
                 "pageSize":String(size),"sortColumns":sort,"sortTypes":sort.contains(",") ? "-1,-1" : "-1",
                 "source":"SECURITIES","client":"APP"])
            if data["success"] == .bool(false), data["code"] != .number(9201) { throw Self.failure }
            return data["result"]?["data"]?.arrayValue ?? []
        }
        func lookup() async throws -> JSONValue {
            if cn {
                let data = try await mainland("CompanySurvey/PageAjax")
                return profile(data["jbzl"]?.arrayValue ?? [],data["fxxg"]?.arrayValue ?? [])
            }
            return try await profile(international(hk ? "RPT_HKF10_INFO_ORGPROFILE" : "RPT_USF10_INFO_ORGPROFILE","",2),[])
        }
        var result: Row = ["symbol":.text(symbol),"source":.text(source())]
        let ticker = String(code.prefix { $0 != "." })
        switch section {
        case "disclosures": return try await disclosures(load)
        case "fundamentals": return try await fundamentals(load)
        case "profile": result["profile"] = try await lookup()
        case "financials":
            var rows = [JSONValue]()
            if cn { rows = try await mainland("NewFinanceAnalysis/ZYZBAjaxNew")["data"]?.arrayValue ?? [] }
            else if hk { rows = try await international("RPT_HKF10_FN_MAININDICATOR","STD_REPORT_DATE") }
            else {
                for type in ["G","B","I"] where rows.isEmpty { rows = try await international("RPT_USF10_FN_\(type)MAININDICATOR","REPORT_DATE") }
            }
            let items = financials(rows)
            if cn {
                guard items.arrayValue?.isEmpty == false else { throw Self.failure }
                result["provider"] = .text("eastmoney")
            }
            result["items"] = items
        case "holders":
            if cn { result.merge(domesticHolders(try await mainland("ShareholderResearch/PageAjax"))) { _, v in v } }
            else if hk {
                result["positions"] = try await holders(international("RPT_HKF10_EQUITYCHG_HOLDER","REPORT_DATE,TOTAL_SHARES_RATIO"))
                result["events"] = try await holders(international("RPT_HKF10_SH_EQUITYCHG","EVENT_DATE,SORT"),event:true)
            } else {
                let rows = try await international("RPT_PCUSF10_STOCK_ORGHOLD","REPORT_DATE",8)
                result["institutional_history"] = .array(rows.filter(matches).compactMap { row in
                    let date = day(row["REPORT_DATE"])
                    guard date != .null else { return nil }
                    return .object(["date":date, "count":number(row["SUM"]), "shares":number(row["HOLD_SHARES_SUM"]),
                                    "ratio":number(row["HOLD_RATIO_SUM"]),"added":number(row["ZCNUM"]),"reduced":number(row["JCNUM"])])
                })
                result["positions"] = try await holders(international("RPT_USF10_SH_ORGHOLDDETAILS","REPORT_DATE,HOLD_SHARES"))
            }
        case "flow":
            let market: String
            if cn { market = symbol.hasPrefix("sh") ? "1" : "0"; result["currency"] = .text("CNY") }
            else if hk { market = "116"; result["currency"] = .text(ticker.hasPrefix("8") ? "CNY" : "HKD") }
            else {
                result["currency"] = .text("USD")
                let list = try await get("https://searchapi.eastmoney.com/api/suggest/get",["input":symbol,"type":"14"])
                guard let id = list["QuotationCodeTable"]?["Data"]?.arrayValue?.first(where: {
                    $0["Code"] == .text(symbol) && $0["Classify"] == .text("UsStock")
                })?["MktNum"]?.stringValue, ["105","106","107"].contains(id) else {
                    result["items"] = .array([])
                    return .object(result)
                }
                market = id
            }
            let data = try await get("https://push2his.eastmoney.com/api/qt/stock/fflow/daykline/get",
                ["secid":market+"."+ticker,"klt":"101","lmt":"120","fields1":"f1,f2,f3,f7",
                 "fields2":"f51,f52,f53,f54,f55,f56,f57,f58,f59,f60,f61","ut":"b2884a393a59ad64002292a3e90d46a5"])
            result["items"] = try flow(data["data"],market:market,ticker:ticker)
        case "news":
            let company: JSONValue
            do { company = try await lookup() } catch { try Task.checkCancellation(); company = .null }
            let keyword = company["short_name"]?.stringValue ?? ticker
            let names = [ticker] + ["short_name","english_name","name"].compactMap { company[$0]?.stringValue }
            let options: JSONValue = .object(["searchScope":.text("default"),"sort":.text("time"),"pageIndex":.number(1),
                                             "pageSize":.number(20),"preTag":.text(""),"postTag":.text("")])
            let query: JSONValue = .object(["uid":.text(""),"keyword":.text(keyword),"type":.array([.text("cmsArticleWebOld")]),
                                           "client":.text("web"),"clientVersion":.text("curr"),"param":.object(["cmsArticleWebOld":options])])
            let param = String(decoding:try JSONEncoder().encode(query),as:UTF8.self)
            let data = try await get("https://search-api-web.eastmoney.com/search/jsonp",["cb":"firewatch","param":param],news:true)
            guard data["code"] == .number(0) else { throw Self.failure }
            var url = URLComponents(string:"https://so.eastmoney.com/news/s")
            url?.queryItems = [URLQueryItem(name:"keyword",value:keyword)]
            result["source"] = url?.string.map(JSONValue.text)
            result["items"] = try news(data["result"]?["cmsArticleWebOld"]?.arrayValue ?? [],names:names)
        default: throw Self.failure
        }
        return .object(result)
    }
}
