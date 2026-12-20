import SwiftUI
import AppKit

struct BriefsView: View {
    @ObservedObject var model: AppModel
    @State private var history: [JSONValue] = []
    @State private var report: JSONValue?
    @State private var schedule: JSONValue?
    @State private var sectors: [String] = []
    @State private var board = ""
    @State private var daily = true
    @State private var useModel = false
    @State private var planDay = ""
    @State private var scheduled = false
    @State private var pre = "08:30"
    @State private var post = "15:30"
    @State private var loading = true
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    SectionHeader(title: "计划与复盘", subtitle: "交易日快照 · 数据与模型分开标注")
                    Spacer()
                    Button("刷新") { Task { await load() } }.disabled(loading)
                }
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                if let status { StatusMessage(text: status) }
                if loading && history.isEmpty { GlassPanel { LoadingBlock(rows: 5) } }
                GlassPanel {
                    VStack(alignment: .leading, spacing: 16) {
                        SectionHeader(title: "生成观测报告", subtitle: model.market.title)
                        HStack(spacing: 16) {
                            if model.market == .CN {
                                Picker("板块样本", selection: $board) {
                                    Text("全部板块").tag("")
                                    ForEach(sectors, id: \.self) { Text($0).tag($0) }
                                }.frame(maxWidth: 260)
                            } else {
                                TextField("计划交易日 YYYY-MM-DD", text: $planDay).textFieldStyle(GlassTextFieldStyle())
                            }
                            Toggle("读取日 K 线", isOn: $daily)
                            Toggle("生成模型解读", isOn: $useModel)
                        }
                        HStack {
                            Button("生成盘前计划") { Task { await generate("pre") } }.buttonStyle(.borderedProminent)
                            Button("生成盘后复盘") { Task { await generate("post") } }.buttonStyle(.bordered)
                            if busy { ProgressView().controlSize(.small) }
                        }.disabled(busy)
                    }
                }
                if model.market == .CN {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: 16) {
                            SectionHeader(title: "定时报告", subtitle: "下次盘前 \(schedule?["next_at"]?["pre"]?.stringValue ?? "—") · 盘后 \(schedule?["next_at"]?["post"]?.stringValue ?? "—")")
                            Toggle("按交易日自动生成", isOn: $scheduled)
                            HStack {
                                LabeledContent("盘前时间") { TextField("08:30", text: $pre).textFieldStyle(GlassTextFieldStyle()).frame(width: 100) }
                                LabeledContent("盘后时间") { TextField("15:30", text: $post).textFieldStyle(GlassTextFieldStyle()).frame(width: 100) }
                                Button("保存定时") { Task { await saveSchedule() } }.disabled(busy || (scheduled && !daily))
                            }
                            if scheduled && !daily { Text("开启定时报告需要启用日 K 线。").font(.caption).foregroundStyle(.orange) }
                        }
                    }
                }
                HStack(alignment: .top, spacing: 20) {
                    GlassPanel {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionHeader(title: "报告历史")
                            if history.isEmpty && !loading {
                                EmptyState(title: "还没有观测报告", detail: "先选择样本并生成盘前计划或盘后复盘。", systemImage: "calendar")
                            } else {
                                ForEach(Array(history.enumerated()), id: \.offset) { _, item in
                                    Button { Task { await open(item) } } label: {
                                        HStack {
                                            Image(systemName: item["kind"]?.stringValue == "pre" ? "sunrise" : "moon.stars").foregroundStyle(.tint)
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(RecordText.value(item["kind"], key: "kind")).font(.headline)
                                                Text("\(item["session_day"]?.stringValue ?? "交易日待确认") · \(item["origin"]?.stringValue == "scheduled" ? "定时" : "手动")")
                                                    .font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Text(item["created_at"]?.stringValue ?? "").font(.caption).foregroundStyle(.secondary)
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).padding(.vertical, FWSpacing.sm)
                                    Divider()
                                }
                            }
                        }
                    }.frame(width: 300)
                    GlassPanel {
                        VStack(alignment: .leading, spacing: 16) {
                            if let report {
                                SectionHeader(title: RecordText.value(report["kind"], key: "kind"),
                                              subtitle: "\(report["session_day"]?.stringValue ?? "—") · \(report["generated_at"]?.stringValue ?? "")")
                                if let modelText = report["model"]?["text"]?.stringValue, !modelText.isEmpty {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Label("模型解读", systemImage: "sparkles").font(.headline)
                                        Text(modelText).textSelection(.enabled)
                                    }.glassInset()
                                }
                                let wallets = report["wallets"]?.arrayValue ?? []
                                if !wallets.isEmpty {
                                    Text("资金与持仓").font(.headline)
                                    RecordTable(columns: [RecordColumn(key: "currency", title: "币种", width: 64),
                                        RecordColumn(key: "cash", title: "可用"), RecordColumn(key: "value", title: "持仓市值"),
                                        RecordColumn(key: "total_return", title: "总盈亏")], rows: wallets)
                                }
                                let observations = report["observations"]?.arrayValue ?? []
                                if !observations.isEmpty {
                                    Text("观测明细").font(.headline)
                                    RecordTable(columns: [RecordColumn(key: "symbol", title: "证券代码", width: 100),
                                        RecordColumn(key: "date", title: "交易日", width: 100),
                                        RecordColumn(key: "close", title: "收盘"), RecordColumn(key: "change_pct", title: "涨跌幅"),
                                        RecordColumn(key: "volume_ratio", title: "量比"), RecordColumn(key: "source", title: "来源")], rows: observations)
                                }
                                let conditions = report["conditions"]?.arrayValue ?? []
                                if !conditions.isEmpty {
                                    Text("次日观察条件").font(.headline)
                                    ConditionsTableView(conditions: conditions)
                                }
                                DisclosureGroup("报告完整字段") { RecordInspector(value: report) }.tint(.secondary)
                            } else {
                                EmptyState(title: "选择一份报告", detail: "这里会展示资金、行情、观察条件和完整来源字段。", systemImage: "doc.text.magnifyingglass")
                            }
                        }
                    }.frame(maxWidth: .infinity)
                }
            }
        }
        .task(id: "\(model.activeAccountID)-\(model.market.rawValue)") { await load() }
    }

    func load() async {
        loading = true; error = nil
        do {
            async let reports = model.api.request("/api/station/briefs?market=\(model.market.rawValue)", account: model.activeAccountID)
            async let catalog = model.api.request("/api/research-catalog")
            history = try await reports.arrayValue ?? []
            sectors = try await catalog["sectors"]?.objectValue?.keys.sorted() ?? []
            if model.market == .CN {
                schedule = try await model.api.request("/api/station/schedule", account: model.activeAccountID)
                scheduled = schedule?["enabled"]?.boolValue ?? false
                pre = schedule?["times"]?["pre"]?.stringValue ?? "08:30"
                post = schedule?["times"]?["post"]?.stringValue ?? "15:30"
                daily = schedule?["scope"]?["daily"]?.boolValue ?? true
            }
        } catch { self.error = error.fireWatchMessage }
        loading = false
    }

    func open(_ item: JSONValue) async {
        guard let id = item["id"]?.intValue else { report = item; return }
        error = nil
        do { report = try await model.api.request("/api/station/briefs/\(id)", account: model.activeAccountID) }
        catch { self.error = error.fireWatchMessage }
    }

    func generate(_ kind: String) async {
        busy = true; error = nil; status = nil
        var fields = ["kind": JSONValue.text(kind), "boards": .array(board.isEmpty ? sectors.map(JSONValue.text) : [.text(board)]),
                      "watch": .array(model.account.stocks.map { .text($0.symbol) }), "daily": .boolean(daily), "model": .boolean(useModel),
                      "market": .text(model.market.rawValue)]
        if !planDay.isEmpty { fields["plan_day"] = .text(planDay) }
        do {
            report = try await model.api.request("/api/station/briefs", method: "POST", body: .object(fields), account: model.activeAccountID, timeout: 120)
            status = "报告已保存到当前账户。"
            await load()
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }

    func saveSchedule() async {
        busy = true; error = nil; status = nil
        let body = JSONValue.object(["enabled": .boolean(scheduled), "pre": .text(pre), "post": .text(post),
            "boards": .array(board.isEmpty ? sectors.map(JSONValue.text) : [.text(board)]),
            "watch": .array(model.account.stocks.map { .text($0.symbol) }), "daily": .boolean(daily)])
        do {
            schedule = try await model.api.request("/api/station/schedule", method: "PUT", body: body, account: model.activeAccountID)
            status = "交易日定时已保存。"
        } catch { self.error = error.fireWatchMessage }
        busy = false
    }
}

