import SwiftUI

extension TrackingScheduleDTO {
    var frequencyLabel: String {
        if frequency == "weekdays" { return "工作日" }
        let week = ["周一", "周二", "周三", "周四", "周五"]
        if let weekday = weekday?.int, (0..<week.count).contains(weekday) {
            return "每\(week[weekday])"
        }
        return "每周"
    }
}

extension TrackingTaskDTO {
    var status: String { lastRun?.status ?? (enabled ? "等待运行" : "已暂停") }
}

struct TrackingStatusBadge: View {
    let status: String

    var body: some View {
        Text(TrackingStatusBadge.label(status))
            .fwText(.label)
            .padding(.horizontal, FWSpacing.sm).padding(.vertical, FWSpacing.xxs)
            .background(TrackingStatusBadge.tint(status).opacity(0.14), in: Capsule())
            .foregroundStyle(TrackingStatusBadge.tint(status))
    }

    static func label(_ status: String) -> String {
        ["queued": "排队中", "running": "取数中", "done": "完成", "partial": "部分完成",
         "stale": "无新日线", "failed": "失败", "interrupted": "中断", "waiting": "等待运行"][status] ?? status
    }

    static func tint(_ status: String) -> Color {
        switch status {
        case "done": FWColors.connected
        case "partial": FWColors.warningText
        case "running": FWColors.accentText
        case "failed", "interrupted": FWColors.upText
        default: FWColors.quiet
        }
    }
}

struct TrackingRunRow: View {
    let run: TrackingRunDTO
    let onResult: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: FWSpacing.md) {
            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                HStack(spacing: FWSpacing.sm) {
                    Text("\(run.trigger ?? "—") · \(run.dueAt ?? "—")").fwText(.cardTitle)
                    TrackingStatusBadge(status: run.status ?? "—")
                }
                let parts = [run.startedAt.map { "开始 \($0)" },
                             run.finishedAt.map { "结束 \($0)" },
                             run.tradingDate.map { "日线 \($0)" },
                             run.error].compactMap { $0 }.filter { !$0.isEmpty }
                if !parts.isEmpty {
                    Text(parts.joined(separator: " · ")).fwText(.detail).foregroundStyle(FWColors.quiet).lineLimit(2)
                }
            }
            Spacer()
            if run.hasResult {
                Button("查看结果", action: onResult).buttonStyle(.fwSecondary)
            }
        }
        .padding(.vertical, FWSpacing.sm)
    }
}

