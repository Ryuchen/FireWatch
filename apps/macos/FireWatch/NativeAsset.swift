import Foundation

struct NativeAsset: Sendable {
    typealias Row = [String:JSONValue]
    static let invalid = APIError.http(status:422,detail:"请核对资产类型、代码、周期和分页参数。")
    let symbol:String
    let kind:String
    let info:JSONValue
    var native:String? { info["meta"]?["sina"]?.stringValue ?? info["meta"]?["sina_hf"]?.stringValue }
    var base:Row {
        var row = info.objectValue ?? [:]
        row.removeValue(forKey:"meta")
        row["symbol"] = .text(symbol)
        row["asset_class"] = .text(kind)
        return row
    }
    init(_ raw:String, hint:String? = nil, catalog:Row) throws {
        var key = raw.trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
        if !key.contains(":"), let type = hint, let prefix = ["futures":"FUT:","commodity":"CMDTY:","crypto":"CRYPTO:"][type] {
            key = prefix+key
        }
        if let asset = catalog["assets"]?[key],let type = asset["asset_class"]?.stringValue {
            symbol = key
            kind = type
            info = asset
        } else if let match = key.wholeMatch(of:/FUT:([A-Z]{1,4})([0-9]{3,4}|0)/) {
            let product = String(match.1), code = String(key.dropFirst(4))
            var meta = catalog["products"]?[product]?.objectValue ?? [:]
            meta["product"] = .text(product)
            meta["sina"] = .text("nf_"+code)
            symbol = key
            kind = "futures"
            info = .object(["name":.text((meta["name"]?.stringValue ?? product)+String(match.2)),
                            "meta":.object(meta),"unit_label":meta["unit"] ?? .null,
                            "market":.text("CN"),"currency":.text("CNY"),"instrument":.text(code)])
        } else if let match = key.wholeMatch(of:/CRYPTO:([0-9A-Z]{2,15})/) {
            symbol = key
            kind = "crypto"
            let base = String(match.1)
            info = .object(["instrument":.text(base),"name":.text(base),"currency":.text("USD"),
                            "meta":.object(["binance":.text(base+"USDT"),"yahoo":.text(base+"-USD")])])
        } else {
            let code = try MarketSymbol.normalize(raw)
            guard !code.contains(":") else { throw Self.invalid }
            symbol = code
            kind = MarketSymbol.isIndex(code) ? "index" : code.wholeMatch(of:/sh5[0-9]{5}|sz1[56][0-9]{4}/) != nil ? "etf":"equity"
            info = .object(["name":catalog["etf"]?[code] ?? .text(code),"instrument":.text(code)])
        }
        if let hint, !hint.isEmpty, hint != kind { throw Self.invalid }
    }

    static func category(_ name:String) -> (String,String) {
        if name.contains(/货币|现金|添益|日利/) { return ("money","货币理财") }
        if name.contains(/债|信用|利率/) { return ("bond","债券固收") }
        if name.contains(/黄金|白银|商品|豆粕|原油|油气|金ETF/) { return ("commodity","商品与黄金") }
        if name.contains(/恒生|纳指|标普|日经|德国|法国|沙特|东南亚|中概|港股|美股|海外|全球|中韩|亚太|纳斯达克|道指/) {
            return ("cross_border","跨境海外")
        }
        if name.contains(/300|500|1000|2000|50ETF|创业板ETF|科创50|科创100|上证|深证|中证A|MSCI/) { return ("broad","宽基指数") }
        return ("industry","行业主题")
    }

    static func timestamp(_ seconds: Double?) -> JSONValue {
        guard let seconds, (1...32_503_680_000).contains(seconds) else { return .null }
        return .text(Date(timeIntervalSince1970:seconds).ISO8601Format())
    }

    static func field(_ raw:JSONValue?) -> JSONValue {
        NativeObservatory.number(raw).map(JSONValue.number) ?? .null
    }