struct ResearchView: View {
    @ObservedObject var model: AppModel
    @State private var draft = ""
    @State private var reportsOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                SectionHeader(title: "研究空间", subtitle: "研究结论与行情证据可追溯")
                Spacer()
                Button("检索机构研报") { reportsOpen = true }
                Button("新建研究") { if !model.researchBusy { model.messages = []; model.researchEvidence = [] } }
            }
            HSplitView {
                VStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 16) {
                                if model.messages.isEmpty {
                                    EmptyState(title: "从一个可验证的问题开始", detail: "例如：比较自选股最近 20 日的趋势、量能与风险。", systemImage: "bubble.left.and.text.bubble.right")
                                        .frame(minHeight: 280)
                                }
                                ForEach(model.messages) { message in
                                    HStack {
                                        if message.role == .user { Spacer(minLength: 64) }
                                        VStack(alignment: .leading, spacing: 8) {
                                            Text(message.role == .user ? "我" : "FireWatch Agent").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                            if message.text.isEmpty && model.researchBusy {
                                                HStack { ProgressView().controlSize(.small); Text("正在读取证据并组织研究…").foregroundStyle(.secondary) }
                                            } else {
                                                Text(message.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                            }
                                        }.padding(16).background(message.role == .user ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 16))
                                        if message.role == .assistant { Spacer(minLength: 32) }
                                    }.id(message.id)
                                }
                            }.padding(16)
                        }.onChange(of: model.messages.count) { _, _ in
                            if let last = model.messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                        }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        TextEditor(text: $draft).font(.body).frame(minHeight: 76, maxHeight: 120)
                            .overlay(alignment: .topLeading) { if draft.isEmpty { Text("输入研究问题，支持 /reports 检索与引用研报").foregroundStyle(.tertiary).padding(8).allowsHitTesting(false) } }
                        HStack {
                            Text("\(model.account.stocks.count) 只自选作为研究范围").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if model.researchBusy {
                                Button("停止生成", systemImage: "stop.fill") { model.stopResearch() }
                            } else {
                                Button("发送", systemImage: "arrow.up") { send() }.buttonStyle(.borderedProminent)
                                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    .keyboardShortcut(.return, modifiers: .command)
                            }
                        }
                    }.padding(16).background(.regularMaterial)
                }.frame(minWidth: 480)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        SectionHeader(title: "证据与引用")
                        if model.researchEvidence.isEmpty {
                            EmptyState(title: "证据随研究返回", detail: "报价、日线、研报和本地研究数据会保留来源。", systemImage: "books.vertical")
                        } else {
                            ForEach(Array(model.researchEvidence.enumerated()), id: \.offset) { _, item in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(item["title"]?.stringValue ?? item["symbol"]?.stringValue ?? item["kind"]?.stringValue ?? "研究证据").font(.headline)
                                    RecordInspector(value: item)
                                }.glassInset()
                            }
                        }
                    }.padding(16)
                }.frame(minWidth: 240, maxWidth: 320)
            }.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }.sheet(isPresented: $reportsOpen) { ReportLibraryView(model: model, draft: $draft) }
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.messages.append(ChatMessage(role: .user, text: text)); draft = ""
        Task { await model.askResearch() }
    }
}