struct TrackingHistoryView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var trackingStore: TrackingStore
    let task: TrackingTaskDTO
    @State private var selectedRun: TrackingRunDTO?

    var runs: [TrackingRunDTO] { trackingStore.runs }
    var before: Int? { trackingStore.runsBefore }
    var loading: Bool { trackingStore.loading }
    var error: String? { trackingStore.error }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: "运行记录", subtitle: task.title)
            VStack(spacing: 0) {
                if let error { ErrorBanner(text: error) { Task { await load(reset: true) } } }
                if loading && runs.isEmpty {
                    LoadingBlock(rows: 5).padding(FWSpacing.lg)
                } else if runs.isEmpty {
                    EmptyState(title: "暂无运行记录", detail: "点击「立即运行」或等待定时运行后，这里会展示结果。", systemImage: "clock.badge.checkmark")
                        .padding(FWSpacing.lg)
                } else {
                    ScrollView {
                        LazyVStack(spacing: FWSpacing.sm) {
                            ForEach(runs) { run in
                                TrackingRunRow(run: run) {
                                    Task { await openResult(run) }
                                }
                                FWDivider()
                            }
                            if before != nil {
                                Button("加载更早") { Task { await loadOlder() } }
                                    .buttonStyle(.fwSecondary)
                                    .disabled(loading)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            HStack {
                Spacer()
                Button("刷新") { Task { await load(reset: true) } }.buttonStyle(.fwSecondary).disabled(loading)
            }
        }
        .frame(height: 420)
        .fwDialog(width: 620)
        .task { await load(reset: true) }
        .sheet(item: $selectedRun) { run in
            TrackingResultSheet(result: trackingStore.runResult, run: run, error: trackingStore.error)
        }
    }

    func load(reset: Bool) async {
        await trackingStore.loadRuns(taskID: task.id, before: reset ? nil : before, account: model.activeAccountID)
    }

    func loadOlder() async {
        guard let before else { return }
        await trackingStore.loadRuns(taskID: task.id, before: before, account: model.activeAccountID)
    }

    func openResult(_ run: TrackingRunDTO) async {
        selectedRun = run
        await trackingStore.loadRunResult(taskID: task.id, runID: run.id, account: model.activeAccountID)
    }
}

struct TrackingResultSheet: View {
    let result: TrackingResultBodyDTO?
    let run: TrackingRunDTO
    let error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: "跟踪结果")
            if let error { ErrorBanner(text:error) }
            else if result == nil { LoadingBlock(rows:2) }
            ScrollView {
                VStack(alignment: .leading, spacing: FWSpacing.xl) {
                    HStack {
                        TrackingStatusBadge(status: run.status ?? "—")
                        Text("运行 #\(run.id)").fwText(.caption).foregroundStyle(FWColors.quiet)
                        Spacer()
                    }
                    if let artifact = result?.artifact {
                        FWSection {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                SectionHeader(title: "选股快照", subtitle: artifact.tradingDate)
                                if !artifact.rows.isEmpty {
                                    FWDataTable<FWTableJSONRow>(
                                        columns: fwJSONTableColumns([
                                            (key: "symbol", title: "证券代码", numeric: false, signed: false),
                                            (key: "name", title: "名称", numeric: false, signed: false),
                                            (key: "close", title: "收盘", numeric: true, signed: false),
                                            (key: "change_pct", title: "涨跌幅", numeric: true, signed: true),
                                        ]),
                                        rows: fwJSONRows(jsonRows(artifact.rows)),
                                        emptyText: "暂无选股快照"
                                    )
                                }
                                HStack {
                                    MetricView(label: "候选", value: artifact.eligible?.value.map { String($0) } ?? "—")
                                    MetricView(label: "总数", value: artifact.total?.value.map { String($0) } ?? "—")
                                    MetricView(label: "资料来源", value: artifact.provider ?? "—")
                                }
                            }
                        }
                    }
                    if let report = result?.report, !report.isEmpty {
                        FWSection {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                SectionHeader(title: "跟踪报告")
                                Text(report).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    FWSection {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "完整字段")
                            RecordInspector(value: .object([
                                "状态": .text(run.status ?? "—"),
                                "触发方式": .text(run.trigger ?? "—"),
                                "应运行时间": .text(run.dueAt ?? "—"),
                                "开始时间": .text(run.startedAt ?? "—"),
                                "结束时间": .text(run.finishedAt ?? "—"),
                                "日线日期": .text(run.tradingDate ?? "—"),
                                "错误": .text(run.error ?? "无"),
                            ]))
                        }
                    }
                }
                .padding(FWSpacing.lg)
            }
        }
        .frame(height: 480)
        .fwDialog(width: 720)
    }
}

struct TrackingTaskCard: View {
    let task: TrackingTaskDTO
    let busy: Bool
    let onToggle: () -> Void
    let onRun: () -> Void
    let onEdit: () -> Void
    let onHistory: () -> Void

    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                        Text(task.title).fwText(.cardTitle)
                        Text("\(task.symbols.count) 只 · \(task.schedule.frequencyLabel) \(task.schedule.time)").fwText(.caption).foregroundStyle(FWColors.quiet)
                    }
                    Spacer()
                    TrackingStatusBadge(status: task.status)
                }
                if let next = task.nextAt {
                    Text("下次 \(next)").fwText(.caption).foregroundStyle(FWColors.quiet)
                } else {
                    Text("已暂停").fwText(.detail).foregroundStyle(FWColors.quiet)
                }
                if let question = task.question, !question.isEmpty {
                    Text(question).fwText(.detail).foregroundStyle(FWColors.quiet).lineLimit(2)
                }
                DecisionLinkButton(kind: .tracking, target: task.id, symbols: task.symbols)
                HStack(spacing: FWSpacing.sm) {
                    Button("立即运行", systemImage: "play.fill", action: onRun)
                        .buttonStyle(.fwSecondary)
                        .disabled(busy || ["queued", "running"].contains(task.lastRun?.status ?? ""))
                    Button(task.enabled ? "暂停" : "恢复", systemImage: task.enabled ? "pause.fill" : "play",
                           action: onToggle)
                        .buttonStyle(.fwSecondary)
                        .disabled(busy)
                    Button("改期", systemImage: "pencil", action: onEdit)
                        .buttonStyle(.fwSecondary)
                        .disabled(busy)
                    Button("记录", systemImage: "clock.arrow.2.circlepath", action: onHistory)
                        .buttonStyle(.fwSecondary)
                        .disabled(busy)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

struct TrackingEditSheet: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var trackingStore: TrackingStore
    let task: TrackingTaskDTO
    @Binding var isPresented: Bool
    @State private var frequency: String
    @State private var time: String
    @State private var weekday: Int
    @State private var saving = false
    @State private var error: String?

    init(model: AppModel, task: TrackingTaskDTO, isPresented: Binding<Bool>) {
        self.model = model
        self.task = task
        self._isPresented = isPresented
        self._frequency = State(initialValue: task.schedule.frequency)
        self._time = State(initialValue: task.schedule.time)
        self._weekday = State(initialValue: task.schedule.weekday?.int ?? 4)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: "调整跟踪时间", subtitle: task.title)
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                FWField("运行频率") {
                    FWSegmentedControl(
                        options: [FWSegmentedOption(value: "weekdays", label: "工作日"), FWSegmentedOption(value: "weekly", label: "每周")],
                        selection: $frequency
                    )
                }
                if frequency == "weekly" {
                    FWField("星期") {
                        FWDropdown(
                            selection: $weekday,
                            options: [(0, "周一"), (1, "周二"), (2, "周三"), (3, "周四"), (4, "周五")].map { FWDropdownOption(value: $0.0, label: $0.1) },
                            fillWidth: true
                        )
                    }
                }
                FWField("运行时间") {
                    fwInput("HH:MM", text: $time)
                        .textFieldStyle(FWTextFieldStyle())
                }
            }
            if let error { ErrorBanner(text: error) }
            HStack(spacing: FWSpacing.sm) {
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("取消") { isPresented = false }.buttonStyle(.fwSecondary)
                Button("保存") { Task { await save() } }
                    .buttonStyle(.fwPrimary)
                    .disabled(saving || !isValidTime(time))
            }
        }
        .fwDialog()
    }

    func isValidTime(_ value: String) -> Bool {
        value.range(of: "^(?:[01][0-9]|2[0-3]):[0-5][0-9]$", options: .regularExpression) != nil
    }

    func save() async {
        saving = true; error = nil
        await trackingStore.saveTask(id: task.id, frequency: frequency, time: time, weekday: weekday, account: model.activeAccountID)
        if let error = trackingStore.error { self.error = error }
        else { isPresented = false }
        saving = false
    }
}

