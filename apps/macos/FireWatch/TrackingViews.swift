import SwiftUI

struct TrackingStatusBadge: View {
    let status: String

    var body: some View {
        Text(TrackingStatusBadge.label(status))
            .font(.caption.weight(.semibold))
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
        case "done": .green
        case "partial": .orange
        case "queued", "waiting": .secondary
        case "running": .blue
        case "failed", "interrupted": .red
        case "stale": .gray
        default: .secondary
        }
    }
}

struct TrackingRunRow: View {
    let run: TrackingRun
    let onResult: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: FWSpacing.md) {
            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                HStack(spacing: FWSpacing.sm) {
                    Text("\(run.triggerLabel) · \(run.dueAt ?? "—")").font(.headline)
                    TrackingStatusBadge(status: run.status)
                }
                let parts = [run.startedAt.map { "开始 \($0)" },
                             run.finishedAt.map { "结束 \($0)" },
                             run.tradingDate.map { "日线 \($0)" },
                             run.error].compactMap { $0 }.filter { !$0.isEmpty }
                if !parts.isEmpty {
                    Text(parts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            if run.hasResult {
                Button("查看结果", action: onResult).buttonStyle(FWSecondaryButtonStyle())
            }
        }
        .padding(.vertical, FWSpacing.sm)
    }
}

struct TrackingHistoryView: View {
    @ObservedObject var model: AppModel
    let task: TrackingTask
    @Binding var isPresented: Bool
    @State private var runs: [TrackingRun] = []
    @State private var before: Int?
    @State private var loading = true
    @State private var error: String?
    @State private var selectedResult: JSONValue?
    @State private var selectedRun: TrackingRun?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let error { ErrorBanner(text: error) { Task { await load(reset: true) } } }
                if loading && runs.isEmpty {
                    LoadingBlock(rows: 5).padding(FWSpacing.lg)
                } else if runs.isEmpty {
                    EmptyState(title: "暂无运行记录", detail: "点击「立即运行」或等待定时运行后，这里会展示结果。", systemImage: "clock.badge.checkmark")
                        .padding(FWSpacing.lg)
                } else {
                    List {
                        ForEach(runs) { run in
                            TrackingRunRow(run: run) {
                                Task { await openResult(run) }
                            }
                        }
                        if before != nil {
                            Button("加载更早") { Task { await loadOlder() } }
                                .disabled(loading)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("运行记录 · \(task.title)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { isPresented = false } }
                ToolbarItem(placement: .primaryAction) { Button("刷新") { Task { await load(reset: true) } }.disabled(loading) }
            }
        }
        .frame(minWidth: 620, minHeight: 420)
        .task { await load(reset: true) }
        .sheet(item: Binding(get: { selectedResult.map { TrackingResultHolder(result: $0, run: selectedRun!) } },
                             set: { if $0 == nil { selectedResult = nil; selectedRun = nil } })) { holder in
            TrackingResultSheet(result: holder.result, run: holder.run)
        }
    }

    func load(reset: Bool) async {
        loading = true; error = nil
        do {
            let value = try await model.api.request("/api/tracking/tasks/\(task.id)/runs",
                                                    account: model.activeAccountID)
            let rows = (value["runs"]?.arrayValue ?? []).compactMap(TrackingRun.init(value:))
            runs = rows
            before = value["before"]?.intValue
        } catch { self.error = error.fireWatchMessage }
        loading = false
    }

    func loadOlder() async {
        guard let before else { return }
        loading = true; error = nil
        do {
            let value = try await model.api.request("/api/tracking/tasks/\(task.id)/runs?before=\(before)",
                                                    account: model.activeAccountID)
            let rows = (value["runs"]?.arrayValue ?? []).compactMap(TrackingRun.init(value:))
            let merged = (runs + rows).sorted { $0.id > $1.id }
            var seen = Set<Int>()
            runs = merged.filter { seen.insert($0.id).inserted }
            self.before = value["before"]?.intValue
        } catch { self.error = error.fireWatchMessage }
        loading = false
    }

    func openResult(_ run: TrackingRun) async {
        do {
            let value = try await model.api.request("/api/tracking/tasks/\(task.id)/runs/\(run.id)",
                                                    account: model.activeAccountID)
            selectedRun = run
            selectedResult = value["result"]
        } catch { self.error = error.fireWatchMessage }
    }
}

struct TrackingResultHolder: Identifiable {
    let id = UUID()
    let result: JSONValue
    let run: TrackingRun
}

struct TrackingResultSheet: View {
    let result: JSONValue
    let run: TrackingRun
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: FWSpacing.xl) {
                    HStack {
                        TrackingStatusBadge(status: run.status)
                        Text("运行 #\(run.id)").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    }
                    if let artifact = result["artifact"] {
                        GlassPanel {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                SectionHeader(title: "选股快照", subtitle: artifact["trading_date"]?.stringValue)
                                if let rows = artifact["rows"]?.arrayValue, !rows.isEmpty {
                                    RecordTable(columns: [RecordColumn(key: "symbol", title: "证券代码", width: 100),
                                                          RecordColumn(key: "name", title: "名称", width: 120),
                                                          RecordColumn(key: "close", title: "收盘"),
                                                          RecordColumn(key: "change_pct", title: "涨跌幅")], rows: rows)
                                }
                                HStack {
                                    MetricView(label: "候选", value: artifact["eligible"]?.displayText ?? "—")
                                    MetricView(label: "总数", value: artifact["total"]?.displayText ?? "—")
                                    MetricView(label: "资料来源", value: artifact["provider"]?.stringValue ?? "—")
                                }
                            }
                        }
                    }
                    if let report = result["report"]?.stringValue, !report.isEmpty {
                        GlassPanel {
                            VStack(alignment: .leading, spacing: FWSpacing.md) {
                                SectionHeader(title: "跟踪报告")
                                Text(report).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    GlassPanel {
                        VStack(alignment: .leading, spacing: FWSpacing.md) {
                            SectionHeader(title: "完整字段")
                            RecordInspector(value: result)
                        }
                    }
                }
                .padding(FWSpacing.lg)
            }
            .navigationTitle("跟踪结果")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .frame(minWidth: 720, minHeight: 520)
    }
}