struct ReportLibraryView: View {
    @ObservedObject var model: AppModel
    @Binding var draft: String
    @Environment(\.dismiss) private var dismiss
    @State private var reports: [ResearchReport] = []
    @State private var institutions: [String] = []
    @State private var query = ""
    @State private var institution = ""
    @State private var offset = 0
    @State private var total = 0
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { SectionHeader(title: "机构研报索引", subtitle: "共 \(total) 篇"); Spacer(); Button("完成") { dismiss() } }
            HStack {
                TextField("标题或关键词", text: $query).textFieldStyle(GlassTextFieldStyle()).onSubmit { Task { await search(0) } }
                Picker("机构", selection: $institution) { Text("全部机构").tag(""); ForEach(institutions, id: \.self) { Text($0).tag($0) } }.frame(width: 200)
                Button("搜索") { Task { await search(0) } }.buttonStyle(.borderedProminent)
            }
            if let error { ErrorBanner(text: error) { Task { await search(offset) } } }
            if loading && reports.isEmpty { LoadingBlock(rows: 7) } else {
                List(reports) { report in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            if let url = URL(string: report.url) { Link(report.title, destination: url) } else { Text(report.title) }
                            Text("\(report.institution) · \(report.published)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("引用") {
                            let tag = "[[report:\(report.id)]]"
                            if !draft.contains(tag) { draft += (draft.isEmpty ? "" : "\n") + "《\(report.title)》\(tag)" }
                            dismiss()
                        }.disabled(draft.components(separatedBy: "[[report:").count > 8 && !draft.contains(report.id))
                    }.padding(.vertical, 4)
                }.listStyle(.plain)
            }
            HStack { Button("上一页") { Task { await search(max(0, offset - 10)) } }.disabled(offset == 0 || loading)
                Spacer(); Text("第 \(offset / 10 + 1) 页").foregroundStyle(.secondary); Spacer()
                Button("下一页") { Task { await search(offset + 10) } }.disabled(offset + reports.count >= total || loading) }
        }.padding(24).frame(minWidth: 820, minHeight: 620).task { await search(0) }
    }

    func search(_ start: Int) async {
        loading = true; error = nil
        let path = "/api/research-index?q=\(query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")&institution=\(institution.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")&limit=10&offset=\(start)"
        do {
            let value = try await model.api.request(path)
            reports = value["items"]?.arrayValue?.compactMap(ResearchReport.init(value:)) ?? []
            institutions = value["institutions"]?.arrayValue?.compactMap(\.stringValue) ?? []
            total = value["total"]?.intValue ?? reports.count; offset = start
        } catch { self.error = error.fireWatchMessage }
        loading = false
    }
}

