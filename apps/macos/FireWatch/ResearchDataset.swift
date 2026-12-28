import Foundation

struct ResearchDataset {
    typealias Row = [String:JSONValue]
    static let invalid = APIError.http(status:422,detail:"请核对研究 JSON 的标的、日期、数值、来源与披露时间。")
    let cutoff:Date
    let plan:JSONValue
    var records = [JSONValue]()
    var notes = [String]()
    var valuations = [String:[Double?]]()

    static func time(_ value:JSONValue?,local:Bool = false) throws -> Date {
        guard var stamp = value?.stringValue else { throw invalid }
        if local && stamp.wholeMatch(of:/\d{4}-\d\d-\d\d[T ]\d\d:\d\d:\d\d/) != nil {
            stamp = stamp.replacingOccurrences(of:" ",with:"T")+"+08:00"
        }
        guard stamp.wholeMatch(of:/.*(?:Z|[+-][0-9]{2}:[0-9]{2})/) != nil,
              let result = try? Date(stamp,strategy:Date.ISO8601FormatStyle(includingFractionalSeconds:stamp.contains("."))) else { throw invalid }
        return result
    }

    func day(_ value:JSONValue?) throws -> String {
        guard let text = value?.stringValue,(try? PortfolioHistory.parseDay(text)) != nil else { throw Self.invalid }
        return text
    }

    func list(_ value:JSONValue?) throws -> [JSONValue] {
        guard let rows = (value ?? .array([])).arrayValue else { throw Self.invalid }
        return rows
    }

    func bars(_ value:JSONValue?,minutes:Bool = false) throws -> [Bar] {
        var output = [Bar](), seen = Set<String>()
        for row in try list(value) {
            var input = row.objectValue ?? [:]
            let stamp:Date
            if minutes {
                stamp = try Self.time(row["time"],local:true)
                input["time"] = .text(stamp.ISO8601Format(PortfolioHistory.stampFormat))
            } else {
                let date = try day(row["date"])
                stamp = try PortfolioHistory.parseDay(date).addingTimeInterval(54000)
                input["time"] = .text(date)
            }
            guard stamp <= cutoff else { continue }
            guard let bar = Bar(value:.object(input)), bar.low > 0,bar.low <= min(bar.open,bar.close),
                  bar.high >= max(bar.open,bar.close),bar.volume >= 0,seen.insert(bar.time).inserted else { throw Self.invalid }
            output.append(bar)
        }
        return output.sorted { $0.time < $1.time }
    }

    mutating func record(_ symbol:String,_ channel:String,_ date:String?,_ source:JSONValue? = nil,_ context:String? = nil) {
        guard let date else { return }
        var row:Row = ["symbol":.text(symbol),"channel":.text(channel),"provider":.text("dataset"),"date":.text(date),
                       "status":.text("available"),"stale":.bool(false)]
        row["title"] = source?["title"]
        row["url"] = source?["url"]
        row["context"] = context.map(JSONValue.text)
        records.append(.object(row))
    }

    func source(_ value:JSONValue?) throws -> Date {
        guard let title = value?["title"]?.stringValue,(1...240).contains(title.trimmingCharacters(in:.whitespacesAndNewlines).count),
              let raw = value?["url"]?.stringValue,raw.count <= 900,!raw.contains(where:\.isWhitespace),
              let url = URL(string:raw),url.scheme=="https",url.host?.isEmpty == false,url.user == nil,url.password == nil else { throw Self.invalid }
        return try Self.time(value?["published_at"])
    }

    func amount(_ value:JSONValue?,positive:Bool = false) throws -> Double? {
        if value == nil || value == .null { return nil }
        guard case .number(let n) = value,n.isFinite,!positive || n >= 0 else { throw Self.invalid }
        return n
    }

