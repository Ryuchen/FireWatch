import Foundation

struct NativeBrief {
    typealias Row = [String:JSONValue]
    let market: Market
    let kind: String
    let watch: [String]
    let boards: [String]
    let sectors: [String:[String]]
    let daily: Bool
    let model: Bool
    let target: String?
    let zone: TimeZone
    let anchor: String
    static let invalid = APIError.http(status:422,detail:"请核对观测报告的市场、标的和日期。")

    init(_ body: JSONValue, now: Date = Date()) throws {
        let catalog = try NativeWorkspace.resource("ResearchCatalog")
        guard let key = body["market"]?.stringValue, let market = Market(rawValue:key),
              let kind = body["kind"]?.stringValue, ["pre","post"].contains(kind),
              case .bool(let daily) = body["daily"] ?? .bool(true), case .bool(let model) = body["model"] ?? .bool(false),
              let list = (body["watch"] ?? .array([])).arrayValue, list.count <= 20,
              let raw = (body["boards"] ?? .array([])).arrayValue,
              let samples = catalog["research"]?["sectors"]?.objectValue, raw.count <= samples.count,
              let anchor = market == .CN ? "sh000300" : market.indices.first,
              let name = ["CN":"Asia/Shanghai","US":"America/New_York","HK":"Asia/Hong_Kong","JP":"Asia/Tokyo",
                          "KR":"Asia/Seoul","SG":"Asia/Singapore"][key], let zone = TimeZone(identifier:name) else { throw Self.invalid }
        self.zone = zone
        self.anchor = anchor
        self.market = market
        self.kind = kind
        self.daily = daily
        self.model = model
        var seen = Set<String>(), symbols = [String](), areas = [String]()
        for item in list {
            guard let raw = item.stringValue, raw.count <= 14 else { throw Self.invalid }
            let id = try MarketSymbol.normalize(raw)
            if market.indices.contains(id) || (try? MarketSymbol.tradingCurrency(id)) == market.currency,
               seen.insert(id).inserted { symbols.append(id) }
        }
        for item in raw {
            guard let board = item.stringValue, samples[board] != nil else { throw Self.invalid }
            if market == .CN && !areas.contains(board) { areas.append(board) }
        }
        watch = symbols
        boards = areas
        sectors = samples.mapValues { $0.arrayValue?.compactMap { $0["symbol"]?.stringValue } ?? [] }
        var clock = Calendar(identifier:.gregorian)
        clock.timeZone = zone
        let format = Date.ISO8601FormatStyle(timeZone:zone).year().month().day()
        if kind == "post" { target = nil }
        else if market == .CN {
            let start = clock.startOfDay(for:now)
            var next: String?
            for offset in 0..<15 {
                let opening = start.addingTimeInterval(Double(offset*86400+33300))
                let day = opening.ISO8601Format(format)
                guard let closed = catalog["holidays"]?[String(day.prefix(4))]?.arrayValue else { break }
                if opening > now && !clock.isDateInWeekend(opening) && !closed.contains(.text(day)) { next = day; break }
            }
            guard let next else { throw PortfolioHistory.Missing.calendar }
            target = next
        } else {
            guard let day = body["plan_day"]?.stringValue, let date = try? Date(day,strategy:format),
                  date.ISO8601Format(format) == day, !clock.isDateInWeekend(date), date >= clock.startOfDay(for:now) else { throw Self.invalid }
            target = day
        }
    }

