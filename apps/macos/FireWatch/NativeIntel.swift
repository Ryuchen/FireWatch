import Foundation

extension CompanyQuery {
    var intelSource:String {
        switch section {
        case "reports": return "https://data.eastmoney.com/report/stock.jshtml"
        case "dividends": return "https://data.eastmoney.com/yjfp/detail/\(symbol.dropFirst(2)).html"
        default: return Self.f10+"/PC_HSF10/BusinessAnalysis/Index?code="+symbol.uppercased()
        }
    }

    var intelRequest:(String,[String:String]) {
        let id = String(symbol.dropFirst(2))
        switch section {
        case "reports":
            let start = (try? PortfolioHistory.parseDay(cutoff)) ?? Date()
            let first = start.addingTimeInterval(-400*86400).ISO8601Format(PortfolioHistory.dayFormat)
            let last = start.addingTimeInterval(365*86400).ISO8601Format(PortfolioHistory.dayFormat)
            return ("https://reportapi.eastmoney.com/report/list",["industryCode":"*","industry":"*","pageSize":"30",
                "rating":"*","ratingChange":"*","beginTime":first,"endTime":last,"pageNo":"1","fields":"","qType":"0",
                "orgCode":"","code":id,"rcode":"","p":"1","pageNum":"1","pageNumber":"1"])
        case "dividends":
            return ("https://datacenter-web.eastmoney.com/api/data/v1/get",["sortColumns":"REPORT_DATE","sortTypes":"-1",
                "pageSize":"20","pageNumber":"1","reportName":"RPT_SHAREBONUS_DET","columns":"ALL","source":"WEB",
                "client":"WEB","filter":"(SECURITY_CODE=\"\(id)\")"])
        default: return (Self.f10+"/PC_HSF10/BusinessAnalysis/PageAjax",["code":symbol.uppercased()])
        }
    }

    func intelResponse(_ payload:JSONValue) throws -> JSONValue {
        var response:Row = ["symbol":.text(symbol),"block":.text(section),"source":.text("eastmoney"),
                            "source_url":.text(intelSource),"as_of":.text(Date().ISO8601Format()),"stale":.bool(false)]
        var list = [JSONValue]()
        switch section {
        case "reports":
            guard let items = payload["data"]?.arrayValue else { throw Self.failure }
            for item in items {
                guard let pub = day(item["publishDate"]).stringValue,let title = clean(item["title"],300).stringValue,
                      let encoded = item["encodeUrl"]?.stringValue, (1...2048).contains(encoded.count),
                      let token = encoded.addingPercentEncoding(withAllowedCharacters:.alphanumerics) else { continue }
                var row:Row = ["title":.text(title),"date":.text(pub),"org":clean(item["orgSName"],80),
                    "rating":clean(item["emRatingName"],20),"researchers":clean(item["researcher"],120),
                    "url":.text("https://data.eastmoney.com/report/zw_stock.jshtml?encodeUrl="+token)]
                for (key,field) in ["eps_this_year":"predictThisYearEps","eps_next_year":"predictNextYearEps",
                                    "target_price_low":"indvAimPriceL","target_price_high":"indvAimPriceT"] {
                    row[key] = number(item[field])
                }
                list.append(.object(row))
            }
        case "dividends":
            guard let items = payload["result"]?["data"]?.arrayValue else { throw Self.failure }
            func announced(_ raw:JSONValue?) -> JSONValue {
                guard let value = raw?.stringValue else { return .null }
                let key = String(value.prefix(10))
                return (try? PortfolioHistory.parseDay(key)) == nil ? .null:.text(key)
            }
            for item in items {
                guard let date = announced(item["REPORT_DATE"]).stringValue else { continue }
                let cash = number(item["PRETAX_BONUS_RMB"]),bonus = number(item["BONUS_RATIO"]),transfer = number(item["IT_RATIO"])
                var plan = clean(item["IMPL_PLAN_PROFILE"],160)
                guard [cash,bonus,transfer,plan].contains(where: { $0 != .null }) else { continue }
                if plan == .null,let amount = cash.doubleValue { plan = .text("10派\(amount)元(含税)") }
                list.append(.object(["date":.text(date),"plan":plan,"progress":clean(item["ASSIGN_PROGRESS"],40),
                    "record_date":announced(item["EQUITY_RECORD_DATE"]),"ex_date":announced(item["EX_DIVIDEND_DATE"]),
                    "cash_per_10":cash,"bonus_ratio":bonus,"transfer_ratio":transfer,"total_transfer_ratio":number(item["BONUS_IT_RATIO"])]))
            }
        case "business":
            guard let items = payload["zygcfx"]?.arrayValue else { throw Self.failure }
            func percent(_ field:JSONValue?) -> JSONValue {
                guard let n = NativeObservatory.number(field) else { return .null }
                return .number((n*1e6).rounded(.toNearestOrEven)/1e4)
            }
            for item in items {
                guard let date = day(item["REPORT_DATE"]).stringValue,let name = clean(item["ITEM_NAME"],80).stringValue,
                      !name.contains("合计"),!name.contains("总计") else { continue }
                let kind = item["MAINOP_TYPE"]?.stringValue ?? item["MAINOP_TYPE"]?.intValue.map(String.init) ?? ""
                let label = ["1":"行业","2":"产品","3":"地区"][kind] ?? "其他"
                list.append(.object(["report_date":.text(date),"category_type":.text(kind),"category_label":.text(label),
                    "item":.text(name),"income":number(item["MAIN_BUSINESS_INCOME"]),"cost":number(item["MAIN_BUSINESS_COST"]),
                    "income_ratio_pct":percent(item["MBI_RATIO"]),"gross_margin_pct":percent(item["GROSS_RPOFIT_RATIO"])]))
            }
            let dates = Array(Set(list.compactMap { $0["report_date"]?.stringValue }).sorted(by:>).prefix(8))
            let selected = reportDate.flatMap { dates.contains($0) ? $0:nil } ?? dates.first
            response["selected_date"] = selected.map(JSONValue.text) ?? .null
            response["report_dates"] = .array(dates.map(JSONValue.text))
            list = list.filter { $0["report_date"]?.stringValue == selected }
            list.sort { ($0["income"]?.doubleValue ?? -.infinity) > ($1["income"]?.doubleValue ?? -.infinity) }
        default: throw Self.failure
        }
        if section != "business" {
            func stamp(_ item:JSONValue) -> String { item["ex_date"]?.stringValue ?? item["date"]?.stringValue ?? "" }
            list.sort { stamp($0) > stamp($1) }
        }
        response["items"] = .array(Array(list.prefix(section=="business" ? 40:section=="dividends" ? 20:30)))
        return .object(response)
    }
}