struct TrackingTaskCard: View {
    let task: TrackingTask
    let busy: Bool
    let onToggle: () -> Void
    let onRun: () -> Void
    let onEdit: () -> Void
    let onHistory: () -> Void

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                        Text(task.title).font(.headline)
                        Text("\(task.symbols.count) 只 · \(task.frequencyLabel) \(task.schedule.time)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    TrackingStatusBadge(status: task.status)
                }
                if let next = task.nextAt {
                    Text("下次 \(next)").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("已暂停").font(.caption).foregroundStyle(.secondary)
                }
                if !task.question.isEmpty {
                    Text(task.question).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: FWSpacing.sm) {
                    Button("立即运行", systemImage: "play.fill", action: onRun)
                        .buttonStyle(FWSecondaryButtonStyle())
                        .disabled(busy || ["queued", "running"].contains(task.lastRun?.status))
                    Button(task.enabled ? "暂停" : "恢复", systemImage: task.enabled ? "pause.fill" : "play",
                           action: onToggle)
                        .buttonStyle(FWSecondaryButtonStyle())
                        .disabled(busy)
                    Button("改期", systemImage: "pencil", action: onEdit)
                        .buttonStyle(FWSecondaryButtonStyle())
                        .disabled(busy)
                    Button("记录", systemImage: "clock.arrow.2.circlepath", action: onHistory)
                        .buttonStyle(FWSecondaryButtonStyle())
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
    let task: TrackingTask
    @Binding var isPresented: Bool
    @State private var frequency: String
    @State private var time: String
    @State private var weekday: Int
    @State private var saving = false
    @State private var error: String?

    init(model: AppModel, task: TrackingTask, isPresented: Binding<Bool>) {
        self.model = model
        self.task = task
        self._isPresented = isPresented
        self._frequency = State(initialValue: task.schedule.frequency)
        self._time = State(initialValue: task.schedule.time)
        self._weekday = State(initialValue: task.schedule.weekday ?? 4)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            PageHeader(title: "调整跟踪时间", subtitle: task.title)
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                FWFormRow(label: "运行频率", labelWidth: 88) {
                    FWSegmentedControl(
                        options: [FWSegmentedOption(value: "weekdays", label: "工作日"), FWSegmentedOption(value: "weekly", label: "每周")],
                        selection: $frequency
                    )
                }
                if frequency == "weekly" {
                    FWFormRow(label: "星期", labelWidth: 88) {
                        FWDropdown(
                            selection: $weekday,
                            options: [(0, "周一"), (1, "周二"), (2, "周三"), (3, "周四"), (4, "周五")].map { FWDropdownOption(value: $0.0, label: $0.1) },
                            minWidth: 140
                        )
                    }
                }
                FWFormRow(label: "运行时间", labelWidth: 88) {
                    TextField("HH:MM", text: $time)
                        .textFieldStyle(GlassTextFieldStyle())
                        .frame(maxWidth: 140)
                }
            }
            if let error { ErrorBanner(text: error) }
            HStack(spacing: FWSpacing.sm) {
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("取消") { isPresented = false }.buttonStyle(FWSecondaryButtonStyle())
                Button("保存") { Task { await save() } }
                    .buttonStyle(FWPrimaryButtonStyle())
                    .disabled(saving || !isValidTime(time))
            }
        }
        .padding(FWSpacing.xxl)
        .frame(width: 440)
    }

    func isValidTime(_ value: String) -> Bool {
        value.range(of: "^(?:[01][0-9]|2[0-3]):[0-5][0-9]$", options: .regularExpression) != nil
    }

    func save() async {
        saving = true; error = nil
        let body = JSONValue.object(["frequency": .text(frequency), "time": .text(time),
                                     "weekday": .number(Double(weekday))])
        do {
            _ = try await model.api.request("/api/tracking/tasks/\(task.id)", method: "PATCH", body: body,
                                            account: model.activeAccountID)
            isPresented = false
        } catch { self.error = error.fireWatchMessage }
        saving = false
    }
}