    func snapshot(_ db: WorkspaceDatabase, scope: [String], day: String?) throws -> JSONValue {
        guard try db.rows("SELECT 1 FROM station_deleted WHERE client=? AND account=?",scope).isEmpty else { throw APIError.unauthorized }
        let paper = try NativePaper(db:db,owner:scope[0],account:scope[1]).execute(.account,body:nil)
        let wallets = paper["wallets"]?.arrayValue?.filter { $0["currency"] == .text(market.currency) } ?? []
        let positions = paper["positions"]?.arrayValue?.filter { $0["currency"] == .text(market.currency) } ?? []
        let args = scope+[market.currency]
        let recent = try db.rows("""
            SELECT id,symbol,currency,side,quantity,price,realized,filled_at FROM paper_fills
            WHERE client=? AND account=? AND currency=? ORDER BY id DESC LIMIT 8
            """,args)
        var latest = Row()
        for row in try db.rows("SELECT symbol,MAX(id) AS id FROM paper_fills WHERE client=? AND account=? AND currency=? GROUP BY symbol",args) {
            if let key = row["symbol"]?.stringValue { latest[key] = row["id"] }
        }
        var data: Row = ["positions":.array(positions),"wallets":.array(wallets),"latest":.object(latest),
                         "fills":.array(recent.map(JSONValue.object))]
        if kind == "post", let day {
            let format = Date.ISO8601FormatStyle(timeZone:zone).year().month().day()
            let seconds = market == .CN ? 33300 : [.HK,.US].contains(market) ? 34200 : 32400
            let time = try Date(day,strategy:format).addingTimeInterval(Double(seconds))
            let cutoff = time.ISO8601Format(PortfolioHistory.stampFormat)
            if let saved = try db.rows("""
                SELECT id,report FROM station_reports WHERE client=? AND account=? AND kind='pre'
                AND session_day=? AND created_at<? AND coalesce(json_extract(report,'$.market'),'CN')=? ORDER BY id DESC LIMIT 1
                """,scope+[day,cutoff,market.rawValue]).first {
                var plan = try NativeWorkspace.decode(saved["report"]).objectValue ?? [:]
                plan["id"] = saved["id"]
                data["plan"] = .object(plan)
            }
        }
        return .object(data)
    }

    func save(_ report: JSONValue, against expected: JSONValue, db: WorkspaceDatabase, scope: [String]) throws -> JSONValue {
        let day = report["session_day"]?.stringValue
        guard var copy = report.objectValue, let stamp = copy["generated_at"]?.stringValue,
              try snapshot(db,scope:scope,day:day) == expected else {
            throw APIError.http(status:409,detail:"持仓或盘前计划已变化，请重新生成。")
        }
        try Task.checkCancellation()
        guard let origin = copy["origin"]?.stringValue, ["manual","scheduled"].contains(origin) else { throw Self.invalid }
        let json = String(decoding:try JSONEncoder().encode(report),as:UTF8.self)
        try db.rows("""
            INSERT INTO station_reports(client,account,kind,session_day,origin,created_at,report) VALUES(?,?,?,NULLIF(?,''),?,?,?)
            """,scope+[kind,day ?? "",origin,stamp,json])
        copy["id"] = try db.rows("SELECT last_insert_rowid() AS id").first?["id"]
        return .object(copy)
    }

    static func metrics(_ bars: [Bar], source: JSONValue) -> Row {
        guard let last = bars.last else { return [:] }
        var row: Row = ["date":.text(last.time),"close":.number(last.close),"volume":.number(last.volume),"source":source]
        let prior = bars.dropLast().suffix(20)
        if let previous = prior.last {
            row["previous_date"] = .text(previous.time)
            row["previous"] = .number(previous.close)
        }
        if prior.count == 20 {
            let sorted = prior.map(\.volume).sorted()
            let median = (sorted[9]+sorted[10])/2
            row["range_low"] = prior.map(\.low).min().map(JSONValue.number)
            row["range_high"] = prior.map(\.high).max().map(JSONValue.number)
            if median > 0 {
                row["volume_ratio"] = rounded(last.volume/median)
                row["volume_threshold"] = .number(median*1.5)
            }
        }
        return row
    }

    static func rounded(_ value: Double) -> JSONValue { .number((value*100).rounded(.toNearestOrEven)/100) }

    func read(_ id: String, feed: NativeFeed?) async throws -> Row {
        guard daily, let feed, let series = NativeSeries("/api/market/series?symbol=\(id)&period=day&adjustment=raw") else { return [:] }
        do {
            let value = try await feed.series(series)
            guard value["adjustment"] == .text("raw"), value["stale"] == .bool(false), let bars = value["rows"]?.arrayValue else { return [:] }
            return Self.metrics(bars.compactMap(Bar.init(value:)),source:value["source"] ?? .null)
        } catch {
            try Task.checkCancellation()
            return [:]
        }
    }

