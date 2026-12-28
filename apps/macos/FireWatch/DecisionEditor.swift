import SwiftUI

struct DecisionDraft: Identifiable {
    let id: String
    var edit: Int
    var base: Int
    var plan: DecisionPlan
    var quantity: String
    var budget: String
    var weight: String
    var probability: String
    var note = ""
    var kind = DecisionEvidence.Kind.opinion

    init(file: DecisionFile? = nil, plan: DecisionPlan) {
        id = file?.id ?? UUID().uuidString.lowercased()
        edit = file?.edit ?? 0
        base = file?.revision ?? 0
        self.plan = plan
        self.plan.projection = nil
        quantity = plan.quantity.map(String.init) ?? ""
        budget = plan.budgetCents.map(Money.decimalString) ?? ""
        weight = plan.weightLimit.map(String.init) ?? ""
        probability = plan.probability.map(String.init) ?? ""
    }

    mutating func add() {
        guard !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        plan.evidence.append(DecisionEvidence(kind: kind, text: note))
        note = ""
    }

    func parsed(onInvalid: (DecisionPlan.Field) -> Void = { _ in }) throws -> DecisionPlan {
        func number(_ value: String, _ field: DecisionPlan.Field, parse: (String) -> Int? = Int.init) throws -> Int? {
            if value.isEmpty { return nil }
            guard let n = parse(value) else {
                onInvalid(field)
                throw APIError.http(status: 422, detail: "请核对\(field.rawValue)格式。")
            }
            return n
        }
        var copy = self
        copy.add()
        var value = copy.plan
        do { value.symbol = try MarketSymbol.normalize(plan.symbol) }
        catch { onInvalid(.symbol); throw error }
        value.quantity = plan.action.needsBudget ? try number(quantity, .quantity) : nil
        value.budgetCents = plan.action.needsBudget ? try number(budget, .budget, parse: Money.cents) : nil
        if !value.action.needsBudget { value.referencePrice = "" }
        value.weightLimit = try number(weight, .weight)
        value.probability = try number(probability, .probability)
        return value
    }
}

@MainActor
func decisionField(_ label: String, _ text: Binding<String>, _ prompt: String = "") -> some View {
    FWField(label) { fwInput(prompt, text: text).textFieldStyle(FWTextFieldStyle()) }
}

@MainActor
func decisionChoice<T>(_ label: String, _ selection: Binding<T>) -> some View where T: CaseIterable & Hashable & RawRepresentable, T.RawValue == String {
    FWField(label) {
        FWDropdown(selection: selection, options: T.allCases.map { FWDropdownOption(value: $0, label: $0.rawValue) }, fillWidth: true)
    }
}

struct DecisionEditor: View {
    @EnvironmentObject private var store: DecisionStore
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var draft: DecisionDraft
    @State private var error: String?
    @State private var busy = false
    @State private var conflict = false
    @State private var projection: DecisionBudget?
    @State private var lessonQuery = ""
    @State private var showLessons = false
    @State private var issue: DecisionPlan.Field?
    @FocusState private var focus: DecisionPlan.Field?

    private func field(_ key: DecisionPlan.Field, _ value: Binding<String>, _ hint: String = "") -> some View {
        FWField(key.rawValue, error: issue == key ? error : nil) {
            fwInput(hint, text: value).textFieldStyle(FWTextFieldStyle()).focused($focus, equals: key)
        }.id(key)
    }

