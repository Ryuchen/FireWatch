import SwiftUI

struct DecisionSample: Identifiable {
    let file: DecisionFile
    let version: DecisionVersion
    var id: DecisionRef { .init(id:file.id,revision:version.revision) }
    var plan: DecisionPlan { version.document }
    var review: DecisionReview? { file.latestReview(version.revision) }
    var links: [DecisionLink] { file.activeLinks(version.revision) }
    var date: Date? { try? ResearchDataset.time(.text(version.published)) }
    var fills: [DecisionFill] { links.filter { $0.kind == .paper }.compactMap(\.fill) }
    var cutover: Date? {
        let next = file.versions.first { $0.revision == version.revision+1 }?.published
        return next.flatMap { try? ResearchDataset.time(.text($0)) }
    }
    var strategy: String {
        links.filter { [.order,.backtest,.campaign].contains($0.kind) }.map { $0.label + " " + $0.target }.joined(separator:" ")
    }

    func timely(_ fill: DecisionFill) -> Bool? {
        guard let date, let stamp = fill.occurred, let time = try? ResearchDataset.time(.text(stamp)) else { return nil }
        return time >= date && (cutover.map { time < $0 } ?? true) && (plan.expires.isEmpty || plan.day(time) <= plan.expires)
    }

    var execution: String {
        if plan.action.side == nil { return plan.action.rawValue }
        guard let goal = plan.quantity else { return "无法核验" }
        if fills.contains(where: { timely($0) == nil }) { return "无法核验" }
        if fills.isEmpty {
            let confirmed = DecisionComparison.confirmedNoFill(links,discipline:review?.discipline)
            return confirmed ? "未执行" : "无法核验"
        }
        if fills.contains(where: { timely($0) == false }) { return "时点偏离" }
        let count = fills.reduce(Decimal.zero) { $0 + Decimal($1.quantity) }
        if count < Decimal(goal) { return "部分执行" }
        return count == Decimal(goal) ? "完成" : "超量"
    }

    func matches(_ query: String) -> Bool {
        if query.isEmpty { return true }
        let text = [plan.symbol,plan.thesis,plan.origin,plan.marketContext,plan.tags,plan.criterion,plan.invalidation,
                    strategy,review?.lesson ?? "", review?.difference ?? "",review?.exception ?? "",review?.applies ?? "",
                    review?.pending ?? "", review?.verdict.rawValue ?? "", review?.result ?? ""]
        return text.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    static func all(_ files: [DecisionFile]) -> [Self] {
        files.flatMap { file in file.versions.map { DecisionSample(file:file,version:$0) } }
            .sorted { $0.version.published > $1.version.published }
    }
}

struct DecisionSummary {
    let samples: [DecisionSample]
    let now: Date

    func ratio(_ numerator: Int, _ count: Int) -> String {
        guard count > 0 else { return "—（0 个可比样本）" }
        return "\(numerator)/\(count) · \(String(format:"%.1f",100 * Double(numerator) / Double(count)))%"
    }