    func collect(_ input: JSONValue, index: Row, feed: NativeFeed?, deadline: Date? = nil) async throws -> [String:Row] {
        var metrics = [anchor:index]
        let planned = input["plan"]?["conditions"]?.arrayValue?.compactMap { $0["symbol"]?.stringValue } ?? []
        for symbol in universe(input) + planned where metrics[symbol] == nil {
            try Task.checkCancellation()
            if let deadline, Date() >= deadline { throw URLError(.timedOut) }
            metrics[symbol] = try await read(symbol,feed:feed)
        }
        return metrics
    }

    func universe(_ input: JSONValue) -> [String] {
        var seen = Set<String>()
        let held = input["positions"]?.arrayValue?.prefix(36).compactMap { $0["symbol"]?.stringValue } ?? []
        return (held + watch + boards.flatMap { sectors[$0] ?? [] }).filter { seen.insert($0).inserted }
    }

    func compile(_ input: JSONValue, metrics: [String:Row], now: Date) throws -> Row {
        let index = metrics[anchor] ?? [:]
        let reference = metrics.keys.sorted().compactMap { metrics[$0] }.reduce(index) { current,next in
            (current["date"]?.stringValue ?? "") < (next["date"]?.stringValue ?? "") ? next : current
        }
        let date = reference["date"] ?? .null
        let day = target ?? index["date"]?.stringValue
        let holdings = input["positions"]?.arrayValue ?? []
        let held = Set(holdings.compactMap { $0["symbol"]?.stringValue })
        func prior(_ row:Row) -> Double? {
            guard date != .null, row["date"] == date, let previous = reference["previous_date"], previous == row["previous_date"] else { return nil }
            return row["previous"]?.doubleValue
        }
        var conditions = [JSONValue]()
        var observations = universe(input).map { symbol -> Row in
            let row = metrics[symbol] ?? [:], aligned = date != .null && metrics[symbol]?["date"] == date
            let tags = boards.filter { sectors[$0]?.contains(symbol) == true }
            var item: Row = ["symbol":.text(symbol),"watch":.bool(watch.contains(symbol)),"held":.bool(held.contains(symbol)),
                             "boards":.array(tags.map(JSONValue.text)),"date":row["date"] ?? .null,"source":row["source"] ?? .null,
                             "aligned":.bool(aligned),"close":row["close"] ?? .null,"change_pct":.null,"fill_id":input["latest"]?[symbol] ?? .null]
            for key in ["range_high","range_low","volume_ratio"] { item[key] = aligned ? (row[key] ?? .null) : .null }
            if let old = prior(row), old > 0, let close = row["close"]?.doubleValue { item["change_pct"] = Self.rounded(100*(close/old-1)) }
            if aligned, let target, let basis = date.stringValue, basis < target {
                for (code,field) in [("upper","range_high"),("lower","range_low"),("volume","volume_threshold")] {
                    if let value = row[field], value != .null {
                        conditions.append(.object(["symbol":.text(symbol),"code":.text(code),"threshold":value,"basis_day":date]))
                    }
                }
            }
            return item
        }
        if kind == "post" {
            observations.sort { a,b in
                for flag in ["held","watch"] where a[flag] != b[flag] { return a[flag] == .bool(true) }
                return abs(a["change_pct"]?.doubleValue ?? 0) > abs(b["change_pct"]?.doubleValue ?? 0)
            }
        }
        let areas = boards.map { board -> JSONValue in
            let members = sectors[board] ?? []
            let values: [(String,Double)] = members.compactMap { id in
                guard let pct = observations.first(where:{ $0["symbol"] == .text(id) })?["change_pct"]?.doubleValue else { return nil }
                return (id,pct)
            }.sorted { $0.1 < $1.1 }
            let mean = values.isEmpty ? JSONValue.null : Self.rounded(values.reduce(0) { $0+$1.1 } / Double(values.count))
            return .object(["name":.text(board),"date":date,"count":.number(Double(members.count)),"covered":.number(Double(values.count)),
                            "up":.number(Double(values.filter { $0.1 > 0 }.count)),"down":.number(Double(values.filter { $0.1 < 0 }.count)),
                            "average":mean,"leader":values.last.map { .text($0.0) } ?? .null,"laggard":values.first.map { .text($0.0) } ?? .null])
        }
        var positions = try holdings.map { position -> Row in
            guard var item = position.objectValue, let id = item["symbol"]?.stringValue, let quantity = item["quantity"]?.intValue,
                  let basis = item["basis"]?.intValue else { throw Self.invalid }
            let row = metrics[id] ?? [:]
            item["date"] = row["date"] ?? .null
            item["fill_id"] = input["latest"]?[id] ?? .null
            for key in ["value","unrealized","daily_move","return_pct","weight_pct"] { item[key] = .null }
            if date != .null, row["date"] == date, let close = row["close"]?.doubleValue {
                func cents(_ price:Double) throws -> Int { try PortfolioSimulation.integer(PortfolioSimulation.decimal(price)*Decimal(quantity)*100) }
                let value = try cents(close), profit = value-basis
                item["value"] = .number(Double(value))
                item["unrealized"] = .number(Double(profit))
                if basis > 0 { item["return_pct"] = Self.rounded(100*Double(profit)/Double(basis)) }
                if let old = prior(row) { item["daily_move"] = .number(Double(value - (try cents(old)))) }
            }
            return item
        }
        let currency = JSONValue.text(market.currency)
        var wallets = [JSONValue](), risks = [JSONValue]()
        if var wallet = input["wallets"]?.arrayValue?.first?.objectValue, let cash = wallet["cash"]?.doubleValue,
           let contributions = wallet["net_contributions"]?.doubleValue {
            let all = positions.count, marked = positions.compactMap { $0["value"]?.doubleValue }
            let moves = positions.compactMap { $0["daily_move"]?.doubleValue }
            let total = marked.reduce(0,+), complete = all == marked.count
            wallet["date"] = date
            wallet["positions"] = .number(Double(all))
            wallet["priced"] = .number(Double(marked.count))
            wallet["daily_priced"] = .number(Double(moves.count))
            wallet["value"] = complete ? .number(total) : .null
            wallet["equity"] = complete ? .number(cash+total) : .null
            wallet["total_return"] = complete ? .number(cash+total-contributions) : .null
            wallet["unrealized"] = complete ? .number(positions.reduce(0) { $0+($1["unrealized"]?.doubleValue ?? 0) }) : .null
            wallet["daily_move"] = moves.isEmpty ? .null : .number(moves.reduce(0,+))
            wallets.append(.object(wallet))
            for (label,count,n) in [("coverage",all,marked.count),("daily_gap",marked.count,moves.count)] where count > n {
                risks.append(.object(["code":.text(label),"currency":currency,"count":.number(Double(count)),"missing":.number(Double(count-n))]))
            }
            func flag(_ row:Row,_ key:String,_ code:String) {
                risks.append(.object(["code":.text(code),"symbol":row["symbol"] ?? .null,"currency":currency,
                                      "pct":row[key] ?? .null,"fill_id":row["fill_id"] ?? .null]))
            }
            if complete && total > 0 {
                for i in positions.indices {
                    let value = positions[i]["value"]?.doubleValue ?? 0
                    positions[i]["weight_pct"] = Self.rounded(100*value/total)
                }
                if let top = positions.max(by:{ ($0["value"]?.doubleValue ?? 0) < ($1["value"]?.doubleValue ?? 0) }),
                   (top["weight_pct"]?.doubleValue ?? 0) >= 40 { flag(top,"weight_pct","concentration") }
            }
            let losses = positions.filter { ($0["return_pct"]?.doubleValue ?? 0) <= -8 }
            for item in losses.sorted(by:{ ($0["return_pct"]?.doubleValue ?? 0) < ($1["return_pct"]?.doubleValue ?? 0) }).prefix(2) {
                flag(item,"return_pct","drawdown")
            }
        }
        positions.sort { ($0["value"]?.doubleValue ?? .infinity) > ($1["value"]?.doubleValue ?? .infinity) }
        let ref: JSONValue = .object(["date":date,"previous_date":reference["previous_date"] ?? .null,
                                     "benchmark":index["date"] == date && date != .null ? .text(anchor) : .null])
        var report: Row = ["version":.number(1),"kind":.text(kind),"market":.text(market.rawValue),"origin":.text("manual"),
                           "generated_at":.text(now.ISO8601Format(PortfolioHistory.stampFormat)),"session_day":day.map(JSONValue.text) ?? .null,
                           "daily_enabled":.bool(daily),"market_dates":.object([market.currency:ref]),"watch_count":.number(Double(watch.count)),
                           "holding_count":.number(Double(held.count)),"wallets":.array(wallets),"positions":.array(positions.prefix(60).map(JSONValue.object)),
                           "risks":.array(risks),"observations":.array(observations.map(JSONValue.object)),"sectors":.array(areas),
                           "fills":input["fills"] ?? .array([]),"model":.object(["status":.text("off")])]
        if kind == "pre" { report["conditions"] = .array(conditions) }
        else if let plan = input["plan"] {
            let checks = try (plan["conditions"]?.arrayValue ?? []).map { condition -> JSONValue in
                guard var row = condition.objectValue, let id = row["symbol"]?.stringValue, let code = row["code"]?.stringValue,
                      let threshold = row["threshold"]?.doubleValue else { throw Self.invalid }
                row["fill_id"] = input["latest"]?[id] ?? .null
                row["status"] = .text("unverified")
                row["actual"] = .null
                row["source"] = .null
                if let metric = metrics[id], metric["date"]?.stringValue == day,
                   let actual = metric[code == "volume" ? "volume":"close"]?.doubleValue {
                    let met = code == "volume" ? actual >= threshold : code == "upper" ? actual > threshold : actual < threshold
                    row["actual"] = .number(actual)
                    row["source"] = metric["source"]
                    row["status"] = .text(met ? "triggered":"follow")
                }
                return .object(row)
            }
            report["comparison"] = .object(["status":.text("matched"),"plan_id":plan["id"] ?? .null,
                                              "plan_time":plan["generated_at"] ?? .null,"checks":.array(checks)])
        } else { report["comparison"] = .object(["status":.text("missing_plan"),"checks":.array([])]) }
        return report
    }
}

