import Foundation

enum NativeStrategy {
    typealias Object = [String: JSONValue]
    static let invalid = APIError.http(status: 422, detail: "请核对策略参数、模型条件和成交费率。")
    static let zone = TimeZone(identifier: "Asia/Shanghai") ?? .gmt

    static func plan(_ value: JSONValue?) throws -> JSONValue {
        let raw = value == .null ? JSONValue.object([:]) : (value ?? .object([:]))
        guard let fields = raw.objectValue, Set(fields.keys).isSubset(of: ["depth", "criteria"]),
              let depth = (fields["depth"] ?? .text("standard")).stringValue, ["light", "standard", "deep"].contains(depth),
              let criteria = (fields["criteria"] ?? .object([:])).objectValue else { throw invalid }
        for (key, item) in criteria {
            switch key {
            case "breakout": guard [.text("close"), .text("confirmed")].contains(item) else { throw invalid }
            case "min_bullish": guard depth != "light", let n = item.intValue, (1...3).contains(n) else { throw invalid }
            case "min_excess_5": guard item.doubleValue?.isFinite == true else { throw invalid }
            case "min_rvol": guard let n = item.doubleValue, n.isFinite, n >= 0 else { throw invalid }
            default: throw invalid
            }
        }
        return .object(["depth": .text(depth), "criteria": .object(criteria)])
    }

    private static func rules(_ value: JSONValue?, defaults: JSONValue?) throws -> JSONValue {
        let ranges = ["positions": 1...100, "position_pct": 1...100, "reserve_pct": 0...100, "lot": 100...100,
                      "hold_sessions": 1...60, "open_protection_pct": 1...99, "minimum_commission": 0...1_000_000]
        guard var result = defaults?.objectValue, let fields = (value ?? .object([:])).objectValue else { throw invalid }
        for (key, item) in fields {
            guard let n = item.doubleValue, n.isFinite else { throw invalid }
            if let range = ranges[key] {
                guard let int = item.intValue, range.contains(int) else { throw invalid }
            } else if ["stock_exposure_pct", "group_exposure_pct", "gross_exposure_pct"].contains(key) {
                guard (0...100).contains(n), let amount = Decimal(string: String(n), locale: Locale(identifier: "en_US_POSIX")),
                      amount.exponent >= -2 else { throw invalid }
            } else if result[key] == nil || !(0...10000).contains(n) { throw invalid }
            result[key] = item
        }
        for side in ["buy", "sell"] {
            let keys = [side + "_bps", "slippage_bps", "transfer_bps"] + (side == "sell" ? ["sell_tax_bps"] : [])
            guard keys.reduce(0.0, { $0 + (result[$1]?.doubleValue ?? .infinity) }) < 10000 else { throw invalid }
        }
        return .object(result)
    }

    static func spec(_ raw: JSONValue?) throws -> JSONValue {
        let catalog = try NativeWorkspace.resource("StrategyCatalog")
        guard let input = raw?.objectValue, var fields = catalog["defaults"]?.objectValue,
              Set(input.keys).isSubset(of: fields.keys) else { throw invalid }
        fields["rules"] = try rules(input["rules"], defaults: fields["rules"])
        fields["plan"] = try plan(input["plan"])
        for key in ["variant", "require_complete_ranking", "entry_day"] where input[key] != nil { fields[key] = input[key] }
        guard let day = fields["entry_day"]?.stringValue, ["daily","mon","tue","wed","thu","fri"].contains(day),
              case .bool(let strict) = fields["require_complete_ranking"],
              fields["variant"] == .text("top") || (!strict && fields["variant"] == .text("all")) else { throw invalid }
        if let strategy = input["strategy"], strategy != .null {
            guard let item = strategy.objectValue, Set(item.keys).isSubset(of: ["template", "parameters"]),
                  let name = (item["template"] ?? .text("breakout")).stringValue,
                  let schema = catalog["templates"]?[name]?["parameters"]?.objectValue,
                  var params = (item["parameters"] ?? .object([:])).objectValue,
                  Set(params.keys).isSubset(of: schema.keys) else { throw invalid }
            for (key, rule) in schema {
                guard let value = params[key] ?? rule["default"], let n = value.doubleValue,
                      let low = rule["min"]?.doubleValue, let high = rule["max"]?.doubleValue, low <= n, n <= high,
                      rule["integer"] != .bool(true) || value.intValue != nil else { throw invalid }
                params[key] = value
            }
            for (a, b) in [("fast", "slow"), ("oversold", "exit_rsi")] {
                if let x = params[a]?.doubleValue, let y = params[b]?.doubleValue, x >= y { throw invalid }
            }
            fields["strategy"] = .object(["template": .text(name), "parameters": .object(params)])
        }
        return .object(fields)
    }

