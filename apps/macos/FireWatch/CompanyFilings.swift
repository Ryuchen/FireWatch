import Foundation

extension CompanyQuery {
    func disclosures(_ load: NativeFeed.Loader) async throws -> JSONValue {
        if !cn { return try await overseasDisclosures(load) }
        let ticker = String(symbol.dropFirst(2))
        func post(_ path: String, _ params: [String:String]) async throws -> JSONValue {
            guard let url = URL(string:"https://www.cninfo.com.cn/new/"+path) else { throw Self.failure }
            var request = URLRequest(url:url,timeoutInterval:8)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField:"Content-Type")
            var body = URLComponents()
            body.queryItems = params.map { URLQueryItem(name:$0.key,value:$0.value) }
            request.httpBody = body.percentEncodedQuery?.data(using:.utf8)
            let data = try await load(request)
            try Task.checkCancellation()
            return try JSONDecoder().decode(JSONValue.self,from:data)
        }
        let search = try await post("information/topSearch/query",["keyWord":ticker,"maxNum":"5"])
        guard let rows = search.arrayValue else { throw Self.failure }
        let issuer = rows.first {
            $0["code"] == .text(ticker) && $0["orgId"]?.stringValue?.wholeMatch(of:/[A-Za-z0-9_-]{1,40}/) != nil
        }?["orgId"]?.stringValue
        guard let issuer else { return .object(["symbol":.text(symbol), "items":.array([]), "financials":.array([])]) }
        func announcements(reports: Bool) async throws -> [JSONValue] {
            let column = symbol.hasPrefix("sh") ? "sse" : symbol.hasPrefix("sz") ? "szse" : "bjse"
            var params = ["stock":ticker+","+issuer,"column":column,"pageNum":"1","pageSize":"10","tabName":"fulltext"]
            if reports { params["category"] = "category_ndbg_szsh;category_bndbg_szsh;category_yjdbg_szsh;category_sjdbg_szsh;" }
            let result = try await post("hisAnnouncement/query",params)
            return (result["announcements"]?.arrayValue ?? []).compactMap { row in
                guard row["secCode"] == .text(ticker), row["orgId"] == .text(issuer), let path = row["adjunctUrl"]?.stringValue,
                      let match = path.wholeMatch(of: /finalpage\/([0-9]{4}-[0-9]{2}-[0-9]{2})\/[A-Za-z0-9_-]+\.[Pp][Dd][Ff]/),
                      let title = row["announcementTitle"]?.stringValue, !reports || !title.contains("摘要"),
                      day(.text(String(match.1))) != .null else { return nil }
                return .object(["title":.text(title.replacingOccurrences(of:"</?em>",with:"",options:.regularExpression)),
                                "date":.text(String(match.1)),"url":.text("https://static.cninfo.com.cn/"+path)])
            }
        }
        let items = try await announcements(reports:false)
        let reports: JSONValue
        do { reports = .array(Array(try await announcements(reports:true).prefix(4))) }
        catch { try Task.checkCancellation(); reports = .null }
        return .object(["symbol":.text(symbol),"items":.array(items),"financials":reports])
    }

    private static let indicators = [
        "revenue":"TOTALOPERATEREVE","revenue_yoy":"TOTALOPERATEREVETZ","net_profit":"PARENTNETPROFIT",
        "net_profit_yoy":"PARENTNETPROFITTZ","deducted_profit":"KCFJCXSYJLR","gross_margin":"XSMLL",
        "net_margin":"XSJLL","roe":"ROEJQ","roic":"ROIC","eps":"EPSJB","book_value_per_share":"BPS",
        "debt_ratio":"ZCFZL","cash_to_revenue":"JYXJLYYSR","staff":"STAFF_NUM"
    ]

    private func quarter(_ value: JSONValue?) -> Row? {
        guard let date = day(value).stringValue, let month = Int(date.dropFirst(5).prefix(2)) else { return nil }
        return ["period":.text("\(date.prefix(4))Q\((month-1)/3+1)"), "report_date":.text(date)]
    }

    func financialSeries(_ rows:[JSONValue]) -> [JSONValue] {
        rows.compactMap { row in
            guard var item = quarter(row["REPORT_DATE"]), let date = item["report_date"]?.stringValue else { return nil }
            if let id = row["SECURITY_CODE"]?.stringValue, id != symbol.dropFirst(2) { return nil }
            let update = day(row["UPDATE_DATE"])
            if row["UPDATE_DATE"]?.stringValue?.isEmpty == false && (update.stringValue ?? "") < date { return nil }
            for (key,column) in Self.indicators { item[key] = number(row[column]) }
            guard item["revenue"] != .null || item["net_profit"] != .null else { return nil }
            item["as_of"] = update
            item["currency"] = row["CURRENCY"]?.stringValue.map(JSONValue.text) ?? .text("CNY")
            item["provider"] = .text("eastmoney")
            return .object(item)
        }
    }

    func guide(_ text:String) throws -> [JSONValue] {
        func matches(_ pattern:String, _ content:String) throws -> [String] {
            let regex = try NSRegularExpression(pattern:pattern,options:[.dotMatchesLineSeparators,.caseInsensitive])
            let ns = content as NSString
            return regex.matches(in:content,range:NSRange(location:0,length:ns.length)).map { ns.substring(with:$0.range(at:1)) }
        }
        let tables = try matches("(<table[^>]*>.*?</table>)",text)
        guard let table = tables.first(where: { $0.contains("报告日期") && $0.contains("净资产收益率") }) else { return [] }
        let labels = ["净资产收益率(%)":"roe","销售净利率(%)":"net_margin","销售毛利率(%)":"gross_margin",
                      "加权每股收益(元)":"eps","每股净资产_调整后(元)":"book_value_per_share","资产负债率(%)":"debt_ratio",
                      "主营业务收入增长率(%)":"revenue_yoy","净利润增长率(%)":"net_profit_yoy",
                      "经营现金净流量对销售收入比率(%)":"cash_to_revenue","扣除非经常性损益后的净利润(元)":"deducted_profit"]
        var fields = [String:[String]](), dates = [String]()
        for block in try matches("<tr[^>]*>(.*?)</tr>", table) {
            let cells = try matches("<t[dh][^>]*>(.*?)</t[dh]>",block).map { clean(.text($0)).stringValue ?? "" }
            guard let name = cells.first else { continue }
            if name == "报告日期" { dates = Array(cells.dropFirst()) }
            if let key = labels[name] { fields[key] = Array(cells.dropFirst()) }
        }
        return dates.enumerated().compactMap { i, date in
            guard var row = quarter(.text(date)) else { return nil }
            let values = Self.indicators.mapValues { _ in JSONValue.null }
            row.merge(values) { _,new in new }
            var hasData = false
            for (key,column) in fields where column.indices.contains(i) {
                row[key] = number(.text(column[i]))
                if row[key] != .null { hasData = true }
            }
            guard hasData else { return nil }
            row["currency"] = .text("CNY")
            row["as_of"] = .null
            row["provider"] = .text("sina")
            return .object(row)
        }
    }

    func fundamentals(_ load: NativeFeed.Loader) async throws -> JSONValue {
        let empty = JSONValue.object(["symbol":.text(symbol),"source":.null,"rows":.array([])])
        guard cn else { return empty }
        let ticker = String(symbol.dropFirst(2))
        func primary() async throws -> [JSONValue] {
            var records = [JSONValue]()
            for page in 1...3 {
                let columns = ["REPORT_DATE","REPORT_TYPE","SECURITY_CODE","CURRENCY","UPDATE_DATE"] + Self.indicators.values.sorted()
                let params = ["reportName":"RPT_F10_FINANCE_MAINFINADATA","columns":columns.joined(separator:","),
                              "filter":"(SECURITY_CODE=\"\(ticker)\")","pageSize":"12","pageNumber":String(page),
                              "sortColumns":"REPORT_DATE","sortTypes":"-1","source":"SECURITY","client":"PC"]
                var components = URLComponents(string:"https://datacenter.eastmoney.com/securities/api/data/v1/get")
                components?.queryItems = params.map { URLQueryItem(name:$0.key,value:$0.value) }
                guard let url = components?.url else { throw Self.failure }
                var req = URLRequest(url:url,timeoutInterval:4)
                req.setValue("https://emweb.eastmoney.com/",forHTTPHeaderField:"Referer")
                req.setValue("Mozilla/5.0",forHTTPHeaderField:"User-Agent")
                let bytes = try await load(req)
                try Task.checkCancellation()
                let result = try JSONDecoder().decode(JSONValue.self,from:bytes)
                guard result["success"] != .bool(false) else { throw Self.failure }
                let page = result["result"]?["data"]?.arrayValue ?? []
                records += financialSeries(page)
                if page.count < 12 { break }
            }
            return records
        }
        var rows: [JSONValue]
        do { rows = try await primary() }
        catch { try Task.checkCancellation(); rows = [] }
        if rows.isEmpty, !symbol.hasPrefix("bj"), let year = Int(cutoff.prefix(4)) {
            let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            for y in stride(from:year,through:year-3,by:-1) {
                try Task.checkCancellation()
                guard let url = URL(string:"https://money.finance.sina.com.cn/corp/go.php/vFD_FinancialGuideLine/stockid/\(ticker)/ctrl/\(y)/displaytype/4.phtml") else { throw Self.failure }
                var req = URLRequest(url:url,timeoutInterval:4)
                req.setValue("https://finance.sina.com.cn/",forHTTPHeaderField:"Referer")
                req.setValue("Mozilla/5.0",forHTTPHeaderField:"User-Agent")
                let bytes = try await load(req)
                guard let text = String(data:bytes,encoding:encoding) else { throw Self.failure }
                rows += try guide(text)
            }
        }
        var seen = Set<String>()
        let unique = rows.sorted { ($0["report_date"]?.stringValue ?? "") > ($1["report_date"]?.stringValue ?? "") }
            .filter { seen.insert($0["period"]?.stringValue ?? "").inserted }
        guard let source = unique.first?["provider"] else { throw Self.failure }
        return .object(["symbol":.text(symbol),"source":source,"rows":.array(unique)])
    }
}