extension NativeBrief {
    func publicMaterial(_ report: Row) -> JSONValue? {
        let allowed: Set<String> = ["symbol","date","close","change_pct","range_low","range_high","volume_ratio"]
        let selected = Set(watch + boards.flatMap { sectors[$0] ?? [] })
        let items = (report["observations"]?.arrayValue ?? []).compactMap { row -> JSONValue? in
            guard row["aligned"] == .bool(true), let id = row["symbol"]?.stringValue, selected.contains(id) else { return nil }
            return .object(row.objectValue?.filter { allowed.contains($0.key) } ?? [:])
        }
        guard !items.isEmpty else { return nil }
        return .object(["kind":.text(kind),"market":.array(items),"sector_samples":report["sectors"] ?? .array([])])
    }

    @MainActor
    static func summarize(_ material: JSONValue, profile: NativeModels.Profile, agent: JSONValue) async throws -> JSONValue {
        let instructions = """
        只根据给定公开行情事实，用简体中文写一段 250 字以内的研究摘要。盘前给观察条件，盘后归纳走势和待验证事项。
        区分交易日和样本覆盖。禁止推断持仓、投资者身份、未提供的新闻或给出买卖指令。只输出纯文本。
        以下可编辑研究配置服从上述规则。
        \(try NativeResearch.profile(agent))
        """
        let content = String(decoding:try JSONEncoder().encode(material),as:UTF8.self)
        let frame: JSONValue = .object(["instructions":.text(instructions),"content":.text(content)])
        var output = ""
        do {
            try await profile.stream(frame,effort:nil,timeout:18) { text in
                output += text.prefix(max(0,1800-output.count))
            }
        } catch {
            try Task.checkCancellation()
            return .object(["status":.text("unavailable")])
        }
        let text = output.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { return .object(["status":.text("unavailable")]) }
        return .object(["status":.text("done"),"name":.text(profile.model),"text":.text(text),
                        "agent":.object(["name":agent["name"] ?? .null,"revision":agent["revision"] ?? .null])])
    }
}