    func sina(_ fields:[String]) -> JSONValue? {
        let global = native?.hasPrefix("hf_") == true
        let cff = info["meta"]?["exchange_short"] == .text("CFFEX")
        guard fields.count >= (global ? 14 : cff ? 50 : 18) else { return nil }
        func f(_ index:Int) -> JSONValue { Self.field(.text(fields[index])) }
        // In the 44-field layout the close (5) can be zero while the last trade (8) is available.
        guard let price = f(global ? 0 : cff ? 3 : 8).doubleValue, price > 0 else { return nil }
        let settlement = f(global ? 7 : cff ? 14 : 10)
        guard global || (settlement.doubleValue ?? 0) > 0 else { return nil }
        var row = base
        row["price"] = .number(price)
        let name = fields[global ? 13 : cff ? 49 : 0]
        if !name.isEmpty { row["name"] = .text(name) }
        row["source"] = .text("sina_futures")
        row["previous_close"] = settlement
        row["prev_settle"] = settlement
        row["change_basis"] = .text("prev_settle")
        row["quote_currency"] = row["currency"]
        if let prev = settlement.doubleValue, prev > 0 { row["change_pct"] = .number((price-prev)/prev*100) }
        let date = fields[global ? 12 : cff ? 36 : 17]
        let time = fields[global ? 6 : cff ? 37 : 1].replacingOccurrences(of:":",with:"")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.timeZone = NativeStrategy.zone
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        if let stamp = formatter.date(from:date+" "+time) { row["as_of"] = .text(stamp.ISO8601Format()) }
        row["open"] = f(global ? 8 : cff ? 0 : 2)
        row["high"] = f(global ? 4 : cff ? 1 : 3)
        row["low"] = f(global ? 5 : cff ? 2 : 4)
        if !global {
            let average = f(cff ? 48 : 9), volume = f(cff ? 4 : 14)
            row["volume"] = volume
            row["avg_price"] = average
            row["open_interest"] = f(cff ? 6 : 13)
            if let a = average.doubleValue,a>0,let v = volume.doubleValue,let m = info["meta"]?["multiplier"]?.doubleValue {
                row["turnover_amount"] = .number((v*a*m*100).rounded()/100)
            }
        }
        return .object(row)
    }

    func cryptoQuote(_ item:JSONValue, coin:Bool) -> JSONValue? {
        guard let price = NativeObservatory.number(item[coin ? "usd":"lastPrice"]), price > 0 else { return nil }
        var row = base
        let source = coin ? "coingecko" : "binance"
        row["source"] = .text(source)
        row["adapter"] = .text(source)
        row["price"] = .number(price)
        row["change_pct"] = Self.field(item[coin ? "usd_24h_change":"priceChangePercent"])
        row["change_basis"] = .text("24h")
        row["currency"] = .text(coin ? "USD":"USDT")
        row["quote_currency"] = row["currency"]
        row["turnover_amount"] = Self.field(item[coin ? "usd_24h_vol":"quoteVolume"])
        row["as_of"] = Self.timestamp(coin ? item["last_updated_at"]?.doubleValue:item["closeTime"]?.doubleValue.map { $0/1000 })
        if !coin {
            for (k,v) in ["high":"highPrice","low":"lowPrice","open":"openPrice","previous_close":"openPrice","volume":"volume"] {
                row[k] = Self.field(item[v])
            }
        }
        return .object(row)
    }

    static func east(_ item:JSONValue, isETF:Bool, catalog:Row) throws -> JSONValue? {
        guard let code = item["f12"]?.stringValue,let name = item["f14"]?.stringValue else { return nil }
        let symbol:String
        if isETF {
            guard let exchange = item["f13"]?.intValue, [0,1].contains(exchange), code.wholeMatch(of:/[0-9]{6}/) != nil else { return nil }
            symbol = (exchange == 1 ? "sh":"sz")+code
        } else {
            guard code.wholeMatch(of:/[A-Za-z]{1,4}[0-9]{3,4}/) != nil else { return nil }
            symbol = "FUT:"+code.uppercased()
        }
        var row:Row = ["symbol":.text(symbol),"name":.text(name),"currency":.text("CNY"),"quote_currency":.text("CNY"),
                       "source":.text("eastmoney"),"asset_class":.text(isETF ? "etf":"futures"),
                       "as_of":timestamp(item["f124"]?.doubleValue)]
        for (k,v) in ["price":"f2","change_pct":"f3","change_amount":"f4","volume":"f5","turnover_amount":"f6",
                      "previous_close":"f18","open":"f17","high":"f15","low":"f16","turnover_pct":"f8",
                      "open_interest":"f108","main_inflow":"f62"] { row[k] = field(item[v]) }
        if isETF {
            let (key,label) = category(name)
            row["category"] = .text(key)
            row["category_label"] = .text(label)
        } else {
            let ref = try NativeAsset(symbol,catalog:catalog)
            row["instrument"] = ref.info["instrument"]
            row["unit_label"] = ref.info["unit_label"]
            row["prev_close"] = row["previous_close"]
            row["change_basis"] = .text("prev_settle")
            row["previous_close"] = .null
            if let price = row["price"]?.doubleValue, let diff = row["change_amount"]?.doubleValue {
                row["prev_settle"] = .number(((price-diff)*1e6).rounded()/1e6)
                row["previous_close"] = row["prev_settle"]
            }
        }
        return .object(row)
    }
}