struct TrackingView: View {
    @ObservedObject var model: AppModel
    @State private var tasks: [TrackingTask] = []
    @State private var loading = true
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?
    @State private var editing: TrackingTask?
    @State private var history: TrackingTask?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                HStack(alignment: .center) {
                    PageHeader(title: "跟踪任务", subtitle: "按选股结果持续跟踪日线变化")
                    Spacer()
                    Button { Task { await load() } } label: {
                        HStack(spacing: FWSpacing.xs) {
                            FWIcon("lucide-refresh-cw", size: 13)
                            Text(loading ? "刷新中…" : "刷新")
                        }
                    }
                    .buttonStyle(FWSecondaryButtonStyle())
                    .disabled(loading || busy)
                }
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                if let status { StatusMessage(text: status) }
                if loading && tasks.isEmpty {
                    GlassPanel { LoadingBlock(rows: 5) }
                } else if tasks.isEmpty {
                    GlassPanel { EmptyState(title: "还没有跟踪任务", detail: "完成一次 A 股选股研究后，可在 Web 工作台或研究空间建立跟踪。", systemImage: "clock.badge.xmark") }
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
            .padding(.bottom, FWSpacing.xxl)
        }
        .task(id: model.activeAccountID) { await load() }
        .sheet(item: $editing) { task in
            TrackingEditSheet(model: model, task: task, isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }))
        }
        .sheet(item: $history) { task in
            TrackingHistoryView(model: model, task: task,
                                isPresented: Binding(get: { history != nil }, set: { if !$0 { history = nil } }))
        }
    }

    func load() async {
        loading = true; error = nil
        do {
            let value = try await model.api.request("/api/tracking/tasks", account: model.activeAccountID)
            tasks = value.arrayValue?.compactMap(TrackingTask.init(value:)) ?? []
        } catch { self.error = error.fireWatchMessage }
        loading = false
    }

    func toggle(_ task: TrackingTask) async {
        busy = true; error = nil; status = nil
        let body = JSONValue.object(["enabled": .boolean(!task.enabled)])
        do {
            _ = try await model.api.request("/api/tracking/tasks/\(task.id)", method: "PATCH", body: body,
                                            account: model.activeAccountID)
            status = task.enabled ? "已暂停跟踪" : "已恢复跟踪"
            await load()
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }

    func run(_ task: TrackingTask) async {
        busy = true; error = nil; status = nil
        do {
            _ = try await model.api.request("/api/tracking/tasks/\(task.id)/runs", method: "POST",
                                            body: .object([:]), account: model.activeAccountID)
            status = "已提交运行"
            await load()
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
}