    private static func source(_ raw: JSONValue?) throws -> JSONValue {
        guard let raw, raw != .null else { return .null }
        guard var ref = raw.objectValue, Set(ref.keys).isSubset(of: ["kind","thread_id","turn_id","title","symbols","completed_at"]),
              ref["kind"] == .text("conversation") || ref["kind"] == .text("report"),
              let symbols = ref["symbols"]?.arrayValue, (1...100).contains(symbols.count) else { throw invalid }
        for (key, limit) in [("thread_id", 100), ("turn_id", 100), ("title", 200)] {
            guard let value = ref[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  (1...limit).contains(value.unicodeScalars.count) else { throw invalid }
            ref[key] = .text(value)
        }
        let pool = try symbols.map { item in
            let code = try MarketSymbol.normalize(item.stringValue ?? "")
            guard try MarketSymbol.tradingCurrency(code) == "CNY" else { throw invalid }
            return code
        }
        ref["symbols"] = .array(Set(pool).sorted().map(JSONValue.text))
        if let stamp = ref.removeValue(forKey: "completed_at"), stamp != .null {
            guard let text = stamp.stringValue, text.count <= 40, let date = try? Date(text, strategy: .iso8601) else { throw invalid }
            ref["completed_at"] = .text(date.ISO8601Format(.init(timeZoneSeparator: .colon,
                                      includingFractionalSeconds: text.contains("."), timeZone: zone)))
        }
        return .object(ref)
    }

    static func publish(_ body: JSONValue?, db: WorkspaceDatabase, scope: [String]) throws -> JSONValue {
        guard let id = body?["id"]?.stringValue, UUID(uuidString: id)?.uuidString.lowercased() == id,
              let base = body?["base_revision"]?.intValue, (0...Int(Int32.max)).contains(base),
              let name = body?["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...80).contains(name.unicodeScalars.count) else { throw invalid }
        let spec = try spec(body?["spec"])
        let query = "SELECT document FROM strategy_definitions WHERE client=? AND account=? AND id=?"
        let args = scope + [id]
        let source: JSONValue
        if base > 0 {
            guard let row = try db.rows(query + " AND revision=?", args + [String(base)]).first else {
                throw APIError.http(status: 404, detail: "找不到该账户的策略版本")
            }
            source = try NativeWorkspace.decode(row["document"])["source"] ?? .null
            if let proposed = body?["source"], proposed != source { throw invalid }
        } else { source = try Self.source(body?["source"]) }
        var draft: Object = ["name": .text(name), "spec": spec, "source": source, "id": .text(id)]
        if let row = try db.rows(query + " ORDER BY revision DESC LIMIT 1", args).first {
            let existing = try NativeWorkspace.decode(row["document"])
            guard let rev = existing["revision"]?.intValue else { throw APIError.invalidResponse }
            if (rev == base || rev == base + 1) && draft.allSatisfy({ existing[$0.key] == $0.value }) { return existing }
            guard rev == base else { throw APIError.http(status: 409, detail: "此策略已有更新版本，请刷新后查看差异。") }
        }
        draft["revision"] = .number(Double(base + 1))
        draft["created"] = .text(Date().ISO8601Format(.init(timeZoneSeparator: .colon, includingFractionalSeconds: true, timeZone: zone)))
        let document = String(decoding: try JSONEncoder().encode(draft), as: UTF8.self)
        try db.rows("INSERT INTO strategy_definitions(client,account,id,revision,document) VALUES(?,?,?,?,?)",
                    args + [String(base + 1), document])
        return .object(draft)
    }
}