    mutating func financials(_ item:JSONValue,_ symbol:String) throws {
        let stamp = try source(item["filing"])
        guard stamp <= cutoff else { return }
        let period = try day(item["period_end"])
        guard period <= stamp.ISO8601Format(PortfolioHistory.dayFormat) else { throw Self.invalid }
        record(symbol,"filing",stamp.ISO8601Format(PortfolioHistory.stampFormat),item["filing"],"财报期末 "+period)
        let ttm = try amount(item["ttm_adjusted_profit_cny"])
        let profit = try amount(item["adjusted_profit_cny"])
        let previous = try amount(item["prior_year_adjusted_profit_cny"])
        let quarter = try amount(item["latest_quarter_adjusted_profit_cny"])
        let cash = try amount(item["operating_cash_flow_cny"])
        let capex = try amount(item["cash_capex_cny"],positive:true)
        let receivables = try amount(item["receivables_cny"],positive:true)
        var lines = [symbol+" · 财报期末 "+period]
        if let cap = item["market_cap"],cap != .null {
            let date = try day(cap["date"]),published = try source(cap["source"])
            let close = try PortfolioHistory.parseDay(date).addingTimeInterval(54000)
            guard published >= close else { throw Self.invalid }
            if published <= cutoff {
                guard let value = try amount(cap["amount_cny"]),value>0 else { throw Self.invalid }
                if stamp <= close {
                    let pe = ttm.flatMap { $0 > 0 ? value/$0:nil }
                    valuations[date+" / "+period,default:[]].append(pe)
                    lines.append(pe.map { String(format:"PE %.2f 倍",$0) } ?? (ttm == nil ? "PE 缺少利润":"PE N/M"))
                    record(symbol,"market_cap",published.ISO8601Format(PortfolioHistory.stampFormat),cap["source"],date)
                } else { lines.append("估值口径待核验 · 财报披露晚于估值日收盘") }
            }
        }
        if let profit,let previous, previous>0 { lines.append(String(format:"同比 %+.2f%%",(profit/previous-1)*100)) }
        if let quarter,let ttm,ttm>0 { lines.append(String(format:"最近单季占 TTM %.2f%%",quarter/ttm*100)) }
        if let cash,let capex {
            let diff = ((cash-capex)/10000).formatted(.number.locale(Locale(identifier:"en_US")).precision(.fractionLength(2)))
            lines.append("经营现金流与资本开支两者差额 \(diff) 万元")
        }
        if let receivables { lines.append(String(format:"应收 %.2f 万元",receivables/10000)) }
        let flags = ["distorted_base":"同期基数失真","consolidation_change":"合并范围变化","non_operating_gain":"非经常性收益需复核"]
        for flag in try list(item["flags"]) {
            guard let label = flags[flag.stringValue ?? ""] else { throw Self.invalid }
            lines.append(label)
        }
        notes.append(lines.joined(separator:" · "))
    }

    mutating func supplementary(_ item:JSONValue,_ symbol:String) throws {
        if let data = item["fundamentals"],data != .null { try financials(data,symbol) }
        let labels = ["relationship":"合作或关联线索","product":"具体产品或供货证据","tender":"招标","award_candidate":"中标候选",
                      "award":"中标","signed":"已签约","delivery":"已交付","revenue":"已确认收入","cash":"已回款"]
        for event in try list(item["contracts"]) {
            let stamp = try source(event["source"])
            guard stamp <= cutoff else { continue }
            guard let stage = labels[event["stage"]?.stringValue ?? ""],let subject = event["subject"]?.stringValue,
                  (1...240).contains(subject.count),let title = event["source"]?["title"]?.stringValue,
                  let url = event["source"]?["url"]?.stringValue else { throw Self.invalid }
            let date = stamp.ISO8601Format(PortfolioHistory.stampFormat)
            record(symbol,"contract",date,event["source"],stage+" · "+subject)
            let value = try amount(event["amount_cny"],positive:true)
            let description = value.map { String(format:" · 该阶段已披露金额 %.2f 万元",$0/10000) } ?? ""
            notes.append("\(symbol) · \(stage) · \(subject)\(description)\n\(title) · \(date.prefix(16))+08:00 · \(url)")
        }
        let calendar = try list(item["trading_dates"]).map { try day($0) }.sorted()
        var limits = [String:Bool]()
        for row in try list(item["limit_rows"]) {
            let date = try day(row["date"])
            guard try PortfolioHistory.parseDay(date).addingTimeInterval(54000) <= cutoff else { continue }
            guard let close = try amount(row["close"]),let upper = try amount(row["limit_up"]),upper>0,limits[date]==nil else { throw Self.invalid }
            limits[date] = close >= upper
        }
        if let last = limits.keys.max() {
            record(symbol,"limits",last)
            var streak = 0,highest = 0
            let dates = calendar.isEmpty ? limits.keys.sorted() : calendar.filter { $0 <= last }
            for date in dates.suffix(60) {
                streak = limits[date] == true ? (calendar.isEmpty ? 1:streak+1) : 0
                highest = max(highest,streak)
            }
            notes.append("\(symbol) · \(last) 已核验 \(streak) 板 · 窗口内已核验最长 \(highest) 板")
        }
        if plan["depth"] == .text("light") { return }
        guard let rows = item["minute_flow"] else { return }
        guard case .bool(let cumulative) = item["cumulative_flow"] ?? .bool(true) else { throw Self.invalid }
        try flows(try list(rows),symbol,cumulative,item["flow_unit"]?.stringValue ?? "单位未注明")
    }

