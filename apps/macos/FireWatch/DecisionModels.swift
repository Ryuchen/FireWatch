import Foundation

enum DecisionAction: String, CaseIterable, Codable, Sendable {
    case watch = "观望", pass = "放弃", buy = "买入", add = "加仓", hold = "持有", reduce = "减仓", exit = "退出"

    var side: String? {
        switch self {
        case .buy, .add: "buy"
        case .reduce, .exit: "sell"
        default: nil
        }
    }
    var needsBudget: Bool { side != nil || self == .hold }
}

struct DecisionRef: Codable, Hashable, Sendable {
    let id: String
    let revision: Int
    var title: String { "V\(revision)" }
}

struct DecisionEvidence: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, CaseIterable, Codable, Sendable {
        case fact = "事实", opinion = "个人判断", inference = "模型推断", counter = "反证", gap = "待核实"
    }
    enum Source: String, Codable, Sendable {
        case manual = "手动记录", chat = "研究回答", quote = "行情", mind = "脑图", report = "研报索引", lesson = "复盘经验", chart = "图表", brief = "简报", background = "市场背景"
    }
    var id = UUID()
    var kind: Kind = .opinion
    var text: String
    var source: Source = .manual
    var key: String?
    var version: Int?
    var origin = ""
    var occurred: String?
    var known: String?
    var saved: String?
    var localOnly = false

    var reportURL: URL? {
        guard source == .chat || source == .report, let url = URL(string:origin),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }
}

struct DecisionPlan: Codable, Equatable, Sendable {
    var format = 1
    var symbol: String
    var origin = "手动建档"
    var thesis = ""
    var reason = ""
    var counter = ""
    var invalidation = ""
    var change = ""
    var tags = ""
    var action: DecisionAction = .watch
    var evidence: [DecisionEvidence] = []
    var due = ""
    var expires = ""
    var quantity: Int?
    var budgetCents: Int?
    var referencePrice = ""
    var closeAbove = ""
    var volumeBreakout = false
    var weightLimit: Int?
    var announcements = false
    var probability: Int?
    var criterion = ""
    var marketContext = ""
    var projection: DecisionBudget?

    var monitorsMarket: Bool { !closeAbove.isEmpty || volumeBreakout || weightLimit != nil || announcements }
    var currency: String { (try? MarketSymbol.tradingCurrency(symbol)) ?? "—" }

    func day(_ date: Date) -> String {
        date.ISO8601Format(.init(timeZone: NativePaper.zones[currency].flatMap(TimeZone.init(identifier:)) ?? NativeStrategy.zone).year().month().day())
    }

    func marketTime(_ value: String) -> String {
        guard let date = try? ResearchDataset.time(.text(value)) else { return value }
        let zone = NativePaper.zones[currency].flatMap(TimeZone.init(identifier:)) ?? NativeStrategy.zone
        return date.ISO8601Format(.init(dateTimeSeparator: .space, timeZoneSeparator: .colon, timeZone: zone))
    }

    enum Field: String, Hashable {
        case symbol = "证券代码", thesis = "投资假设", reason = "决定理由", change = "变化原因"
        case evidence = "手动补充", counter = "反证或待查项", criterion = "判定标准", probability = "事前概率（%，可选）"
        case quantity = "计划数量（股）", budget = "资金预算", reference = "计划单价（可选）", invalidation = "失效条件"
        case due = "复核日期（当地）", expires = "有效至（含当日）", close = "不复权收盘价高于（元）", weight = "模拟仓位上限（%）"
    }