struct TrackingView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject var trackingStore: TrackingStore
    @State private var busy = false
    @State private var editing: TrackingTaskDTO?
    @State private var history: TrackingTaskDTO?

    var tasks: [TrackingTaskDTO] { trackingStore.tasks }
    var loading: Bool { trackingStore.loading }
    var error: String? { trackingStore.error }
    var status: String? { trackingStore.status }

    var body: some View {
        FWPage(
            title: "跟踪任务",
            subtitle: "按选股结果持续跟踪日线变化",
            trailing: {
                Button { Task { await load() } } label: {
                    HStack(spacing: FWSpacing.xs) {
                        FWIcon("lucide-refresh-cw", size: 13)
                        Text(loading ? "刷新中…" : "刷新")
                    }
                }
                .buttonStyle(.fwSecondary)
                .disabled(loading || busy)
            },
            content: {
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                if let status { StatusMessage(text: status) }
                if loading && tasks.isEmpty {
                    FWSection { LoadingBlock(rows: 5) }
                } else if tasks.isEmpty {
                    FWSection { EmptyState(title: "还没有跟踪任务", detail: "完成一次 A 股选股研究后，可在研究空间建立跟踪。", systemImage: "clock.badge.xmark") }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 400), spacing: FWSpacing.lg)], spacing: FWSpacing.lg) {
                        ForEach(tasks) { task in
                            TrackingTaskCard(task: task, busy: busy,
                                onToggle: { Task { await toggle(task) } },
                                onRun: { Task { await run(task) } },
                                onEdit: { editing = task },
                                onHistory: { history = task })
                        }
                    }
                }
            }
        )
        .task(id: model.activeAccountID) {
            let target = model.takeSource(.tracking)
            await load()
            if let target, !Task.isCancelled { history = tasks.first { $0.id == target } }
        }
        .sheet(item: $editing) { task in
            TrackingEditSheet(model: model, task: task, isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }))
        }
        .sheet(item: $history) { task in
            TrackingHistoryView(model: model, task: task)
        }
    }

    func load() async {
        await trackingStore.loadTasks(account: model.activeAccountID)
    }

    func toggle(_ task: TrackingTaskDTO) async {
        busy = true
        await trackingStore.toggleTask(id: task.id, enabled: !task.enabled, account: model.activeAccountID)
        trackingStore.status = task.enabled ? "已暂停跟踪" : "已恢复跟踪"
        busy = false
    }

    func run(_ task: TrackingTaskDTO) async {
        busy = true
        await trackingStore.runTask(id: task.id, account: model.activeAccountID)
        busy = false
    }
}