enum SkillFilter: String, CaseIterable {
    case all, enabled, disabled, builtIn, custom
    var title: String {
        switch self {
        case .all: "全部"
        case .enabled: "已启用"
        case .disabled: "未启用"
        case .builtIn: "内置"
        case .custom: "自定义"
        }
    }
}

struct SkillsView: View {
    @ObservedObject var model: AppModel
    @State private var skills: [Skill] = []
    @State private var catalog: [JSONValue] = []
    @State private var selected: Skill?
    @State private var importer = false
    @State private var source = ""
    @State private var query = ""
    @State private var filter: SkillFilter = .all
    @State private var loading = true
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?

    var builtInIDs: Set<String> { Set(catalog.compactMap { $0["id"]?.stringValue }) }
    var filteredSkills: [Skill] {
        skills.filter { skill in
            let matchesQuery = query.isEmpty || skill.title.localizedCaseInsensitiveContains(query) || skill.id.localizedCaseInsensitiveContains(query)
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .enabled: matchesFilter = skill.enabled
            case .disabled: matchesFilter = !skill.enabled
            case .builtIn: matchesFilter = builtInIDs.contains(skill.id)
            case .custom: matchesFilter = !builtInIDs.contains(skill.id)
            }
            return matchesQuery && matchesFilter
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 16) {
                HStack { SectionHeader(title: "技能库", subtitle: "显式启用后才可用于研究"); Spacer(); Button("导入技能") { importer = true }.buttonStyle(.borderedProminent) }
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索技能名称或 ID", text: $query)
                        .textFieldStyle(.plain)
                }
                .padding(FWSpacing.md)
                .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: FWRadius.control))
                HStack(spacing: 8) {
                    ForEach(SkillFilter.allCases, id: \.self) { item in
                        Button(item.title) { filter = item }
                            .buttonStyle(.bordered)
                            .tint(filter == item ? .accentColor : .secondary)
                            .controlSize(.small)
                    }
                }
                if let error { ErrorBanner(text: error) { Task { await load() } } }
                if let status { StatusMessage(text: status) }
                if loading { GlassPanel { LoadingBlock(rows: 6) } }
                ForEach(filteredSkills) { skill in
                    Button { Task { await open(skill) } } label: {
                        HStack(spacing: 16) {
                            Image(systemName: skill.enabled ? "checkmark.circle.fill" : "circle").foregroundStyle(skill.enabled ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(skill.title).font(.headline)
                                HStack(spacing: 6) {
                                    Text(skill.id).font(.caption).foregroundStyle(.secondary)
                                    if builtInIDs.contains(skill.id) {
                                        Badge(text: "内置", tone: .blue)
                                    } else {
                                        Badge(text: "自定义", tone: .orange)
                                    }
                                }
                            }
                            Spacer(); Text(skill.enabled ? "已启用" : "未启用").font(.caption).foregroundStyle(.secondary)
                        }.padding(16).background(selected?.id == skill.id ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 16)).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if !loading && filteredSkills.isEmpty { EmptyState(title: skills.isEmpty ? "还没有技能" : "无匹配技能", detail: skills.isEmpty ? "从 GitHub 的 SKILL.md 导入研究流程。" : "尝试更换搜索词或筛选条件。") }
            }.frame(maxWidth: .infinity)
            GlassPanel {
                VStack(alignment: .leading, spacing: 16) {
                    if let selected {
                        SectionHeader(title: selected.title, subtitle: selected.id)
                        ScrollView { Text(selected.instructions).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        Toggle("启用该技能", isOn: Binding(get: { selected.enabled }, set: { value in Task { await toggle(selected, enabled: value) } })).disabled(busy)
                        Button("在研究中提问") {
                            model.selected = .research
                            model.messages.append(ChatMessage(role: .user, text: "/\(selected.id) 请按该技能复核当前自选股"))
                            Task { await model.askResearch() }
                        }
                        Button("删除技能", role: .destructive) { Task { await remove(selected) } }.disabled(busy)
                    } else { EmptyState(title: "选择技能", detail: "查看说明并明确启用。导入内容只作为研究指令，不会自动执行本机操作。") }
                }
            }.frame(width: 340).frame(maxHeight: 600)
        }.task { await load() }.sheet(isPresented: $importer) { importSheet }
    }

    var importSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("导入 SKILL.md").font(.title2.bold())
            Text("支持 GitHub 文件链接、raw 地址，或直接粘贴技能文本。").foregroundStyle(.secondary)
            TextEditor(text: $source).frame(height: 260).border(.quaternary)
            HStack { Spacer(); Button("取消") { importer = false }; Button("导入") { Task { await importSkill() } }.buttonStyle(.borderedProminent).disabled(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy) }
        }.padding(24).frame(width: 620)
    }

    func load() async {
        loading = true; error = nil
        do {
            async let library = model.api.request("/api/agent/skills")
            async let research = model.api.request("/api/research-catalog")
            skills = try await library.arrayValue?.compactMap(Skill.init(value:)) ?? []
            catalog = try await research["skills"]?.arrayValue ?? []
            if let selected { self.selected = skills.first(where: { $0.id == selected.id }) }
        } catch { self.error = error.fireWatchMessage }
        loading = false
    }
    func open(_ skill: Skill) async {
        do { selected = Skill(value: try await model.api.request("/api/agent/skills/\(skill.id)")) ?? skill }
        catch { self.error = error.fireWatchMessage }
    }
    func toggle(_ skill: Skill, enabled: Bool) async {
        busy = true; error = nil
        do { _ = try await model.api.request("/api/agent/skills/\(skill.id)", method: "PUT", body: .object(["enabled": .boolean(enabled)])); status = enabled ? "技能已启用。" : "技能已停用。"; await load() }
        catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func remove(_ skill: Skill) async {
        busy = true
        do { _ = try await model.api.request("/api/agent/skills/\(skill.id)", method: "DELETE"); selected = nil; status = "技能已删除。"; await load() }
        catch { self.error = error.fireWatchMessage }
        busy = false
    }
    func importSkill() async {
        busy = true; error = nil
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = text.hasPrefix("http") ? JSONValue.object(["url": .text(text)]) : .object(["text": .text(text)])
        do { _ = try await model.api.request("/api/agent/skills", method: "POST", body: body); source = ""; importer = false; status = "技能已导入，请核对说明后启用。"; await load() }
        catch { self.error = error.fireWatchMessage }
        busy = false
    }
}

