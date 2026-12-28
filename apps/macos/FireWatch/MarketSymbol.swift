import Foundation

enum MarketSymbol {
    private static let indices: Set<String> = [
        "HSI.HK", "HSCEI.HK", "HSTECH.HK", "N225.JP", "NKVI.JP", "KOSPI.KR", "KOSPI200.KR",
        "KOSDAQ.KR", "STI.SG", "FSTM.SG", "SGDOW.SG"
    ]
    static let mainland: Set<String> = ["sh000001", "sh000300", "sh000688", "sz399001", "sz399006", "sz399107"]

    static func isIndex(_ symbol: String) -> Bool {
        indices.contains(symbol) || mainland.contains(symbol) || ["IXIC", "DJI", "INX"].contains(symbol)
    }

    static func tencentCode(_ symbol: String) -> String? {
        guard (try? normalize(symbol)) == symbol, !symbol.contains(":") else { return nil }
        if symbol.hasSuffix(".HK") {
            let short = String(symbol.dropLast(3))
            return "hk" + (Int(short).map { String(format: "%05d", $0) } ?? short)
        }
        if symbol.hasSuffix(".T") { return "jp" + symbol.dropLast(2) }
        if [".KS", ".KQ", ".KN"].contains(String(symbol.suffix(3))) { return "kr" + symbol.dropLast(3) }
        guard !symbol.contains(".") else { return nil }
        return symbol == symbol.lowercased() ? symbol : "us" + symbol
    }

    static func tradingCurrency(_ symbol: String) throws -> String {
        if isIndex(symbol) {
            throw APIError.http(status: 422, detail: "指数仅供观察，请填写可交易标的代码")
        }
        if symbol.hasPrefix("sh") || symbol.hasPrefix("sz") || symbol.hasPrefix("bj") { return "CNY" }
        switch symbol.split(separator: ".").dropFirst().first {
        case "HK": return "HKD"
        case "T": return "JPY"
        case "KS", "KQ", "KN": return "KRW"
        case "SI": return "SGD"
        default: return "USD"
        }
    }

    static func normalize(_ value: String) throws -> String {
        let s = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let invalid = APIError.http(status: 422, detail: "无效的股票代码")
        if indices.contains(s) { return s }
        if mainland.contains(s.lowercased()) { return s.lowercased() }
        if let match = s.wholeMatch(of: /(?:(SH|SZ|BJ))?([036489][0-9]{5}|(?:15|16|51|52|53|55|56|58)[0-9]{4})(?:\.(SH|SZ|SS|BJ))?/) {
            let code = String(match.2)
            let market = code.hasPrefix("92") || code.hasPrefix("4") || code.hasPrefix("8") ? "BJ"
                : code.hasPrefix("5") || code.hasPrefix("6") || code.hasPrefix("9") ? "SH" : "SZ"
            for label in [match.1, match.3].compactMap({ $0 }) {
                guard (label == "SS" ? "SH" : String(label)) == market else { throw invalid }
            }
            return market.lowercased() + code
        }
        if let match = s.wholeMatch(of: /([0-9]{1,5})\.HK/) {
            return String(repeating: "0", count: max(0, 4 - match.1.count)) + match.1 + ".HK"
        }
        if s.wholeMatch(of: /FRED:[A-Z0-9_-]{1,20}|FUT:(?:HF_[A-Z]{1,6}|[A-Z]{1,4}(?:[0-9]{3,4}|0))|CRYPTO:[A-Z0-9]{2,15}|CMDTY:[A-Z]{2,16}/) != nil ||
            s.wholeMatch(of: /(?:[0-9]{3}[0-9A-Z]|[0-9]{5})\.T|[0-9][0-9A-Z]{5}\.(?:KS|KQ|KN)|[0-9A-Z][0-9A-Z-]{1,9}\.SI|[A-Z][A-Z0-9-]{0,9}/) != nil {
            return s
        }
        throw invalid
    }
}