    mutating func flows(_ rows:[JSONValue],_ symbol:String,_ cumulative:Bool,_ unit:String) throws {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = NativeStrategy.zone
        var values = [Date:[Double]]()
        for row in rows {
            let stamp = try Self.time(row["time"],local:true)
            guard stamp <= cutoff else { continue }
            let seconds = stamp.timeIntervalSince(calendar.startOfDay(for:stamp))
            guard seconds.truncatingRemainder(dividingBy:60) == 0 else { throw Self.invalid }
            let minute = Int(seconds)/60
            guard (571...690).contains(minute) || (781...900).contains(minute) else { continue }
            let fields = try ["large","super_large","medium","small"].compactMap { try amount(row[$0]) }
            guard fields.count == 4,values[stamp] == nil || values[stamp] == fields else { throw Self.invalid }
            values[stamp] = fields
        }
        guard let latest = values.keys.max() else { return }
        record(symbol,"flow",latest.ISO8601Format(PortfolioHistory.stampFormat))
        let days = Set(values.keys.map { calendar.startOfDay(for:$0) })
        guard let day = days.filter({ $0.addingTimeInterval(585*60) <= cutoff }).max() else { return }
        func time(_ minute:Int) -> Date { day.addingTimeInterval(Double(minute*60)) }
        func main(_ minute:Int) -> Double? { values[time(minute)].map { $0[0]+$0[1] } }
        for period in [15,30,60] {
            let ends = [570,780].flatMap { start in stride(from:start+period,through:start+120,by:period) }
            guard let end = ends.last(where:{ time($0) <= cutoff }) else {
                notes.append("\(symbol) · \(period) 分钟分单净额 · —")
                continue
            }
            let start = end-period
            let net:Double?
            if cumulative {
                // 午后累计值延续早盘，首段扣除 11:30 的累计额。
                let anchor = start == 570 ? 0 : main(start == 780 ? 690:start)
                net = anchor.flatMap { base in main(end).map { $0-base } }
            } else {
                let inputs = ((start+1)...end).compactMap(main)
                net = inputs.count == period ? inputs.reduce(0,+) : nil
            }
            guard net?.isFinite != false else { throw Self.invalid }
            let result = net.map { String(format:"%+.2f",$0) } ?? "—"
            let stamp = time(end).ISO8601Format(PortfolioHistory.stampFormat)
            notes.append("\(symbol) · \(period) 分钟分单净额 · \(stamp.prefix(16)) · \(result) \(unit)")
        }
        notes.append("按来源口径合计超大单与大单，缺少区间数据时显示 —。")
    }
}


