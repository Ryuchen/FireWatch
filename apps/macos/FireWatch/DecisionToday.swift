import SwiftUI

extension DecisionDay.Phase {
    var title: String {
        switch self {
        case .pre: "今日计划"
        case .trading: "盘中异动"
        case .post: "盘后核对"
        case .closed: "待复盘"
        case .unknown: "交易日历待核验，收盘检查已暂停"
        }
    }

    func includes(_ file: DecisionFile, at date: Date) -> Bool {
        guard file.archived == nil, let version = file.current else { return false }
        let plan = version.document, day = plan.day(date)
        let expired = !plan.expires.isEmpty && plan.expires < day
        let due = !plan.due.isEmpty && plan.due <= day
        let checks = file.checks.filter { $0.revision == file.revision }
        let pending = checks.contains { $0.pending(at: date) }
        switch self {
        case .closed:
            return file.latestReview(file.revision) == nil && (due || expired || pending || plan.action == .pass)
        case .post:
            return checks.contains { $0.day == day } || pending ||
                (file.latestReview(file.revision) == nil && (due || expired))
        case .pre, .trading:
            return !expired && plan.action != .pass && NativeFeed.domestic(plan.symbol)
        case .unknown:
            return due || expired || pending
        }
    }
}

struct DecisionToday: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: DecisionStore
    @EnvironmentObject private var briefs: ResearchDataStore
    @EnvironmentObject private var tracking: TrackingStore
    @EnvironmentObject private var paper: PaperStore
    @State private var error: String?
    @State private var loaded = false
    @State private var now = Date()

    private var phase: DecisionDay.Phase { (try? DecisionDay().phase(now)) ?? .unknown }
    private var plans: [DecisionFile] { store.files.filter { $0.archived == nil && $0.current != nil } }
    private var date: String { now.ISO8601Format(PortfolioHistory.dayFormat) }
    private var pending: [DecisionFile] {
        plans.filter { file in file.checks.contains { $0.revision == file.revision && $0.pending(at: now) } }
    }

    var body: some View {
        FWPage(title: "今日", subtitle: "\(date) · A 股\(phase.rawValue) · \(model.account.name)", trailing: {
            Button("补查") { Task { await refresh(force: true) } }.buttonStyle(.fwSecondary).disabled(store.checking)
            Button("查看决策") { model.selected = .decisions }.buttonStyle(.fwPrimary)
        }) {
            if let issue = error ?? store.error ?? store.scanError { ErrorBanner(text: issue) { Task { await refresh(force: true) } } }
            inbox
            market
            if loaded {
                reports
                portfolio
                research
            } else { LoadingBlock(rows: 3) }
            Text("应用运行时检查当前账户，重启后补查已收盘的日线。退出期间没有盘中监测，无法还原的变化请手动核对。")
                .fwText(.detail).foregroundStyle(FWColors.quiet)
        }
        .onChange(of: plans.map(\.ref), initial: true) { model.subscribe() }
        .onDisappear { model.subscribe() }
        .task(id: model.activeAccountID) {
            while !Task.isCancelled {
                await refresh(force:false)
                do { try await Task.sleep(for:.seconds(60)) } catch { return }
            }
        }
    }

    private var inbox: some View {
        FWSection {
            SectionHeader(title: "待复核", subtitle: store.checking ? "正在核验…" : "\(pending.count) 份档案")
            if pending.isEmpty {
                Text("当前没有待处理提醒。").fwText(.body).foregroundStyle(FWColors.quiet)
            }
            ForEach(pending) { file in
                ForEach(file.checks.filter { $0.revision == file.revision && $0.pending(at: now) }) { check in
                    VStack(alignment: .leading, spacing: FWSpacing.sm) {
                        HStack {
                            Text("\(file.symbol) · \(check.day) · \(check.status.rawValue)").fwText(.cardTitle)
                            Spacer()
                            Button("一小时后") { process(check,file.ref,later:true) }.buttonStyle(.fwSecondary)
                            Button("确认已读") { process(check,file.ref,later:false) }.buttonStyle(.fwSecondary)
                            Button("复核 \(file.ref.title)") { model.openDecision(file.ref) }.buttonStyle(.fwPrimary)
                        }
                        Text(check.detail).fwText(.body).textSelection(.enabled)
                        Text("核验于 \(check.checked)").fwText(.caption).foregroundStyle(FWColors.quiet)
                    }
                }
            }
        }
    }

    private func process(_ item: DecisionCheck, _ ref: DecisionRef, later: Bool) {
        Task {
            do {
                try await store.submit(.reminder(ref,rule:item.rule,day:item.day,checked:item.checked,later:later))
                error = nil
                now = Date()
            } catch { self.error = error.fireWatchMessage }
        }
    }

    private var market: some View {
        FWSection {
            HStack {
                SectionHeader(title: phase.title)
                Spacer()
                Button("市场观测台") { model.selected = .overview }.buttonStyle(.fwSecondary)
            }
            FWFlowLayout(spacing: FWSpacing.lg) {
                ForEach(model.market.indices.prefix(4),id:\.self) { symbol in
                    let quote = model.quotes[symbol]
                    Text("\(quote?.name ?? symbol)　\(Money.percent(quote?.changePct))\(quote?.stale == true ? " · 过期" : "")")
                        .fwText(.body).monospacedDigit().help(quote?.asOf ?? "暂无报价")
                }
            }
            let active = plans.filter { phase.includes($0, at: now) }
            if active.isEmpty { Text("暂无相关决定").fwText(.detail).foregroundStyle(FWColors.quiet) }
            ForEach(active) { file in
                if let plan = file.current?.document {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(file.symbol) · \(plan.action.rawValue)").fwText(.cardTitle)
                        Text(plan.thesis).fwText(.body).lineLimit(2)
                        Spacer()
                        if phase == .trading {
                            let quote = model.quotes[file.symbol]
                            Text(quote?.stale == false ? Money.percent(quote?.changePct) : "—").monospacedDigit()
                                .help(quote.map { "\($0.source) · \($0.asOf) · \($0.currency)" } ?? "无盘中行情")
                        } else if phase == .post {
                            let results = file.checks.filter { $0.revision == file.revision && $0.day == plan.day(now) }
                            let counts = [DecisionCheck.Status.hit,.clear,.unknown].compactMap { status -> String? in
                                let count = results.filter { $0.status == status }.count
                                return count > 0 ? "\(status.rawValue) \(count)" : nil
                            }
                            Text(counts.isEmpty ? "待核对" : counts.joined(separator:" · ")).fwText(.detail)
                        }
                        Button("查看 \(file.ref.title)") { model.openDecision(file.ref) }.buttonStyle(.fwSecondary)
                    }
                }
            }
        }
    }

    private var reports: some View {
        FWSection {
            HStack {
                SectionHeader(title: "观测报告")
                Spacer()
                Button("计划与复盘") { model.selected = .briefs }.buttonStyle(.fwSecondary)
            }
            if let issue = briefs.error { ErrorBanner(text: issue) }
            if briefs.briefs.isEmpty { Text("还没有盘前计划或盘后报告。").fwText(.detail).foregroundStyle(FWColors.quiet) }
            ForEach(briefs.briefs.prefix(3)) { item in
                HStack {
                    Text("\(item.sessionDay ?? "—") · \(item.kindLabel)").fwText(.body)
                    Spacer()
                    Button("查看报告") { model.openSource(.brief,String(item.id)) }.buttonStyle(.fwSecondary)
                }
            }
        }
    }

    private var portfolio: some View {
        FWSection {
            HStack {
                SectionHeader(title: "模拟组合", subtitle: "\(paper.chain?.account?.positions.count ?? 0) 只持仓")
                Button("模拟盘") { model.selected = .paper }.buttonStyle(.fwSecondary)
            }
            if let issue = paper.error { ErrorBanner(text:issue) }
            ForEach(paper.chain?.account?.wallets ?? []) { wallet in
                Text("\(wallet.currency) · 可用 \(wallet.cash?.int.map { Money.format($0,currency:wallet.currency) } ?? "—") · 已实现 \(wallet.realized?.int.map { Money.format($0,currency:wallet.currency) } ?? "—")")
                    .fwText(.body).monospacedDigit()
            }
        }
    }

    private var research: some View {
        FWSection {
            HStack {
                SectionHeader(title: "跟踪进展", subtitle: "\(tracking.tasks.count) 个任务")
                Button("跟踪任务") { model.selected = .tracking }.buttonStyle(.fwSecondary)
            }
            if let issue = tracking.error { ErrorBanner(text:issue) }
            ForEach(tracking.tasks.prefix(5)) { task in
                HStack {
                    TrackingStatusBadge(status:task.status)
                    Text(task.title).fwText(.body).lineLimit(2)
                    Spacer()
                    Button("运行历史") { model.openSource(.tracking,task.id) }.buttonStyle(.fwSecondary)
                }
            }
        }
    }

    private func refresh(force: Bool) async {
        error = nil
        now = Date()
        let account = model.activeAccountID
        if force { await store.load(); await store.scan(force:true) }
        guard !Task.isCancelled, model.activeAccountID == account else { return }
        async let a: Void = tracking.loadTasks(account:account)
        async let b: Void = briefs.loadBriefs(market:model.market,account:account)
        async let c: Void = paper.loadChain(account:account,transferCurrency:nil)
        _ = await (a,b,c)
        if !Task.isCancelled { loaded = true }
    }
}

