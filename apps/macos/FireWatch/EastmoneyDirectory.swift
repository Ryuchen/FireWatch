import Foundation

extension NativeFeed {
    static let fundDirectory = "https://fund.eastmoney.com/cnjy_bzdm.html"

    func eastFundClose(_ catalog:AssetRow,now:Date) async throws -> AssetTable {
        let day = try NativeAsset.fundCloseDay(now)
        let rows = try await request(Self.fundDirectory) { bytes in
            let rows = try NativeAsset.fundCloses(bytes,day:day,catalog:catalog)
            guard rows.count > 1000 else { throw APIError.invalidResponse }
            return rows
        }
        return AssetTable(until:.now.advanced(by:.seconds(60)),rows:rows,closeDay:day)
    }

    func eastContracts(_ catalog:AssetRow) async throws -> [JSONValue] {
        let query = "?orderBy=Code&sort=asc&field=dm,sc,name,p,zdf,zde,o,h,l,zjsj,qrspj,vol,cje,ccl,utime,spsj&pageSize=500&pageIndex=0"
        var rows = [JSONValue](), seen = Set<String>()
        for market in [113,114,115,142,220,225] {
            let address = "https://futsseapi.eastmoney.com/list/\(market)" + query
            let contracts = try await request(address) { data in
                try NativeAsset.contracts(JSONDecoder().decode(JSONValue.self,from:data),market:market,catalog:catalog)
            }
            for row in contracts {
                guard let symbol = row["symbol"]?.stringValue,seen.insert(symbol).inserted else { throw APIError.invalidResponse }
                rows.append(row)
            }
        }
        return rows
    }
}

extension NativeAsset {
    static func fundCloseDay(_ now:Date) throws -> String {
        let calendar = try DecisionDay()
        switch calendar.phase(now) {
        case .unknown,.trading: throw APIError.invalidResponse
        case .post: return now.ISO8601Format(PortfolioHistory.dayFormat)
        case .closed,.pre:
            guard let day = calendar.previous20(now.ISO8601Format(PortfolioHistory.dayFormat)).last else {
                throw APIError.invalidResponse
            }
            return day
        }
    }

    static func fundCloses(_ data:Data,day:String,catalog:Row) throws -> [JSONValue] {
        let encoding = String.Encoding(rawValue:CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        guard let html = String(data:data,encoding:encoding),
              let declared = html.firstMatch(of:/数据日期\s*<br\s*\/?>\s*(\d{4}-\d{2}-\d{2})/)?.1,declared == day,
              let start = html.range(of:#"id="oTable">"#)?.upperBound,
              let end = html[start...].range(of:"</table>")?.lowerBound else { throw APIError.invalidResponse }
        let lines = html[start..<end].split(separator:"</tr>")
        // Only 市价 is an exchange price. Growth on this page measures the fund's NAV.
        guard lines.count > 2 else { throw APIError.invalidResponse }
        let headers = lines[0].split(separator:"</td>")
        guard headers.count == 12,headers[3].contains("基金代码"),headers[4].contains("基金简称"),
              headers[6].hasSuffix("<nobr>\(day)</nobr>"),headers[10].contains(">市价</a>"),
              headers[11].contains(">折价率</a>"),lines[1].contains("单位净值") else { throw APIError.invalidResponse }
        let stamp = day+"T15:00:00+08:00"
        var previous = "", rows = [JSONValue]()
        for line in lines.dropFirst(2) {
            let cells = line.split(separator:"</td>")
            guard cells.count == 14,
                  let id = cells[0].firstMatch(of:/id="tr([15][0-9]{5})"/)?.1,
                  cells[2] == "<td>\(rows.count+1)",cells[3].hasSuffix(">"+id),id > previous,
                  let name = cells[4].firstMatch(of:/<a\b[^>]*>([^<>]{1,120})<\/a>/)?.1,
                  let value = cells[12].firstMatch(of:/<span[^>]*>([^<>]+)<\/span>/)?.1 else { throw APIError.invalidResponse }
            previous = String(id)
            let price = field(.text(String(value)))
            guard value == "---" || (price.doubleValue ?? 0) > 0 else { throw APIError.invalidResponse }
            var row = try NativeAsset(previous,hint:"etf",catalog:catalog).base
            let (key,label) = category(String(name))
            row["name"] = .text(String(name))
            row["category"] = .text(key)
            row["category_label"] = .text(label)
            row["currency"] = .text("CNY")
            row["quote_currency"] = .text("CNY")
            row["source"] = .text("eastmoney")
            row["source_url"] = .text(NativeFeed.fundDirectory)
            row["price"] = price
            row["adjustment"] = .text("raw")
            row["trading_date"] = .text(day)
            row["as_of"] = price == .null ? .null:.text(stamp)
            rows.append(.object(row))
        }
        guard rows.contains(where:{ $0["price"]?.doubleValue != nil }) else { throw APIError.invalidResponse }
        return rows
    }

    static func contracts(_ page:JSONValue,market:Int,catalog:Row) throws -> [JSONValue] {
        guard let list = page["list"]?.arrayValue,(1...500).contains(list.count),
              page["total"]?.intValue == list.count else { throw APIError.invalidResponse }
        var rows = [JSONValue]()
        for item in list {
            guard item["sc"]?.intValue == market,let code = item["dm"]?.stringValue else { throw APIError.invalidResponse }
            // The exchange also lists continuous series and spreads, which are not dated contracts.
            guard code.wholeMatch(of:/[A-Za-z]{1,4}[0-9]{3,4}/) != nil else { continue }
            guard let name = item["name"]?.stringValue,(1...120).contains(name.count),
                  let close = item["spsj"]?.doubleValue,timestamp(close) != .null else { throw APIError.invalidResponse }
            var row = try NativeAsset("FUT:"+code,catalog:catalog).base
            row["name"] = .text(name)
            row["source"] = .text("eastmoney")
            row["quote_currency"] = .text("CNY")
            row["adjustment"] = .text("raw")
            row["as_of"] = timestamp(item["utime"]?.doubleValue)
            // A Friday night quote can belong to Monday's trading session.
            row["trading_date"] = .text(Date(timeIntervalSince1970:close).ISO8601Format(PortfolioHistory.dayFormat))
            for (key,fieldName) in ["price":"p","open":"o","high":"h","low":"l","prev_settle":"zjsj","prev_close":"qrspj"] {
                let value = field(item[fieldName])
                row[key] = (value.doubleValue ?? 0) > 0 ? value : .null
            }
            for (key,fieldName) in ["volume":"vol","open_interest":"ccl","turnover_amount":"cje","change_pct":"zdf","change_amount":"zde"] {
                row[key] = field(item[fieldName])
            }
            row["previous_close"] = row["prev_settle"]
            row["change_basis"] = .text("prev_settle")
            rows.append(.object(row))
        }
        guard !rows.isEmpty else { throw APIError.invalidResponse }
        return rows
    }
}