extension ResearchDataset {
    static func evaluate(_ body:JSONValue,refs:[JSONValue]) throws -> JSONValue {
        guard let query = body["question"]?.stringValue,let document = body["dataset"],
              let items = document["instruments"]?.objectValue,(1...8000).contains(items.count),
              try JSONEncoder().encode(document).count <= 32*1024*1024 else { throw invalid }
        for (id,data) in items {
            guard NativeFeed.domestic(id),try MarketSymbol.normalize(id)==id,data.objectValue != nil else { throw invalid }
        }
        let request = try NativeResearch(query,selected:items.keys.sorted(),imported:true) { _ in throw invalid }
        guard request.skill == nil || request.skill?["accepts_dataset"] == .bool(true),
              request.symbols.contains(where:{ items[$0] != nil }),
              let skill = try NativeWorkspace.resource("ResearchCatalog")["skills"]?.arrayValue?.first(where: { $0["accepts_dataset"] == .bool(true) }) else {
            throw invalid
        }
        var file = try ResearchDataset(cutoff:time(document["as_of"]),plan:NativeStrategy.plan(body["plan"]))
        return try file.screen(request,items,document,skill,refs)
    }

    private mutating func screen(_ request:NativeResearch,_ items:Row,_ document:JSONValue,_ skill:JSONValue,_ refs:[JSONValue]) throws -> JSONValue {
        let index = try bars(document["benchmark_daily"])
        let benchmark = Dictionary(uniqueKeysWithValues:index.map { ($0.time,$0.close) })
        let scope = request.scope == "自选池（非全市场）" ? "导入文件样本":request.scope+" · 导入文件"
        var rows = [Row]()
        for symbol in request.symbols {
            try Task.checkCancellation()
            guard let data = items[symbol] else {
                rows.append(["symbol":.text(symbol),"reason":.text("导入文件缺少该标的")])
                continue
            }
            let daily = try bars(data["daily"])
            let minute = try plan["depth"] == .text("light") ? []:bars(data["m15"],minutes:true)
            let close = Dictionary(minute.map { (String($0.time.prefix(16)),$0.close) },uniquingKeysWith:{ _,last in last })
            let trend = PortfolioSimulation.trend(close,days:daily.map(\.time))
            var row = PortfolioSimulation.candidate(symbol:symbol,bars:daily,benchmark:benchmark,trend:trend)
            row["adjustment"] = data["daily_adjustment"] ?? .null
            rows.append(row)
            record(symbol,"daily",daily.last?.time)
            record(symbol,"intraday",minute.last?.time)
            try supplementary(data,symbol)
            if plan["depth"] == .text("deep") {
                let history = NativeResearch.history(daily)
                notes.append("\(symbol) · 同口径突破 \(history["count"]?.intValue ?? 0) 次 · 可核验分钟周期 \(trend.1) 个")
            }
        }
        record(PortfolioHistory.benchmark,"benchmark",index.last?.time)
        guard var snapshot = NativeTracking.snapshot(rows,plan:plan,stamp:cutoff).objectValue else { throw Self.invalid }
        snapshot["provider"] = .text("dataset")
        snapshot["scope"] = .text(scope)
        let artifact = JSONValue.object(snapshot)
        var lines = ["\(scope) · 共 \(items.count) 只 · 截止 \(cutoff.ISO8601Format(PortfolioHistory.stampFormat))"]
        if let origin = document["source"]?.stringValue { lines.append(String(origin.prefix(350))) }
        if let latest = snapshot["trading_date"]?.stringValue { lines.append("最近可核验日线 "+latest) }
        if !notes.isEmpty { lines += ["基本面与合同证据、交易记录"]+notes }
        for key in valuations.keys.sorted() {
            let sample = valuations[key] ?? [], values = sample.compactMap { $0 }.sorted()
            guard sample.count >= 2,!values.isEmpty else { continue }
            let median = (values[(values.count-1)/2]+values[values.count/2])/2
            lines.append("同日同财报期估值横评 · \(key) · 正盈利 \(values.count)/\(sample.count) 只 · "+String(format:"样本 PE 中位数 %.2f 倍",median))
        }
        lines.append(NativeTracking.report(artifact,question:request.question,scope:scope))
        let report = try lines.joined(separator:"\n")+NativeReports.bibliography(refs)
        let title = skill.objectValue?.filter { ["id","name","version"].contains($0.key) } ?? [:]
        return .object(["report":.text(report),"scope":.text(scope),"skill":.object(title),"artifact":artifact,
                        "records":.array(records),"report_citations":.array(refs)])
    }
}
