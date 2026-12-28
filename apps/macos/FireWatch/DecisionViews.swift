import SwiftUI

struct DecisionWorkspace: View {
    @EnvironmentObject private var store: DecisionStore
    @State private var editor: DecisionDraft?
    @State private var error: String?

    private var files: [DecisionFile] {
        let query = store.filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.files.filter { file in
            guard (file.archived != nil) == store.showArchived else { return false }
            let plan = file.draft ?? file.current?.document
            return query.isEmpty || [file.symbol, plan?.thesis, plan?.tags, plan?.reason].compactMap { $0 }
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        FWPage(title: "决策", subtitle: "保存每次判断、依据与后续结果", scrolls: false, trailing: {
            Button("刷新") { Task { await store.load() } }.buttonStyle(.fwSecondary)
            Button("记录机会") { editor = DecisionDraft(plan: DecisionPlan(symbol: "")) }
                .buttonStyle(.fwPrimary).accessibilityIdentifier("decision-new")
        }) {
            if let issue = store.error ?? error { ErrorBanner(text: issue) { Task { error = nil; await store.load() } } }
            HStack(alignment: .top, spacing: FWSpacing.xl) {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    fwInput("代码、假设或标签", text: $store.filter).textFieldStyle(FWTextFieldStyle())
                    FWSegmentedControl(options: [.init(value: false, label: "进行中"), .init(value: true, label: "已归档")],
                                       selection: $store.showArchived)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: FWSpacing.xs) {
                            ForEach(files) { file in row(file) }
                        }
                    }
                }.frame(width: 210)
                Divider()
                if let file = files.first(where: { $0.id == store.selection?.id }) ?? files.first {
                    DecisionDetail(file: file, editor: $editor, error: $error).id(file.id)
                } else {
                    EmptyState(title: "没有符合条件的档案", detail: "可直接记录机会，也可以从股票池或研究材料建立草稿。")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .sheet(item: $editor) { item in DecisionEditor(draft: item) }
        .task { await store.load() }
    }

    private func row(_ file: DecisionFile) -> some View {
        let selected = (files.first { $0.id == store.selection?.id } ?? files.first)?.id == file.id
        return Button {
            store.selection = file.ref
        } label: {
            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                HStack {
                    Text(file.symbol).fwText(.cardTitle)
                    Spacer()
                    Text(file.status(at: Date()))
                        .fwText(.label).foregroundStyle(FWColors.accentText)
                }
                let plan = file.draft ?? file.current?.document
                Text(plan?.thesis.isEmpty == false ? plan?.thesis ?? "" : plan?.reason ?? "")
                    .fwText(.detail).lineLimit(2).foregroundStyle(FWColors.muted)
                Text("\(file.updated.prefix(10)) · \(file.id.prefix(6))").fwText(.caption).foregroundStyle(FWColors.quiet)
            }
            .padding(FWSpacing.sm).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? FWColors.navSelected : .clear, in: RoundedRectangle(cornerRadius: FWRadius.control))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct DecisionDetail: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: DecisionStore
    let file: DecisionFile
    @Binding var editor: DecisionDraft?
    @Binding var error: String?
    @State private var review = false
    @State private var fill = false
    @State private var remove: DecisionLink?
    @State private var receipt: DecisionLink?
    @State private var trial: DecisionLink?
    @State private var challenge = false
    @State private var showHistory = false
    @State private var reason = ""

    private var ref: DecisionRef {
        guard let selected = store.selection, selected.id == file.id,
              file.versions.contains(where: { $0.id == selected.revision }) else { return file.ref }
        return selected
    }
    private var version: DecisionVersion? { file.versions.first { $0.revision == ref.revision } }
    private var old: DecisionPlan? { file.versions.first { $0.revision == ref.revision - 1 }?.document }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                header
                if let draft = file.draft {
                    FWSection {
                        SectionHeader(title: "未发布草稿", subtitle: draft.origin)
                        Text([draft.thesis, draft.reason].filter { !$0.isEmpty }.joined(separator: " · "))
                        if file.revision == 0 { evidence(draft) }
                    }
                }
                if let version {
                    published(version)
                    execution(version.document)
                    ForEach(file.experiments.filter { $0.revision == ref.revision }) { experiment in
                        DecisionExperimentView(experiment: experiment)
                    }
                    checks
                    reviews
                    timeline(version.document)
                }
            }
            .padding(.bottom, FWSpacing.xxl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fwText(.body).textSelection(.enabled)
        }
        .id(ref)
        .sheet(isPresented: $review) { DecisionReviewSheet(file: file, ref: ref) }
        .sheet(isPresented: $challenge) {
            if let version { DecisionChallengeSheet(ref: ref, plan: version.document) }
        }
        .sheet(isPresented: $fill) {
            FillEntrySheet(model: model, initial: ref) {}
        }
        .sheet(item: $receipt) { link in DecisionReceipt(link: link) }
        .sheet(item: $trial) { link in
            DecisionTrialSheet(ref: DecisionRef(id: file.id, revision: link.revision), link: link,
                               question: version?.document.thesis ?? "")
        }
        .sheet(item: $remove) { link in
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                FWDialogHeader(title: "解除\(link.kind.label)关联", subtitle: "原记录与已保存的复盘将保留。")
                decisionField("更正原因", $reason)
                if let error { ErrorBanner(text: error) }
                HStack {
                    Spacer()
                    Button("取消") { remove = nil }.buttonStyle(.fwSecondary)
                    Button("确认解除") {
                        Task {
                            do {
                                try await store.submit(.detach(ref, seq: link.seq, reason: reason))
                                remove = nil
                            } catch { self.error = error.fireWatchMessage }
                        }
                    }.buttonStyle(.fwPrimary).disabled(reason.isEmpty)
                }
            }.fwDialog()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            HStack {
                PageHeader(title: file.symbol, subtitle: "建档于 \(file.created.prefix(10)) · \(file.id.prefix(6))")
                Spacer()
                Button(file.archived == nil ? "归档" : "重新研究") {
                    Task {
                        do {
                            let result = try await store.submit(.archive(id: file.id, edit: file.edit, closed: file.archived == nil))
                            store.select(result)
                        } catch { self.error = error.fireWatchMessage }
                    }
                }.buttonStyle(.fwSecondary)
                if file.archived == nil, var plan = file.draft ?? version?.document {
                    Button(file.draft == nil ? "修订决定" : "继续草稿") {
                        if file.draft == nil { plan.change = "" }
                        editor = DecisionDraft(file: file, plan: plan)
                    }.buttonStyle(.fwPrimary)
                }
            }
            if file.links.contains(where: { $0.kind == .order && $0.removed == nil && $0.state == "pending" }) {
                Text("仍有待执行的模拟委托。改版和归档不会撤单，请到模拟盘核对。").fwText(.detail).foregroundStyle(FWColors.errorText)
            }
            if !file.versions.isEmpty {
                FWDropdown(selection: Binding(get: { ref.revision }, set: { store.selection = DecisionRef(id: file.id, revision: $0) }),
                    options: file.versions.map { version in
                        FWDropdownOption(value: version.id, label: "V\(version.id) · \(version.document.action.rawValue) · \(version.published.prefix(10))\(version.id == file.revision ? " · 当前" : "")")
                    }, fillWidth: true).accessibilityLabel("决策版本")
            }
        }
    }

    private func published(_ version: DecisionVersion) -> some View {
        let plan = version.document
        return FWSection {
            HStack {
                SectionHeader(title: plan.action.rawValue, subtitle: "\(plan.origin) · \(plan.marketTime(version.published))")
                Spacer()
                Button("助手复核") { challenge = true }.buttonStyle(.fwSecondary)
            }
            if let old {
                Text("较上一版更改了\(plan.differences(from: old))").fwText(.detail).foregroundStyle(FWColors.muted)
                Text(plan.change)
            }
            Text(plan.thesis).fwText(.sectionTitle)
            Text(plan.reason)
            if !plan.counter.isEmpty { Text("反证或待查项　\(plan.counter)") }
            if !plan.invalidation.isEmpty { Text("失效条件　\(plan.invalidation)") }
            if !plan.tags.isEmpty || !plan.marketContext.isEmpty { Text("\(plan.tags)　\(plan.marketContext)") }
            if !plan.criterion.isEmpty { Text("判定标准　\(plan.criterion)　\(plan.probability.map { "\($0)%" } ?? "")") }
            if !plan.due.isEmpty { Text("复核日期　\(plan.due)") }
            if !plan.expires.isEmpty { Text("有效至　\(plan.expires)") }
            if !plan.closeAbove.isEmpty { Text("不复权收盘价高于 \(plan.closeAbove) 元") }
            if plan.volumeBreakout { Text("突破量比 ≥ 1.5 · 前 20 个交易日均量") }
            if let weight = plan.weightLimit { Text("单标的模拟仓位上限 \(weight)%") }
            if plan.announcements { Text("跟踪新公告和财报") }
            evidence(plan)
        }
    }

    private func timeline(_ plan: DecisionPlan) -> some View {
        DisclosureGroup("档案时间线 · 所有版本", isExpanded: $showHistory) {
            if showHistory {
                let events = file.timeline
                ForEach(events.indices, id: \.self) { index in
                    let event = events[index]
                    HStack(alignment: .firstTextBaseline, spacing: FWSpacing.md) {
                        if event.revision > 0 {
                            Button("V\(event.revision)") {
                                store.selection = DecisionRef(id: file.id, revision: event.revision)
                            }.buttonStyle(.fwSecondary).accessibilityLabel("查看第 \(event.revision) 版")
                        }
                        VStack(alignment: .leading, spacing: FWSpacing.xs) {
                            Text(plan.marketTime(event.at)).fwText(.caption).foregroundStyle(FWColors.quiet)
                            Text(event.text).fwText(.detail).fixedSize(horizontal:false, vertical:true)
                        }
                        Spacer()
                    }.padding(.vertical, FWSpacing.sm)
                }
            }
        }
    }

    private func evidence(_ plan: DecisionPlan) -> some View {
        ForEach(plan.evidence) { item in
            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                Text("\(item.kind.rawValue) · \(item.source.rawValue)　\(item.origin)").fwText(.label).foregroundStyle(FWColors.muted)
                Text(item.text).fixedSize(horizontal: false, vertical: true)
                if let url = item.reportURL { Link("打开原文",destination:url).fwText(.label) }
                Text("发生 \(item.occurred ?? "—") · 已知 \(item.known ?? "无法核实") · 保存 \(item.saved ?? "—")")
                    .fwText(.caption).foregroundStyle(FWColors.quiet)
                if item.source == .brief, let report = item.key?.split(separator: "/").first {
                    Button("查看原简报") { model.openSource(.brief, String(report)) }.buttonStyle(.fwSecondary)
                } else if item.source == .lesson {
                    if let file = store.files.first(where: { $0.reviews.contains { $0.id.uuidString == item.key } }),
                       let revision = item.version {
                        let current = file.latestReview(revision)
                        if current?.id.uuidString != item.key || current?.invalidated == true {
                            Text("原经验已失效或有更新，仅保留当时引用。").fwText(.detail).foregroundStyle(FWColors.errorText)
                        }
                        Button("查看原始复盘") { model.openDecision(.init(id:file.id,revision:revision)) }.buttonStyle(.fwSecondary)
                    }
                } else if let key = item.key, item.source == .mind {
                    Button("定位脑图节点") { model.focusMindNode = key; model.selected = .mind }.buttonStyle(.fwSecondary)
                } else if item.source == .chat, let key = item.key, let id = UUID(uuidString: key) {
                    if model.messages.contains(where: { $0.id == id }) {
                        Button("查看原回答 · 文档 V\(item.version ?? 0)") {
                            model.focusMessage = id
                            model.assistantOpen = true
                        }.buttonStyle(.fwSecondary)
                    } else {
                        Text("原回答已不可定位，保留当时快照。").fwText(.detail)
                    }
                }
            }
        }
    }

    private func execution(_ plan: DecisionPlan) -> some View {
        FWSection {
            HStack {
                SectionHeader(title: "计划与执行")
                Spacer()
                if plan.action.side != nil, ref == file.ref, file.archived == nil {
                    Button("录入模拟成交") { fill = true }.buttonStyle(.fwSecondary)
                }
            }
            if let shares = plan.quantity, let budget = plan.budgetCents {
                Text("计划 \(shares) 股 · 单价 \(plan.referencePrice.isEmpty ? "—" : plan.referencePrice) · 预算 \(Money.format(budget, currency: plan.currency))")
            }
            if let projection = plan.projection { BudgetEstimateView(estimate:projection) }
            Text(DecisionComparison.summary(plan, links:file.activeLinks(ref.revision),published:version?.published,
                                            next:file.versions.first { $0.revision == ref.revision + 1 }?.published,
                                            discipline:file.latestReview(ref.revision)?.discipline))
            ForEach(file.links.filter { $0.revision == ref.revision }) { link in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                        Text([link.kind.label, link.label, link.statusLabel].compactMap { $0 }.joined(separator: " · "))
                        if let fill = link.fill {
                            Text("\(fill.occurred ?? "发生时间未知") · \(fill.quantity) 股 × \(fill.price) \(fill.currency)")
                        }
                        Text("关联 \(link.attached)" + (link.removed.map { " · 解除 \($0) · \(link.reason ?? "")" } ?? ""))
                            .fwText(.detail).foregroundStyle(FWColors.quiet)
                    }
                    Spacer()
                    if link.removed == nil {
                        if link.kind == .backtest {
                            Button("登记复验") { trial = link }.buttonStyle(.fwSecondary)
                        }
                        Button("查看") {
                            if [.order,.paper,.ledger].contains(link.kind) { receipt = link }
                            else { model.openSource(link.kind, link.target) }
                        }.buttonStyle(.fwSecondary)
                        Button("解除") { error = nil; reason = ""; remove = link }.buttonStyle(.fwSecondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private var checks: some View {
        let items = file.checks.filter { $0.revision == ref.revision }
        if !items.isEmpty {
            FWSection {
                SectionHeader(title: "检查记录")
                ForEach(items) { item in
                    Text("\(item.day) · \(item.status.rawValue)　\(item.detail)")
                    Text("初查 \(item.first_at) · 最后核验 \(item.checked)" + (item.acknowledged.map { " · 已处理 \($0)" } ?? ""))
                        .fwText(.caption).foregroundStyle(FWColors.quiet)
                }
            }
        }
    }

    private var reviews: some View {
        FWSection {
            HStack {
                SectionHeader(title: "复盘")
                Spacer()
                Button("记录复盘") { review = true }.buttonStyle(.fwPrimary)
            }
            ForEach(file.reviews.filter { $0.revision == ref.revision }) { item in
                Text("\(item.correction == nil ? "复盘" : "更正") · \(item.created) · \(item.verdict.rawValue) · \(item.discipline.rawValue)")
                    .fwText(.cardTitle)
                Text([item.result, item.difference, item.lesson, item.applies, item.exception, item.pending].filter { !$0.isEmpty }.joined(separator: "\n"))
                Text(item.comparison).fwText(.detail).foregroundStyle(FWColors.quiet)
            }
        }
    }
}

private struct DecisionReviewSheet: View {
    @EnvironmentObject private var store: DecisionStore
    @Environment(\.dismiss) private var dismiss
    let file: DecisionFile
    let ref: DecisionRef
    @State private var review = DecisionReview()
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.md) {
            FWDialogHeader(title: "复盘 · \(file.symbol) \(ref.title)", subtitle: "记录当前已知结果，执行对照将随本次复盘保存。")
            HStack {
                decisionChoice("假设验证", $review.verdict)
                decisionChoice("计划执行", $review.discipline)
            }
            decisionField("实际结果", $review.result, "未行动也可以记录观察结果")
            decisionField("偏差或错误分类", $review.difference)
            decisionField("经验", $review.lesson)
            HStack {
                decisionField("适用范围与期限", $review.applies)
                decisionField("反例", $review.exception)
            }
            decisionField("未解决的问题", $review.pending)
            HStack {
                Toggle("经验已失效", isOn: $review.invalidated)
                if let prior = file.latestReview(ref.revision) {
                    Toggle("更正最近一次复盘", isOn: Binding(get: { review.correction != nil },
                                                      set: { review.correction = $0 ? prior.id : nil }))
                }
            }
            if let error { ErrorBanner(text: error) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(.fwSecondary)
                Button("保存复盘") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            try await store.submit(.review(ref, review), request: review.id)
                            dismiss()
                        } catch { self.error = error.fireWatchMessage }
                    }
                }.buttonStyle(.fwPrimary).disabled(review.result.isEmpty)
            }
        }
        .fwDialog(width: 544).disabled(busy).interactiveDismissDisabled(busy)
    }
}
