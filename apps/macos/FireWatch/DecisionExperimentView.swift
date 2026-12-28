import SwiftUI

private func variantTitle(_ key: String) -> String {
    key == "top" ? "各板块只买第一名" : "买入全部入选标的"
}

struct DecisionTrialSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: DecisionStore
    @Environment(\.dismiss) private var dismiss
    let ref: DecisionRef
    let link: DecisionLink
    @State var question: String
    @State private var start = ""
    @State private var end = ""
    @State private var variant = "top"
    @State private var run: BacktestRunDTO?
    @State private var error: String?
    @State private var busy = false
    @State private var request = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: "登记复验 · \(ref.title)", subtitle: link.label)
            if let run {
                Text("原回测 \(run.start ?? "—") 至 \(run.end ?? "—") · 初始资金 \(run.capital?.int.map { Money.format($0) } ?? "—")")
                decisionField("检验问题", $question)
                FWField("锁定策略") {
                    FWDropdown(selection: $variant, options: run.variants.map {
                        FWDropdownOption(value: $0.id, label: variantTitle($0.id))
                    }, fillWidth: true)
                }
                HStack {
                    decisionField("检验起日", $start, "YYYY-MM-DD")
                    decisionField("结束日", $end, "YYYY-MM-DD")
                }
                Text("检验区间须晚于原回测，最长一年。使用原参数和费用规则，对照 \(PortfolioHistory.benchmark) 的同期收益，另列最大回撤、费用与成交笔数。")
                Text("只有登记后开始、且与本账户其他实验、回测及进化样本没有标的和日期重叠的区间，才计为独立前向检验。")
                    .foregroundStyle(FWColors.muted)
            } else if error == nil { ProgressView() }
            if let error { ErrorBanner(text: error) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(.fwSecondary)
                Button("锁定参数和区间") { save() }.buttonStyle(.fwPrimary)
                    .disabled(run == nil || question.isEmpty || start.isEmpty || end.isEmpty)
            }
        }
        .fwText(.body).fwDialog(width: 492).disabled(busy).interactiveDismissDisabled(busy)
        .task {
            do {
                run = try await model.api.requestCodable("/api/research/portfolio-backtests/\(link.target)", account: store.account)
                variant = run?.variants.first?.id ?? "top"
            } catch { self.error = error.fireWatchMessage }
        }
    }

    private func save() {
        let trial = DecisionTrial(id: request, run: link.target, variant: variant, start: start, end: end, question: question)
        busy = true
        Task {
            defer { busy = false }
            do {
                try await store.submit(.lock(ref, trial), request: request)
                dismiss()
            } catch { self.error = error.fireWatchMessage }
        }
    }
}

struct DecisionExperimentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: DecisionStore
    let experiment: DecisionExperiment
    @State private var busy = false
    @State private var error: String?
    @State private var verified = false

    var body: some View {
        let lock = experiment.lock
        let trial = lock.trial
        let finished = experiment.result != nil
        let ready = (try? PortfolioHistory.parseDay(trial.end).addingTimeInterval(54_000)) ?? .distantFuture
        FWSection {
            SectionHeader(title: experiment.result?.classification ?? "复验已登记", subtitle: trial.question)
            Text("\(trial.start) 至 \(trial.end) · \(variantTitle(trial.variant)) · 基准 \(PortfolioHistory.benchmark)")
            if let result = experiment.result {
                Text("收益 \(Money.percent(result.returnPct)) · 基准 \(Money.percent(result.benchmarkPct)) · 最大回撤 \(Money.percent(result.drawdownPct))")
                Text("\(result.sessions) 个交易日 · 成交 \(result.fills) 笔 · 费用 \(Money.format(result.fees))")
            } else if ready > Date() {
                Text("结束日收盘后可运行。历史区间只作探索性复验。").foregroundStyle(FWColors.muted)
            }
            DisclosureGroup("登记依据与冻结参数") {
                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                    Text("登记于 \(lock.created) · 资金 \(Money.format(lock.capital))")
                    Text("标的 \(lock.symbols.joined(separator: "、"))")
                    Text("原回测 \(lock.trainingStart) 至 \(lock.trainingEnd) · \(lock.trainingHash)")
                    ForEach(lock.candidates.keys.sorted(), id: \.self) { key in
                        Text("\(variantTitle(key)) · \(lock.candidates[key] ?? "—")")
                    }
                    if let result = experiment.result { Text("检验输入 \(result.inputHash)") }
                    RecordInspector(value: lock.parameters)
                }.frame(maxWidth: .infinity, alignment: .leading).fwText(.detail)
            }
            if !experiment.failures.isEmpty {
                DisclosureGroup("失败记录（\(experiment.failures.count)）") {
                    Text(experiment.failures.joined(separator: "\n")).fwText(.detail)
                }
            }
            if let error { ErrorBanner(text: error) }
            HStack {
                Button("原回测") { model.openSource(.backtest, trial.run) }.buttonStyle(.fwSecondary)
                Button(finished ? "冻结复跑" : "运行复验") { evaluate() }
                    .buttonStyle(.fwSecondary).disabled(busy || (!finished && ready > Date()))
                if busy { ProgressView().controlSize(.small) }
                if verified { Text("与冻结结果一致").fwText(.detail) }
            }
        }
    }

    private func evaluate() {
        let session = store.session
        let replay = experiment.result != nil
        busy = true
        verified = false
        error = nil
        Task {
            defer { busy = false }
            do {
                _ = try await model.api.evaluateExperiment(experiment.id, account: store.account)
                verified = replay
            } catch { self.error = error.fireWatchMessage }
            if session == store.session { await store.load() }
        }
    }
}