extension CompanyQuery {
    private func overseasDisclosures(_ load: NativeFeed.Loader) async throws -> JSONValue {
        let site = hk ? "https://www1.hkexnews.hk" : "https://www.sec.gov"
        func fetch(_ path: String) async throws -> Data {
            guard let url = URL(string: site + path) else { throw Self.failure }
            var request = URLRequest(url: url, timeoutInterval: 10)
            if hk {
                request.setValue("Mozilla/5.0 AppleWebKit/537.36 Chrome/120.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
                request.setValue(site + "/search/titlesearch.xhtml?lang=zh", forHTTPHeaderField: "Referer")
            } else {
                request.setValue("FireWatch research firewatch@example.com", forHTTPHeaderField: "User-Agent")
            }
            return try await load(request)
        }
        let table = try await fetch(hk ? "/ncms/script/eds/activestock_sehk_e.json" : "/files/company_tickers.json")
        let payload = try JSONDecoder().decode(JSONValue.self, from: table)
        let id: Int?, path: String
        if hk {
            guard let rows = payload.arrayValue else { throw Self.failure }
            id = rows.first { row in
                let raw = row["c"]?.stringValue ?? row["c"]?.intValue.map(String.init)
                return raw.flatMap(Int.init) == Int(code.dropLast(3))
            }?["i"]?.intValue
            path = "/search/titlesearch.xhtml?lang=zh&market=SEHK&stockId=\(id ?? 0)&category=0"
        } else {
            guard let entries = payload.objectValue else { throw Self.failure }
            id = entries.values.first { $0["ticker"]?.stringValue?.uppercased() == symbol }?["cik_str"]?.intValue
            path = "/cgi-bin/browse-edgar?action=getcompany&CIK=" + String(format: "%010lld", Int64(id ?? 0)) + "&type=&owner=include&count=20"
        }
        var items = [JSONValue](), reports = [JSONValue]()
        if let id, id > 0 {
            let bytes = try await fetch(path)
            guard let text = String(data: bytes, encoding: .utf8), text.localizedCaseInsensitiveContains("<table") else { throw Self.failure }
            var seen = Set<String>()
            for match in text.matches(of: /(?is)<tr\b[^>]*>(.*?)<\/tr>/) {
                let row = String(match.1)
                if hk {
                    guard items.count < 100,
                          let stamp = row.firstMatch(of: /(\d{2})\/(\d{2})\/(\d{4}) ([01]\d|2[0-3]):([0-5]\d)/),
                          let date = day(.text("\(stamp.3)-\(stamp.2)-\(stamp.1)")).stringValue,
                          let stock = row.firstMatch(of: /stock-short-code">(?:<span[^>]*>[^<]*<\/span>)?\s*(\d{4,5})\b/),
                          Int(stock.1) == Int(code.dropLast(3)),
                          let link = row.firstMatch(of: /(?is)<a href="(\/listedco\/listconews\/[a-z0-9_.\/-]+)"[^>]*>(.*?)<\/a>/),
                          !link.1.contains("..") else { continue }
                    let url = site + link.1
                    let category = row.firstMatch(of: /(?s)class="headline">(.*?)<\/div>/).map { clean(.text(String($0.1))) } ?? .null
                    let label = clean(.text(String(link.2))).stringValue ?? category.stringValue
                    guard let label, seen.insert(url).inserted else { continue }
                    var item: Row = ["title": .text(label), "date": .text("\(date)T\(stamp.4):\(stamp.5):00+08:00"), "url": .text(url)]
                    items.append(.object(item))
                    if (label.contains("业绩") || label.contains("業績")) && reports.count < 4 {
                        let name = row.firstMatch(of: /stock-short-name">(?:<span[^>]*>[^<]*<\/span>)?\s*([^<\n]+)/)
                        item["name"] = name.map { clean(.text(String($0.1))) } ?? .text("")
                        item["symbol"] = .text(symbol)
                        item["category"] = category == .null ? .text("") : category
                        item["provider"] = .text("hkex")
                        reports.append(.object(item))
                    }
                } else {
                    guard let accession = row.firstMatch(of: /Acc-no:\s*(\d{10}-\d{2}-\d{6})/)?.1,
                          let stamp = row.firstMatch(of: /<td>(\d{4}-\d{2}-\d{2})<\/td>/)?.1,
                          let date = day(.text(String(stamp))).stringValue, seen.insert(String(accession)).inserted else { continue }
                    let folder = accession.filter { $0 != "-" }
                    let url = "\(site)/Archives/edgar/data/\(id)/\(folder)/\(accession)-index.htm"
                    let title = row.replacing(/<[^>]+>/, with: " ").replacingOccurrences(of: "&#160;", with: " ")
                    items.append(.object(["title": clean(.text(title),160), "date": .text(date), "url": .text(url)]))
                }
            }
            if !hk { items.sort { ($0["date"]?.stringValue ?? "") > ($1["date"]?.stringValue ?? "") } }
        }
        return .object(["symbol": .text(symbol), "items": .array(items), "financials": hk ? .array(reports) : .null])
    }
}