    var lines: [String] {
        let traceable = samples.filter { $0.plan.evidence.contains { $0.saved != nil && $0.key != nil } }.count
        let verifiable = samples.filter { !$0.plan.criterion.isEmpty && !$0.plan.due.isEmpty }
        let auto = verifiable.filter { $0.plan.monitorsMarket }.count
        let due = samples.filter { !$0.plan.due.isEmpty && $0.plan.due <= $0.plan.day(now) }
        let expired = samples.filter { $0.plan.action.side != nil && !$0.plan.expires.isEmpty && $0.plan.expires < $0.plan.day(now) }
        let verified = expired.filter { $0.execution != "无法核验" }
        let completed = verified.filter { $0.execution == "完成" }.count
        let partial = verified.filter { $0.execution == "部分执行" }.count
        let missed = verified.filter { $0.execution == "未执行" }.count
        let checks = samples.flatMap { sample in sample.file.checks.filter { $0.revision == sample.id.revision && $0.rule == "weight" } }
        let budgets = samples.compactMap { $0.plan.projection }
        var result = [
            "含来源快照　\(ratio(traceable,samples.count)) · 仅手动记录 \(samples.count - traceable)",
            "有判定标准和期限　\(ratio(verifiable.count,samples.count)) · 含自动条件 \(auto) · 仅人工 \(verifiable.count - auto)",
            "到期复盘　\(ratio(due.filter { $0.review != nil }.count,due.count)) · 按发布版本计，含归档",
            "到期模拟计划按量按时完成　\(ratio(completed,verified.count)) · 部分 \(partial) · 未执行 \(missed) · 偏离 \(verified.count - completed - partial - missed) · 无法核验 \(expired.count - verified.count)",
            "观望 \(samples.filter { $0.plan.action == .watch }.count) · 放弃 \(samples.filter { $0.plan.action == .pass }.count) · 持有 \(samples.filter { $0.plan.action == .hold }.count)",
            "发布前预算预警 \(budgets.filter { !$0.warnings.isEmpty }.count) 版 · 无法估值 \(budgets.filter { $0.next == nil }.count) 版",
            "收盘仓位超限 \(checks.filter { $0.status == .hit }.count) 次 · 估值缺失 \(checks.filter { $0.status == .unknown }.count) 次"
        ]
        var comparable = 0, repeated = 0
        for sample in samples {
            guard let review = sample.review, !sample.plan.tags.isEmpty else { continue }
            let earlier = samples.compactMap { other -> String? in
                guard let prior = other.review, prior.created < sample.version.published, !prior.invalidated,
                      !prior.lesson.isEmpty, !prior.difference.isEmpty, prior.discipline == .missed,
                      other.plan.tags == sample.plan.tags else { return nil }
                return prior.difference
            }
            if !earlier.isEmpty {
                comparable += 1
                if review.discipline == .missed && earlier.contains(review.difference) { repeated += 1 }
            }
        }
        result.append("同标签、同类偏差再现　\(ratio(repeated,comparable)) · 仅比较已有偏离经验且已复盘的后续记录")
        let calibration = due.filter { $0.plan.probability != nil && !$0.plan.criterion.isEmpty && $0.review != nil && $0.review?.verdict != .unknown }
        let groups = Dictionary(grouping: calibration) { $0.plan.probability ?? 0 }
        result.append("概率校准　可比 \(calibration.count) · 排除 \(samples.count - calibration.count)（未到期、未预设或证据不足）")
        for p in groups.keys.sorted() {
            let values = groups[p] ?? []
            result.append("事前 \(p)% · 实际成立 \(ratio(values.filter { $0.review?.verdict == .yes }.count,values.count))")
        }
        return result
    }
}

struct DecisionReviewWorkspace: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: DecisionStore
    @State private var showProcess = false

    private var window: DateInterval? {
        guard let component = ["周": Calendar.Component.weekOfYear,"月":.month,"年":.year][store.reviewInterval] else { return nil }
        var calendar = Calendar(identifier:.iso8601)
        calendar.timeZone = NativeStrategy.zone
        guard let date = calendar.date(byAdding:component,value:store.reviewOffset,to:Date()) else { return nil }
        return calendar.dateInterval(of:component,for:date)
    }

    private var samples: [DecisionSample] {
        let span = window
        return DecisionSample.all(store.files).filter { sample in
            if let span, let date = sample.date, date < span.start || date >= span.end { return false }
            return (store.reviewAction == nil || store.reviewAction == sample.plan.action) && sample.matches(store.reviewQuery)
        }
    }