    private var latest: DecisionFile? { store.files.first { $0.id == draft.id } }
    private var symbol: String { (try? MarketSymbol.normalize(draft.plan.symbol)) ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: draft.base == 0 ? "记录决策" : "修订决定 · V\(draft.base + 1)",
                           subtitle: "草稿只需标的。确认后保存当时的依据，不会下单或修改已有委托。")
            ScrollViewReader { scroll in
                ScrollView {
                    form
                }.frame(height: conflict ? 310 : 430)
                .onChange(of: issue) { _, field in
                    guard let field else { return }
                    scroll.scrollTo(field, anchor: .center)
                    focus = field
                }
                .onChange(of: projection) { _, value in
                    if value != nil { scroll.scrollTo("budget-preview", anchor: .center) }
                }
            }
            if issue == nil, let error { ErrorBanner(text: error) }
            footer
        }
        .fwDialog(width: 608)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .onChange(of: [symbol,draft.plan.action.rawValue,draft.quantity,draft.budget,draft.plan.referencePrice,draft.weight]) { projection = nil }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            HStack(alignment: .top) {
                field(.symbol, $draft.plan.symbol, "如 sh600017 或 AAPL").disabled(draft.edit > 0)
                decisionChoice("决定", $draft.plan.action)
            }
            field(.thesis, $draft.plan.thesis, "预期会发生什么，为什么")
            field(.reason, $draft.plan.reason, "为什么此时行动或等待")
            if draft.base > 0 {
                field(.change, $draft.plan.change, "哪些新信息改变了判断")
            }
            evidence
            if draft.plan.action.needsBudget { action }
            rules
            FWSection {
                HStack(alignment: .top) {
                    decisionField("行业、规则或风险标签", $draft.plan.tags, "用空格分开")
                    decisionField("市场环境", $draft.plan.marketContext)
                }
                HStack(alignment: .top) {
                    field(.criterion, $draft.plan.criterion, "复核时怎样判断假设成立")
                    field(.probability, $draft.probability, "0 至 100").frame(width: 168)
                }
            }
        }.padding(.horizontal, 2).padding(.bottom, FWSpacing.md)
    }

    @ViewBuilder private var footer: some View {
        if conflict, let latest, let other = latest.draft ?? latest.current?.document {
            Text("本机 V\(latest.revision) · \(other.action.rawValue) · \(other.thesis)\n差异项目 · \(draft.plan.differences(from: other))")
                .fwText(.detail).lineLimit(3).help(other.reason)
            Button("保留本次输入，改以最新记录为基础") {
                draft.edit = latest.edit
                draft.base = latest.revision
                conflict = false
                error = nil
            }.buttonStyle(.fwSecondary).disabled(latest.archived != nil)
        }
        HStack {
            Button("取消") { dismiss() }.buttonStyle(.fwSecondary)
            Spacer()
            Button("保存草稿") { save(false) }.buttonStyle(.fwSecondary)
            if draft.plan.action.needsBudget && projection == nil {
                Button("核对预算") { preview() }.buttonStyle(.fwPrimary)
            } else {
                Button("确认发布 V\(draft.base + 1)") { save(true) }.buttonStyle(.fwPrimary)
            }
        }
    }

    private var evidence: some View {
        FWSection {
            SectionHeader(title: "依据与反证", subtitle: "可在研究、行情或脑图中选取材料")
            DisclosureGroup("查阅本机复盘经验", isExpanded: $showLessons) {
                if showLessons {
                    let rows = DecisionSample.all(store.files).filter {
                        $0.file.id != draft.id && $0.review?.lesson.isEmpty == false && $0.matches(lessonQuery)
                    }
                    fwInput("标的、行业、规则或风险标签", text: $lessonQuery).textFieldStyle(FWTextFieldStyle())
                    Text("\(rows.count) 个版本 · 含资料不足和失效记录").fwText(.detail)
                    ForEach(rows) { sample in
                        if let review = sample.review {
                            HStack(alignment: .firstTextBaseline) {
                                Text("\(sample.plan.symbol) · \(sample.id.title) · \(review.verdict.rawValue)　\(review.lesson)")
                                Spacer()
                                if let item = review.evidence(for: sample.plan) {
                                    Button("引用") { draft.plan.evidence.append(item) }.buttonStyle(.fwSecondary)
                                        .disabled(draft.plan.evidence.contains { $0.id == item.id })
                                } else { Text("已失效").fwText(.detail) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }.onChange(of: showLessons) { if showLessons && lessonQuery.isEmpty { lessonQuery = symbol } }
            ForEach(draft.plan.evidence) { item in
                HStack(alignment: .firstTextBaseline) {
                    Text("\(item.kind.rawValue) · \(item.text)").fwText(.body).lineLimit(3).help(item.text)
                    Spacer()
                    Button("移除") { draft.plan.evidence.removeAll { $0.id == item.id } }.buttonStyle(.fwSecondary)
                }
            }
            HStack(alignment: .bottom) {
                decisionChoice("依据类型", $draft.kind).frame(width: 128)
                field(.evidence, $draft.note, "保存时同时加入")
                Button("加入") { draft.add() }.buttonStyle(.fwSecondary).disabled(draft.note.isEmpty)
            }
            field(.counter, $draft.plan.counter, "哪些信息可能推翻假设")
        }
    }

    private var action: some View {
        FWSection {
            SectionHeader(title: "计划与预算", subtitle: symbol.isEmpty ? nil : (try? MarketSymbol.tradingCurrency(symbol)))
            HStack(alignment: .top) {
                field(.quantity, $draft.quantity)
                field(.budget, $draft.budget, "最多两位小数")
                field(.reference, $draft.plan.referencePrice)
            }
            field(.invalidation, $draft.plan.invalidation, "什么情况应停止执行")
            if let projection {
                BudgetEstimateView(estimate:projection).id("budget-preview")
                Button("重新核对预算") { preview() }.buttonStyle(.fwSecondary)
            }
        }
    }

    private var rules: some View {
        FWSection {
            HStack(alignment: .top) {
                field(.due, $draft.plan.due, "YYYY-MM-DD")
                field(.expires, $draft.plan.expires, "YYYY-MM-DD")
            }
            if NativeFeed.domestic(symbol) || draft.plan.monitorsMarket {
                HStack(alignment: .top) {
                    field(.close, $draft.plan.closeAbove)
                    field(.weight, $draft.weight)
                }
                Toggle("突破量比达到 1.5 倍（前 20 个交易日均量）", isOn: $draft.plan.volumeBreakout)
                if draft.plan.evidence.contains(where: { $0.source == .brief && $0.key?.hasSuffix("/volume") == true }) {
                    Text("引用的简报量能使用基准日前 20 日中位数的 1.5 倍。勾选后按各检查日前 20 日均量重新计算，发布后生效，原简报结果保留。")
                        .fwText(.detail).foregroundStyle(FWColors.muted)
                }
                Toggle("提示新公告和财报", isOn: $draft.plan.announcements)
            } else {
                Text("收盘条件仅支持 A 股，其他市场可设置复核日期。").fwText(.detail).foregroundStyle(FWColors.quiet)
            }
        }
    }

    private func parsed(publish: Bool) throws -> DecisionPlan {
        issue = nil
        error = nil
        let value = try draft.parsed { issue = $0 }
        try value.validate(publish: publish, previous: draft.base, now: Date()) { issue = $0 }
        return value
    }

    private func preview() {
        busy = true
        Task {
            defer { busy = false }
            do {
                let plan = try parsed(publish: false)
                projection = try await model.api.requestCodable("/api/decisions/preview",method:"POST",
                    body:.encoding(plan),account:store.account)
                error = nil
            } catch { self.error = error.fireWatchMessage }
        }
    }

    private func save(_ publish: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                var value = try parsed(publish: publish)
                if publish { value.projection = projection }
                let ref = try await store.submit(.save(id: draft.id, edit: draft.edit, base: draft.base, plan: value, publish: publish))
                store.select(ref)
                dismiss()
            } catch {
                if case APIError.http(status: 409, detail: _) = error { conflict = true }
                if issue == nil { projection = nil }
                if let issue { focus = issue }
                self.error = error.fireWatchMessage
            }
        }
    }
}

extension DecisionPlan {
    func differences(from old: Self) -> String {
        var labels = [String]()
        if action != old.action { labels.append("决定") }
        if thesis != old.thesis || reason != old.reason { labels.append("假设与理由") }
        if evidence != old.evidence || counter != old.counter { labels.append("证据") }
        if due != old.due || expires != old.expires { labels.append("期限") }
        if quantity != old.quantity || budgetCents != old.budgetCents || referencePrice != old.referencePrice { labels.append("计划与预算") }
        if invalidation != old.invalidation || weightLimit != old.weightLimit || closeAbove != old.closeAbove ||
           volumeBreakout != old.volumeBreakout || announcements != old.announcements { labels.append("监测与风险") }
        if criterion != old.criterion || probability != old.probability { labels.append("判定标准与概率") }
        if tags != old.tags || marketContext != old.marketContext { labels.append("标签与环境") }
        return labels.isEmpty ? "无实质变化" : labels.joined(separator: "、")
    }
}

struct BudgetEstimateView: View {
    let estimate: DecisionBudget

    var body: some View {
        if !estimate.warnings.isEmpty {
            Text("风险提示　" + estimate.warnings.joined(separator:"、"))
                .fwText(.label).foregroundStyle(FWColors.warningText).fixedSize(horizontal:false,vertical:true)
        }
        Text(estimate.summary).fwText(.detail).monospacedDigit().fixedSize(horizontal:false,vertical:true)
        DisclosureGroup("估值依据 · 含现金，按币种分别核算") {
            ForEach(estimate.holdings,id:\.symbol) { row in
                Text("\(row.symbol) · \(row.sector.isEmpty ? "行业未知" : row.sector) · \(row.before) → \(row.after) 股 · \(row.price.isEmpty ? "—" : row.price) \(estimate.currency) · \(row.source) \(row.stamp ?? "")")
                    .fwText(.detail).frame(maxWidth:.infinity,alignment:.leading)
            }
        }
    }
}