struct ConditionsTableView: View {
    let conditions: [JSONValue]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                header("证券代码", width: 100)
                header("条件")
                header("观察价", width: 80)
                header("实际值", width: 80)
                header("状态", width: 100)
            }
            .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
            Divider()
            ForEach(Array(conditions.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 12) {
                    cell(row["symbol"]?.stringValue ?? "—", width: 100)
                    cell(row["reason"]?.stringValue ?? "—")
                    cell(row["level"]?.displayText ?? "—", width: 80)
                    cell(row["actual"]?.displayText ?? "—", width: 80)
                    HStack {
                        if let status = row["status"]?.stringValue {
                            Badge(text: status, tone: tone(for: status))
                        } else {
                            Text("—").foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .frame(width: 100)
                }
                .padding(.horizontal, FWSpacing.md).padding(.vertical, FWSpacing.md)
                Divider().opacity(0.5)
            }
        }
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
    }

    func header(_ title: String, width: CGFloat? = nil) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }

    func cell(_ text: String, width: CGFloat? = nil) -> some View {
        Text(text).font(.callout).lineLimit(2)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }

    func tone(for status: String) -> Color {
        switch status {
        case "盘中触达", "量能达标": .green
        case "跟踪中", "等待当日报价", "延时快照": .orange
        case "数据不足", "非计划交易日": .red
        default: .secondary
        }
    }
}