    var body: some View {
        let rows = samples
        FWPage(title:"复盘", subtitle:"按决定发布时间统计 · 上海时间 · \(rows.count) 个版本", trailing:{
            Button("盘后简报") { model.selected = .briefs }.buttonStyle(.fwSecondary)
            Button("记录复盘") { model.selected = .decisions }.buttonStyle(.fwPrimary)
        },bar:{
            VStack(alignment:.leading,spacing:FWSpacing.md) {
                HStack {
                    FWSegmentedControl(options:["全部","周","月","年"].map { .init(value:$0,label:$0) },selection:$store.reviewInterval)
                        .frame(width:218).onChange(of:store.reviewInterval) { store.reviewOffset = 0 }
                    FWDropdown(selection:$store.reviewAction,options:[.init(value:nil,label:"全部决定")] +
                        DecisionAction.allCases.map { .init(value:$0,label:$0.rawValue) })
                    fwInput("代码、行业、标签、策略、环境或经验",text:$store.reviewQuery).textFieldStyle(FWTextFieldStyle())
                }
                if let range = window {
                    HStack {
                        Button("上一\(store.reviewInterval)") { store.reviewOffset -= 1 }.buttonStyle(.fwSecondary)
                        Text("\(range.start.ISO8601Format(PortfolioHistory.dayFormat)) 至 \(range.end.addingTimeInterval(-1).ISO8601Format(PortfolioHistory.dayFormat))").fwText(.detail)
                        Button("下一\(store.reviewInterval)") { store.reviewOffset += 1 }.buttonStyle(.fwSecondary).disabled(store.reviewOffset == 0)
                    }
                }
            }
        }) {
            if let error = store.error { ErrorBanner(text:error) { Task { await store.load() } } }
            DisclosureGroup("过程统计与排除项",isExpanded:$showProcess) {
                let lines = DecisionSummary(samples:rows,now:Date()).lines
                ForEach(lines,id:\.self) { line in
                    Text(line).fwText(.body).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,FWSpacing.xs)
                }
            }
            if rows.isEmpty { EmptyState(title:"没有符合条件的版本",detail:"发布决定后，可在这里对照当时的判断和后续执行。") }
            LazyVStack(alignment:.leading,spacing:FWSpacing.xl) {
                ForEach(rows) { sample in DecisionReviewRow(sample:sample) }
            }
        }.task { await store.load() }
    }
}

struct DecisionReviewRow: View {
    @EnvironmentObject private var model: AppModel
    let sample: DecisionSample

    var body: some View {
        FWSection {
            HStack(alignment:.firstTextBaseline) {
                Text("\(sample.plan.symbol) · \(sample.id.title) \(sample.plan.action.rawValue)").fwText(.cardTitle)
                Text(String(sample.version.published.prefix(10))).fwText(.detail).foregroundStyle(FWColors.quiet)
                Spacer()
                Button("查看原版") { model.openDecision(sample.id) }.buttonStyle(.fwSecondary)
            }
            Text(sample.plan.thesis).fwText(.body)
            LazyVGrid(columns:[GridItem(.adaptive(minimum:150),alignment:.topLeading)],alignment:.leading,spacing:FWSpacing.sm) {
                MetricView(label:"假设验证",value:sample.review?.verdict.rawValue ?? "未复盘")
                MetricView(label:"过程评价",value:sample.review?.discipline.rawValue ?? "—")
                MetricView(label:"当前模拟执行",value:sample.execution)
                if sample.plan.action.side == "sell", let review = sample.review {
                    MetricView(label:"复盘时模拟已实现",value:review.paperRealizedCents.map { Money.format($0,currency:sample.plan.currency) } ?? "—")
                    if let actual = review.ledgerRealizedCents {
                        MetricView(label:"复盘时台账已实现",value:Money.format(actual,currency:sample.plan.currency))
                    }
                }
            }
            if let review = sample.review {
                Text("结果　\(review.result)").fwText(.body)
                if !review.difference.isEmpty { Text("偏差　\(review.difference)").fwText(.detail) }
                Text(review.comparison).fwText(.detail).foregroundStyle(FWColors.quiet)
                if !review.pending.isEmpty { Text("待验证　\(review.pending)").fwText(.detail) }
                if !review.lesson.isEmpty {
                    Text("\(review.invalidated ? "已失效" : "经验")　\(review.lesson)").fwText(.body)
                    if !review.applies.isEmpty { Text("适用　\(review.applies)").fwText(.detail) }
                    if !review.exception.isEmpty { Text("反例　\(review.exception)").fwText(.detail) }
                    if let item = review.evidence(for: sample.plan) {
                        DecisionCapture(symbol:sample.plan.symbol,origin:"复盘经验",item:item,title:"引用到新草稿")
                    }
                }
            }
        }
    }
}