    func validate(publish: Bool, previous: Int, now: Date, onInvalid: (Field) -> Void = { _ in }) throws {
        func require(_ test: Bool, _ message: String, _ field: Field? = nil) throws {
            guard test else {
                if let field { onInvalid(field) }
                throw APIError.http(status: 422, detail: message)
            }
        }
        func filled(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        try require(!symbol.contains(":") && !MarketSymbol.isIndex(symbol) && currency != "—", "请填写六个股票市场的可用标的。", .symbol)
        try require(format == 1 && filled(origin) && [origin,thesis,reason,counter,invalidation,change,tags,criterion,marketContext].allSatisfy { $0.count <= 4000 },
                    "请核对发现来源和文字长度，每项最多 4000 字。")
        try require(evidence.count <= 40 && Set(evidence.map(\.id)).count == evidence.count &&
                    evidence.allSatisfy { filled($0.text) && $0.text.count <= 4000 && $0.origin.count <= 2000 && ($0.key?.count ?? 0) <= 500 },
                    "最多保留 40 条不同的证据，每条需有内容且不超过 4000 字。", .evidence)
        if let quantity { try require((1...10_000_000).contains(quantity), "计划数量应为 1 至 1000 万股。", .quantity) }
        if let budgetCents { try require((1...10_000_000_000_000).contains(budgetCents), "请填写正数资金预算。", .budget) }
        if let weightLimit { try require((1...100).contains(weightLimit), "仓位上限须为 1 至 100 的整数。", .weight) }
        if let probability {
            try require((0...100).contains(probability), "请填写 0 至 100 的概率。", .probability)
            try require(!publish || filled(criterion), "请填写事先约定的判定标准。", .criterion)
        }
        for (price,field) in [(closeAbove,Field.close),(referencePrice,.reference)] where !price.isEmpty {
            try require(Money.fillCents(price: price, quantity: 1) != nil, "价格须为正数，最多保留四位小数。", field)
        }
        try require(!monitorsMarket || NativeFeed.domestic(symbol), "自动行情检查目前仅支持 A 股。其他市场请设置复核日期。")
        for (value,field) in [(due,Field.due),(expires,.expires)] where !value.isEmpty {
            try require((try? PortfolioHistory.parseDay(value)) != nil && (!publish || value >= day(now)), "日期请用 YYYY-MM-DD，发布时不能早于标的当地日期。", field)
        }
        guard publish else { return }
        try require(filled(thesis), "请填写投资假设。", .thesis)
        try require(filled(reason), "请填写决定理由。", .reason)
        try require(previous == 0 || filled(change), "请写明相较上一版的变化原因。", .change)
        try require(!evidence.isEmpty, "请至少加入一条依据，手动记录也可以。", .evidence)
        try require(filled(counter) || evidence.contains { [.counter,.gap].contains($0.kind) }, "请记录反证或尚缺的资料。", .counter)
        if action.needsBudget {
            try require(quantity != nil, "请填写计划数量。", .quantity)
            try require(budgetCents != nil, "请填写资金预算。", .budget)
            try require(filled(invalidation), "请填写失效条件。", .invalidation)
            try require(!due.isEmpty, "请填写复核日期。", .due)
            try require(!expires.isEmpty, "请填写有效期。", .expires)
        }
        try require(action == .pass || !due.isEmpty || monitorsMarket, "请设置复核日期或观察条件。", .due)
        try require(!monitorsMarket || !expires.isEmpty || !due.isEmpty, "请为行情监测指定截止日或复核日。", .due)
    }
}

struct DecisionVersion: Codable, Identifiable, Sendable {
    var id: Int { revision }
    let revision: Int
    let published: String
    let document: DecisionPlan
}

struct DecisionReview: Codable, Identifiable, Sendable {
    enum Verdict: String, CaseIterable, Codable, Sendable {
        case yes = "成立", no = "不成立", unknown = "资料不足"
    }
    enum Discipline: String, CaseIterable, Codable, Sendable {
        case followed = "按计划", partial = "部分执行", missed = "偏离计划", none = "未行动", unknown = "无法核验"
    }
    var id = UUID()
    var verdict: Verdict = .unknown
    var discipline: Discipline = .unknown
    var result = ""
    var difference = ""
    var lesson = ""
    var applies = ""
    var exception = ""
    var pending = ""
    var invalidated = false
    var correction: UUID?
    var created = ""
    var revision = 0
    var comparison = ""
    var paperRealizedCents: Int?
    var ledgerRealizedCents: Int?

    func evidence(for plan: DecisionPlan) -> DecisionEvidence? {
        guard !invalidated, !lesson.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let parts = [lesson, applies.isEmpty ? "" : "适用 \(applies)", exception.isEmpty ? "" : "反例 \(exception)",
                     pending.isEmpty ? "" : "待验证 \(pending)"].filter { !$0.isEmpty }.joined(separator: "\n")
        let origin = "\(plan.symbol) · V\(revision) · \(verdict.rawValue) · \(plan.evidence.count) 条依据"
        return DecisionEvidence(id: id, kind: .opinion, text: String(parts.prefix(4000)), source: .lesson,
                                key: id.uuidString, version: revision, origin: parts.count > 4000 ? origin + " · 节选" : origin,
                                occurred: created, known: created, localOnly: true)
    }
}

struct DecisionLink: Codable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case paper, ledger, order, brief, backtest, campaign, tracking
        var label: String {
            switch self {
            case .paper: "模拟成交"
            case .ledger: "券商成交"
            case .order: "模拟委托"
            case .brief: "观测报告"
            case .backtest: "回测"
            case .campaign: "进化实验"
            case .tracking: "跟踪任务"
            }
        }
    }
    var id: Int { seq }
    let seq: Int
    let revision: Int
    let kind: Kind
    let target: String
    let label: String
    let attached: String
    let removed: String?
    let reason: String?
    let origin: String
    var fill: DecisionFill?
    var state: String?
    var strategy: String?
    var statusLabel: String? {
        guard let state else { return nil }
        let names = ["pending":"待执行","withdrawn":"已撤回","cancelled":"已取消","filled":"已成交","partial":"部分成交",
                     "unfilled":"未成交","blocked":"预检拦截","expired":"已过期","skipped":"已跳过",
                     "paused":"已暂停","running":"运行中","failed":"失败","completed":"已完成","draft":"草稿"]
        return names[state] ?? state
    }
}