struct DecisionResearchIndex: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: DecisionStore

    var body: some View {
        FWPage(title:"研究",subtitle:"本账户的回答、来源和已保存材料",trailing:{
            Button("研究助手") { model.assistantOpen = true }.buttonStyle(.fwPrimary)
        },bar:{
            fwInput("搜索回答、假设和依据",text:$store.researchQuery).textFieldStyle(FWTextFieldStyle()).frame(maxWidth:420)
        }) {
            FWSection {
                SectionHeader(title:"研究回答")
                let answers = model.messages.reversed().filter { $0.role == .assistant && (store.researchQuery.isEmpty || $0.text.localizedCaseInsensitiveContains(store.researchQuery)) }
                if answers.isEmpty { Text("还没有匹配的回答。").fwText(.detail) }
                ForEach(answers) { message in
                    HStack {
                        Text(verbatim:message.researchPreview).fwText(.body).lineLimit(2)
                        Spacer()
                        Button("查看来源") { model.focusMessage = message.id; model.assistantOpen = true }.buttonStyle(.fwSecondary)
                    }
                }
            }
            FWSection {
                SectionHeader(title:"已选材料")
                ForEach(store.files) { file in
                    if let plan = file.draft ?? file.current?.document,
                       store.researchQuery.isEmpty || plan.thesis.localizedCaseInsensitiveContains(store.researchQuery) ||
                        plan.evidence.contains(where: { $0.text.localizedCaseInsensitiveContains(store.researchQuery) }) {
                        HStack {
                            Text("\(file.symbol) · \(plan.evidence.count) 条 · \(plan.thesis)").lineLimit(2).fwText(.body)
                            Spacer()
                            Button("查看档案") { model.openDecision(file.ref) }.buttonStyle(.fwSecondary)
                        }
                    }
                }
            }
        }
    }
}