struct DecisionFill: Codable, Identifiable, Sendable {
    let id: Int
    let symbol, currency, side, price: String
    let quantity, amount, fee: Int
    let realized: Int?
    let recorded: String
    let occurred: String?
    let source: String?
}

struct DecisionFile: Codable, Identifiable, Sendable {
    let id: String
    let symbol: String
    let created: String
    let updated: String
    let archived: String?
    let archiveEvents: [Event]
    let draft: DecisionPlan?
    let edit: Int
    let revision: Int
    var versions: [DecisionVersion]
    var links: [DecisionLink]
    var reviews: [DecisionReview]
    var checks: [DecisionCheck]
    var experiments: [DecisionExperiment]
    var current: DecisionVersion? { versions.first { $0.revision == revision } }
    var ref: DecisionRef { DecisionRef(id: id, revision: revision) }
    func status(at now: Date) -> String {
        if archived != nil { return "已归档" }
        if draft != nil { return revision == 0 ? "草稿" : "修订中" }
        guard let current else { return "草稿" }
        if checks.contains(where: { $0.revision == revision && $0.pending(at: now) }) { return "待复核" }
        if latestReview(revision) != nil { return "已复盘" }
        let plan = current.document
        if !plan.due.isEmpty, plan.due <= plan.day(now) { return "待复盘" }
        if plan.action.side != nil {
            let result = DecisionSample(file:self,version:current).execution
            if result != "无法核验" { return result == "完成" ? "已执行" : result }
            return plan.expires < plan.day(now) ? "待核对" : "待执行"
        }
        return plan.action.rawValue
    }
    func activeLinks(_ version: Int) -> [DecisionLink] { links.filter { $0.revision == version && $0.removed == nil } }
    func latestReview(_ version: Int) -> DecisionReview? { reviews.first { $0.revision == version } }

    struct Event: Codable, Sendable {
        let at: String
        let revision: Int
        let text: String
    }

    var timeline: [Event] {
        var events = [Event(at:created, revision:0, text:"建立档案")]
        for version in versions {
            let plan = version.document
            events.append(Event(at:version.published, revision:version.id,
                                text:"发布\(plan.action.rawValue) · " + (plan.change.isEmpty ? plan.thesis : plan.change)))
        }
        for link in links {
            events.append(Event(at:link.attached, revision:link.revision, text:"关联\(link.kind.label) · \(link.label)"))
            if let time = link.removed {
                events.append(Event(at:time, revision:link.revision, text:"解除\(link.kind.label) · \(link.reason ?? "")"))
            }
        }
        for check in checks {
            if let items = try? JSONDecoder().decode([JSONValue].self, from: Data(check.history.utf8)) {
                for item in items {
                    guard let stamp = item["at"]?.stringValue, let action = item["action"]?.stringValue else { continue }
                    events.append(Event(at:stamp, revision:check.revision,
                                        text:"\(action) · \(check.day) · \(item["detail"]?.stringValue ?? check.detail)"))
                }
            }
            if check.status != .clear || check.first_at != check.checked {
                events.append(Event(at:check.checked, revision:check.revision, text:"\(check.status.rawValue) · \(check.detail)"))
            }
        }
        for review in reviews {
            events.append(Event(at:review.created, revision:review.revision,
                                text:"\(review.correction == nil ? "复盘" : "更正") · \(review.verdict.rawValue) · \(review.result)"))
        }
        for trial in experiments {
            events.append(Event(at:trial.lock.created, revision:trial.revision, text:"登记复验 · \(trial.lock.trial.question)"))
        }
        events += archiveEvents
        return events.sorted { $0.at > $1.at }
    }
}

struct DecisionCheck: Codable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable {
        case hit = "已触发", clear = "未触发", unknown = "无法核验"
    }
    var id: String { "\(revision)-\(rule)-\(day)" }
    let revision: Int
    let rule, day: String
    let status: Status
    let detail, first_at, checked: String
    let acknowledged: String?
    let snooze: Int?
    let history: String
    func pending(at now: Date) -> Bool {
        status != .clear && acknowledged == nil && Double(snooze ?? 0) <= now.timeIntervalSince1970
    }
}

enum DecisionEdit: Codable, Sendable {
    case save(id: String, edit: Int, base: Int, plan: DecisionPlan, publish: Bool)
    case archive(id: String, edit: Int, closed: Bool)
    case review(DecisionRef, DecisionReview)
    case attach(DecisionRef, kind: DecisionLink.Kind, target: String)
    case detach(DecisionRef, seq: Int, reason: String)
    case reminder(DecisionRef, rule: String, day: String, checked: String, later: Bool)
    case lock(DecisionRef, DecisionTrial)
}

struct DecisionRequest: Codable, Sendable {
    var request = UUID()
    let operation: DecisionEdit
}

extension JSONValue {
    static func encoding(_ value: some Encodable) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    func decoded<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
    }
}
