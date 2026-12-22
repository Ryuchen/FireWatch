import SwiftUI

func evoCampaignStatusMeta(_ status: String) -> (label: String, tone: String) {
    switch status {
    case "ready": return ("待启动", "muted")
    case "running": return ("进化中", "accent")
    case "pause_requested": return ("暂停中", "warning")
    case "paused": return ("已暂停", "warning")
    case "completed": return ("已完成", "down")
    case "failed": return ("失败", "up")
    default: return (status.isEmpty ? "未知" : status, "muted")
    }
}

func evoHypothesisStatusMeta(status: String, paperStrategyID: String?) -> (label: String, tone: String) {
    if let ps = paperStrategyID, !ps.isEmpty { return ("已部署模拟", "accent") }
    switch status {
    case "ai_error": return ("AI 异常", "up")
    case "proposed": return ("待处理", "muted")
    case "validating": return ("验证中", "accent")
    case "critic_rejected": return ("红队否决", "warning")
    case "gate_passed": return ("通过门控", "down")
    case "gate_failed": return ("未过门控", "muted")
    case "error": return ("验证异常", "up")
    default: return (status.isEmpty ? "未知" : status, "muted")
    }
}

func evoStageLabel(_ stage: String) -> String {
    switch stage {
    case "idle": "就绪"
    case "alpha": "生成假设"
    case "critic": "红队审查"
    case "cio": "CIO ReAct 决策"
    case "validation": "回测与稳健性验证"
    case "attribution": "归因复盘"
    case "done": "已完成"
    case "paused": "已暂停"
    default: stage
    }
}

func evoRoleTraceLabel(_ role: String) -> String {
    switch role {
    case "cio": "CIO 总调度"
    case "alpha": "Alpha 研究员"
    case "critic": "红队审查官"
    case "validator": "回测验证器"
    case "attribution": "归因分析师"
    default: role
    }
}

func evoTraceKindLabel(_ kind: String) -> String {
    switch kind {
    case "tool_call": "调用工具"
    case "final": "输出结论"
    case "final_error": "结论自纠"
    case "tool_error": "工具异常"
    case "format_error": "格式自纠"
    default: kind
    }
}

func evoFailureModeLabel(_ mode: String) -> String {
    switch mode {
    case "alpha_confirmed": "信号机制得到验证"
    case "none": "通过全部门控"
    case "insufficient_trades": "样本外交易不足"
    case "signal_negative": "信号收益不足"
    case "overfit_oos_decay": "样本外过拟合衰减"
    case "drawdown_excess": "回撤超出预算"
    case "robustness_fragile": "邻域稳健性脆弱"
    case "cost_sensitive": "成本吞噬收益"
    case "shadow_decay": "近期留出恶化"
    case "data_or_engine_error": "数据或引擎异常"
    default: mode
    }
}

func evoModeMeta(_ mode: String) -> (label: String, tone: String) {
    switch mode {
    case "react_ai": return ("AI 驱动 · ReAct", "accent")
    case "model_required": return ("需配置模型", "warning")
    case "model": return ("模型驱动", "accent")
    case "heuristic_fallback": return ("启发式降级", "warning")
    case "heuristic": return ("启发式进化", "muted")
    case "rule_engine": return ("规则审查", "muted")
    case "deterministic": return ("纯代码", "accent")
    default: return ("规则驱动", "muted")
    }
}

func evoFormatPct(_ value: Double?) -> String {
    guard let value, value.isFinite else { return "—" }
    return String(format: "%.2f%%", value)
}

func evoGateSummary(_ run: JSONValue?) -> String {
    guard let run else { return "等待验证" }
    let status = run["status"]?.stringValue ?? ""
    if status == "running" { return "等待验证" }
    let gate = run["gate"]
    if status == "error" || gate == nil {
        let reasons = run["metrics"]?["error"]?.stringValue ?? gate?["reasons"]?.arrayValue?.first?.stringValue ?? "验证未完成"
        return status == "error" ? "验证异常：" + reasons : reasons
    }
    let checks = gate?["checks"]?.arrayValue ?? []
    let passedCount = checks.filter { $0["passed"]?.boolValue == true }.count
    if gate?["passed"]?.boolValue == true { return "通过 \(passedCount)/\(checks.count) 项硬门控" }
    let firstReason = gate?["reasons"]?.arrayValue?.first?.stringValue ?? "未达门控"
    return "通过 \(passedCount)/\(checks.count) · " + firstReason
}

func evoCampaignRatio(done: Int, max maxValue: Int) -> Double {
    guard maxValue > 0 else { return 0 }
    return Swift.min(1.0, Swift.max(0.0, Double(done) / Double(maxValue)))
}

func evoUniverseNames(campaign: JSONValue?) -> String {
    let symbols = campaign?["symbols"]?.arrayValue?.compactMap { $0.stringValue } ?? []
    let names = campaign?["names"]?.objectValue ?? [:]
    let labels = symbols.map { names[$0]?.stringValue ?? $0 }
    guard !labels.isEmpty else { return "—" }
    let head = labels.prefix(8).joined(separator: "、")
    return labels.count > 8 ? "\(head) 等 \(labels.count) 只" : head
}

func evoUniverseCapsules(campaign: JSONValue?) -> [(symbol: String, label: String)] {
    let symbols = campaign?["symbols"]?.arrayValue?.compactMap { $0.stringValue } ?? []
    let names = campaign?["names"]?.objectValue ?? [:]
    return symbols.map { sym in
        let name = names[sym]?.stringValue ?? sym
        let code = displayCodeUpper(sym)
        return (sym, name == code ? code : "\(name) · \(code)")
    }
}

func evoSpecChips(_ spec: JSONValue?) -> [String] {
    let strategy = spec?["strategy"]
    let template = strategy?["template"]?.stringValue ?? "breakout"
    let templateLabel: String
    switch template {
    case "breakout": templateLabel = "放量突破"
    case "ma_cross": templateLabel = "EMA 趋势交叉"
    case "rsi_reversion": templateLabel = "RSI 均值回归"
    case "boll_reversion": templateLabel = "BOLL 均值回归"
    default: templateLabel = template
    }
    var chips = [templateLabel]
    if let params = strategy?["parameters"]?.objectValue, !params.isEmpty {
        let pairs = params.keys.sorted().compactMap { key -> String? in
            guard let num = params[key]?.doubleValue else { return nil }
            return "\(key)=\(String(format: "%g", num))"
        }
        if !pairs.isEmpty { chips.append(pairs.joined(separator: " ")) }
    }
    let rules = spec?["rules"]
    let hold = rules?["hold_sessions"]?.intValue.map(String.init) ?? "—"
    let pos = rules?["position_pct"]?.doubleValue.map { String(format: "%g", $0) } ?? "—"
    chips.append("持有\(hold)日")
    chips.append("仓位\(pos)%")
    chips.append((spec?["variant"]?.stringValue ?? "top") == "all" ? "全池变体" : "优选变体")
    if let rvol = spec?["plan"]?["criteria"]?["min_rvol"]?.doubleValue {
        chips.append("量比≥\(String(format: "%g", rvol))")
    }
    return chips
}

struct EvolutionView: View {
    @ObservedObject var model: AppModel
    @State private var overview: JSONValue?
    @State private var detail: JSONValue?
    @State private var selectedID: String?
    @State private var showCreate = false
    @State private var showGate = false
    @State private var loadingOverview = false
    @State private var busy = false
    @State private var notice = ""
    @State private var errorText = ""
    @State private var gateDefaults: [String: Double] = EvolutionView.defaultGateValues

    @State private var goalText = "在样本外与稳健性约束下改进模拟盘收益回撤表现"
    @State private var selectedStocks: [StockCapsuleItem] = []
    @State private var fullTraces: [String: JSONValue] = [:]
    @State private var openTraceIDs: Set<String> = []
    @State private var startText = ""
    @State private var endText = ""
    @State private var maxGenText = "3"
    @State private var perGenText = "2"
    @State private var autoDeploy = false
    @State private var confirmDelete = false
    @State private var gateTexts: [String: String] = [:]

    static let defaultGateValues: [String: Double] = [
        "min_oos_trades": 3, "min_oos_return_pct": 0, "min_oos_sharpe": 0,
        "max_oos_drawdown_pct": 15, "min_robust_positive_ratio": 0.4,
        "min_stress_return_pct": -2, "shadow_min_return_pct": -3,
    ]

    private static let gateFields: [(String, String)] = [
        ("min_oos_trades", "最少样本外平仓笔数"), ("min_oos_return_pct", "最低样本外收益%"),
        ("min_oos_sharpe", "最低样本外 Sharpe"), ("max_oos_drawdown_pct", "最大样本外回撤%"),
        ("min_robust_positive_ratio", "邻域正收益占比(0~1)"), ("min_stress_return_pct", "双倍成本后最低收益%"),
        ("shadow_min_return_pct", "留出影子窗最低收益%"),
    ]

    private var campaigns: [JSONValue] { overview?["campaigns"]?.arrayValue ?? [] }
    private var roles: [JSONValue] {
        detail?["roles"]?.arrayValue ?? overview?["roles"]?.arrayValue ?? []
    }
    private var hypotheses: [JSONValue] { detail?["hypotheses"]?.arrayValue ?? [] }
    private var memories: [JSONValue] { detail?["memories"]?.arrayValue ?? [] }
    private var selectedCampaign: JSONValue? { detail?["campaign"] }

    var body: some View {
        FWPage(
            title: "进化实验室",
            subtitle: "假设生成 → 红队审查 → 样本外与稳健性硬门控 → 模拟盘晋级 → 归因记忆回流",
            trailing: {
                HStack(spacing: 12) {
                    Button { Task { await loadOverview() } } label: {
                        HStack(spacing: 6) {
                            FWIcon("lucide-rotate-ccw", size: 14)
                            Text("刷新")
                        }
                    }
                    .buttonStyle(FWSecondaryButtonStyle())
                    .disabled(loadingOverview)
                    Button { Task { await openCreate() } } label: {
                        HStack(spacing: 6) {
                            FWIcon("lucide-plus", size: 14)
                            Text("新建进化")
                        }
                    }
                    .buttonStyle(FWPrimaryButtonStyle())
                }
            },
            bar: { EmptyView() },
            content: {
                if !errorText.isEmpty { ErrorBanner(text: errorText) { Task { await loadOverview() } } }
                if !notice.isEmpty {
                    Text(notice).font(.system(size: 12)).foregroundStyle(FWColors.muted)
                }
                kpiGrid
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 16) {
                        rolesPanel
                        campaignsPanel
                    }
                    .frame(width: 300, alignment: .topLeading)
                    VStack(alignment: .leading, spacing: 16) {
                        if showCreate { createPanel }
                        if detail != nil { detailContent }
                        else if !showCreate {
                            EvoPanel {
                                Text(campaigns.isEmpty ? "还没有进化计划。点击「新建进化」设定研究目标与股票池。" : "从左侧选择一个进化计划查看详情。")
                                    .font(.system(size: 13)).foregroundStyle(FWColors.muted)
                                    .padding(16)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        )
        .task { await loadOverview() }
        .task { await pollLoop() }
        .onChange(of: model.activeAccountID) { _, _ in
            Task { selectedID = nil; detail = nil; await loadOverview() }
        }
    }

    private var kpiGrid: some View {
        let counts = detail?["summary_counts"]
        let total = counts?["total"]?.intValue
        let passed = counts?["gate_passed"]?.intValue
        let deployed = counts?["deployed"]?.intValue
        let champ = hypotheses.first { $0["is_champion"]?.boolValue == true }
        let score = champ?["run"]?["gate"]?["score"]?.doubleValue
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 16), count: 4), spacing: 16) {
            EvoSummaryCard(icon: "lucide-git-branch", title: "假设总数",
                           value: total.map(String.init) ?? "—", note: "跨代累计候选")
            EvoSummaryCard(icon: "lucide-activity", title: "通过硬门控",
                           value: total != nil ? "\(passed ?? 0)/\(total ?? 0)" : "—", note: "代码门控判定，LLM 不投票")
            EvoSummaryCard(icon: "lucide-network", title: "冠军门控分",
                           value: score.map { String(format: "%g", $0) } ?? "—", note: "当前最优候选综合评分")
            EvoSummaryCard(icon: "lucide-layers", title: "模拟策略晋级",
                           value: deployed.map(String.init) ?? "—", note: "仅模拟账本，不接真实委托")
        }
    }

    private var rolesPanel: some View {
        let configured = roles.allSatisfy { $0["effective_mode"]?.stringValue == "react_ai" } && !roles.isEmpty
        return EvoPanel {
            HStack {
                Text("智能体角色").font(.system(size: 15, weight: .semibold)).foregroundStyle(FWColors.ink)
                Spacer()
                Text("全 AI · ReAct").font(.system(size: 12)).foregroundStyle(FWColors.quiet)
            }
            Text(configured
                 ? "5 个角色全部为 AI 驱动 ReAct · 模型已配置"
                 : "全部角色均为 AI 驱动 ReAct · 未配置模型前无法启动（不会冒充 AI）")
                .font(.system(size: 12)).foregroundStyle(configured ? FWColors.downText : FWColors.warningText)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(roles.indices, id: \.self) { index in
                    roleCard(roles[index])
                }
            }
        }
    }

    private func roleCard(_ role: JSONValue) -> some View {
        let id = role["id"]?.stringValue ?? ""
        let mode = role["effective_mode"]?.stringValue ?? ""
        let mm = evoModeMeta(mode)
        let effort = role["reasoning_effort"]?.stringValue ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(role["name"]?.stringValue ?? id).font(.system(size: 13, weight: .semibold)).foregroundStyle(FWColors.ink)
                Spacer(minLength: 0)
                EvoBadge(text: mm.label, tone: mm.tone)
            }
            Text(role["description"]?.stringValue ?? "")
                .font(.system(size: 12)).foregroundStyle(FWColors.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text("推理强度").font(.system(size: 12)).foregroundStyle(FWColors.muted)
                Spacer(minLength: 0)
                EvoRoleEffortPicker(effort: effort.isEmpty ? "high" : effort) { newEffort in
                    Task { await saveRole(id, effort: newEffort) }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous).stroke(FWColors.border, lineWidth: 1))
    }

    private var campaignsPanel: some View {
        return EvoPanel {
            HStack {
                Text("进化计划").font(.system(size: 15, weight: .semibold)).foregroundStyle(FWColors.ink)
                Spacer()
                Text("最近 30 个").font(.system(size: 12)).foregroundStyle(FWColors.quiet)
            }
            if campaigns.isEmpty {
                Text("还没有进化计划。").font(.system(size: 12)).foregroundStyle(FWColors.muted).padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(campaigns.indices, id: \.self) { index in
                        let item = campaigns[index]
                        let cid = item["id"]?.stringValue ?? ""
                        let st = item["status"]?.stringValue ?? ""
                        let meta = evoCampaignStatusMeta(st)
                        let done = item["completed_generations"]?.intValue ?? 0
                        let maxG = item["config"]?["max_generations"]?.intValue ?? 0
                        Button { Task { await selectCampaign(cid) } } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .top, spacing: 8) {
                                    Text(item["goal"]?.stringValue ?? "").font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(FWColors.ink).multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                    EvoBadge(text: meta.label, tone: meta.tone)
                                }
                                Text("第 \(done)/\(maxG) 代 · \(item["start"]?.stringValue ?? "") → \(item["end"]?.stringValue ?? "")")
                                    .font(.system(size: 11)).foregroundStyle(FWColors.quiet)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selectedID == cid ? FWColors.accentDim : Color.clear,
                                        in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
                                .stroke(selectedID == cid ? FWColors.accent : FWColors.border, lineWidth: 1))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var createPanel: some View {
        return EvoPanel {
            HStack {
                Text("新建自进化计划").font(.system(size: 15, weight: .semibold)).foregroundStyle(FWColors.ink)
                Spacer()
                Button("收起") { showCreate = false }.buttonStyle(.plain)
                    .font(.system(size: 12)).foregroundStyle(FWColors.accentText)
            }
            formField("研究目标") { TextField("研究目标", text: $goalText).textFieldStyle(.roundedBorder) }
            formField("股票名称（可多选，胶囊展示）") {
                VStack(alignment: .leading, spacing: 8) {
                    StockCapsulePicker(items: $selectedStocks, client: model.api, account: model.activeAccountID, placeholder: "输入股票名称搜索或回车添加")
                    HStack {
                        Button("使用当前自选 A 股") { useWatchlistSymbols() }
                            .buttonStyle(FWSecondaryButtonStyle())
                        Spacer()
                    }
                }
            }
            HStack(spacing: 12) {
                formField("开始日期（可留空）") { TextField("YYYY-MM-DD", text: $startText).textFieldStyle(.roundedBorder) }
                formField("结束日期（可留空）") { TextField("YYYY-MM-DD", text: $endText).textFieldStyle(.roundedBorder) }
            }
            HStack(spacing: 12) {
                formField("进化代数（1~10）") { TextField("3", text: $maxGenText).textFieldStyle(.roundedBorder) }
                formField("每代候选数（1~4）") { TextField("2", text: $perGenText).textFieldStyle(.roundedBorder) }
            }
            Toggle("自动将冠军晋级到模拟盘（默认关闭，需人工确认）", isOn: $autoDeploy)
                .font(.system(size: 12)).foregroundStyle(FWColors.ink)
            DisclosureGroup("硬门控阈值（代码判定，未达标不晋级）", isExpanded: $showGate) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(Self.gateFields, id: \.0) { key, label in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(label).font(.system(size: 11)).foregroundStyle(FWColors.muted)
                            TextField(label, text: gateBinding(key)).textFieldStyle(.roundedBorder).font(.system(size: 12))
                        }
                    }
                }
                .padding(.top, 8)
            }
            .font(.system(size: 12)).foregroundStyle(FWColors.ink)

            HStack {
                Button(busy ? "创建中…" : "创建并开始进化") { Task { await submitCampaign() } }
                    .buttonStyle(FWPrimaryButtonStyle()).disabled(busy)
                Spacer()
            }
        }
    }

    private func formField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12)).foregroundStyle(FWColors.muted)
            content()
        }
    }

    private func gateBinding(_ key: String) -> Binding<String> {
        Binding(get: {
            if let text = gateTexts[key] { return text }
            let value = gateDefaults[key] ?? Self.defaultGateValues[key] ?? 0
            return String(format: "%g", value)
        }, set: { gateTexts[key] = $0 })
    }

    private var detailContent: some View {
        let campaign = selectedCampaign
        let status = campaign?["status"]?.stringValue ?? ""
        let meta = evoCampaignStatusMeta(status)
        let done = campaign?["completed_generations"]?.intValue ?? 0
        let maxG = campaign?["config"]?["max_generations"]?.intValue ?? 1
        let counts = detail?["summary_counts"]
        return Group {
            EvoPanel {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(campaign?["goal"]?.stringValue ?? "").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(FWColors.ink).fixedSize(horizontal: false, vertical: true)
                        Text("区间 \(campaign?["start"]?.stringValue ?? "") → \(campaign?["end"]?.stringValue ?? "") · 已完成 \(done)/\(maxG) 代 · \(evoStageLabel(campaign?["stage"]?.stringValue ?? ""))")
                            .font(.system(size: 12)).foregroundStyle(FWColors.muted)
                        Text("股票池（胶囊）").font(.system(size: 11)).foregroundStyle(FWColors.muted)
                        FWFlowLayout(spacing: 6) {
                            ForEach(evoUniverseCapsules(campaign: campaign), id: \.symbol) { item in
                                Text(item.label).font(.system(size: 11, weight: .medium)).foregroundStyle(FWColors.ink)
                                    .padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(FWColors.accentDim, in: Capsule())
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        EvoBadge(text: meta.label, tone: meta.tone)
                        EvoBadge(text: campaign?["config"]?["auto_deploy"]?.boolValue == true ? "自动晋级模拟" : "人工确认晋级",
                                 tone: campaign?["config"]?["auto_deploy"]?.boolValue == true ? "accent" : "muted")
                    }
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3).fill(FWColors.inset)
                        RoundedRectangle(cornerRadius: 3).fill(FWColors.accent)
                            .frame(width: geo.size.width * evoCampaignRatio(done: done, max: maxG))
                    }
                }
                .frame(height: 6)
                HStack(spacing: 8) {
                    let running = status == "running" || status == "pause_requested"
                    Button(running ? "进化运行中" : "启动进化") { Task { await startSelected() } }
                        .buttonStyle(FWPrimaryButtonStyle()).disabled(running || status == "completed")
                    Button("暂停") { Task { await pauseSelected() } }
                        .buttonStyle(FWSecondaryButtonStyle()).disabled(!running)
                    Button("同步模拟盘复盘") { Task { await syncPaper() } }
                        .buttonStyle(FWSecondaryButtonStyle())
                        .disabled((counts?["deployed"]?.intValue ?? 0) == 0)
                    Spacer()
                    Button("删除计划") { confirmDelete = true }
                        .buttonStyle(FWSecondaryButtonStyle())
                        .confirmationDialog("删除该进化实验记录？", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("删除实验记录", role: .destructive) { Task { await deleteSelected() } }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("仅删除假设与回测台账，已发布的策略版本与已部署的模拟策略会保留。")
                        }
                }
                if let summary = campaign?["summary"]?.stringValue, !summary.isEmpty {
                    Text(summary).font(.system(size: 12)).foregroundStyle(FWColors.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !cioTraces.isEmpty {
                EvoPanel {
                    HStack {
                        Text("CIO ReAct 决策").font(.system(size: 15, weight: .semibold)).foregroundStyle(FWColors.ink)
                        Spacer()
                        Text("AI 方向与风险取向").font(.system(size: 12)).foregroundStyle(FWColors.quiet)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(cioTraces.indices, id: \.self) { i in
                            let t = cioTraces[i]
                            if let brief = t["final"]?["focus_brief"]?.stringValue, !brief.isEmpty {
                                Text("G\(t["generation"]?.intValue ?? 1) 方向：\(brief)")
                                    .font(.system(size: 12)).foregroundStyle(FWColors.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            traceRowView(t)
                        }
                    }
                }
            }

            lineagePanel

            EvoPanel {
                HStack {
                    Text("归因复盘与经验记忆").font(.system(size: 15, weight: .semibold)).foregroundStyle(FWColors.ink)
                    Spacer()
                    Text("回流至下一轮 Alpha · 30 天过期").font(.system(size: 12)).foregroundStyle(FWColors.quiet)
                }
                if memories.isEmpty {
                    Text("验证完成后，这里会沉淀成功与失败的经验卡。").font(.system(size: 12)).foregroundStyle(FWColors.muted)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(Array(memories.prefix(8).enumerated()), id: \.offset) { _, m in
                            memoryCard(m)
                        }
                    }
                }
            }
        }
    }

    private var lineagePanel: some View {
        return EvoPanel {
            HStack {
                Text("假设血统树").font(.system(size: 15, weight: .semibold)).foregroundStyle(FWColors.ink)
                Spacer()
                let counts = detail?["summary_counts"]
                Text("红队否决 \(counts?["critic_rejected"]?.intValue ?? 0) · 异常 \(counts?["failed"]?.intValue ?? 0)")
                    .font(.system(size: 12)).foregroundStyle(FWColors.quiet)
            }
            if hypotheses.isEmpty {
                Text("暂无假设，点击「启动进化」生成第一代。").font(.system(size: 12)).foregroundStyle(FWColors.muted)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: true) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(generations, id: \.generation) { group in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("第 \(group.generation) 代").font(.system(size: 12, weight: .semibold)).foregroundStyle(FWColors.muted)
                                    ForEach(group.items.indices, id: \.self) { index in
                                        let hyp = group.items[index]
                                        hypothesisCard(hyp, proxy: proxy)
                                            .id(hyp["id"]?.stringValue ?? "")
                                    }
                                }
                                .padding(10)
                                .frame(width: 250, alignment: .topLeading)
                                .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
                                    .stroke(FWColors.border, lineWidth: 1))
                            }
                        }
                        .padding(.bottom, 4)
                    }
                }
            }
        }
    }

    private var generations: [(generation: Int, items: [JSONValue])] {
        let grouped = Dictionary(grouping: hypotheses) { $0["generation"]?.intValue ?? 1 }
        return grouped.keys.sorted().map { gen in
            let items = (grouped[gen] ?? []).sorted { ($0["seq"]?.intValue ?? 0) < ($1["seq"]?.intValue ?? 0) }
            return (generation: gen, items: items)
        }
    }

    private func hypothesisCard(_ hyp: JSONValue, proxy: ScrollViewProxy) -> some View {
        let hid = hyp["id"]?.stringValue ?? ""
        let status = hyp["status"]?.stringValue ?? ""
        let psID = hyp["paper_strategy_id"]?.stringValue
        let st = evoHypothesisStatusMeta(status: status, paperStrategyID: psID)
        let gen = hyp["generation"]?.intValue ?? 1
        let seq = hyp["seq"]?.intValue ?? 1
        let isChamp = hyp["is_champion"]?.boolValue ?? false
        let parentID = hyp["parent_id"]?.stringValue
        let parent = parentID.flatMap { pid in hypotheses.first { $0["id"]?.stringValue == pid } }
        let run = hyp["run"]
        let oosStats = run?["metrics"]?["oos"]?["stats"]
        let shadowStats = run?["metrics"]?["shadow"]?["stats"]
        let sellCount = oosStats?["sells"]?.intValue.map(String.init) ?? "—"

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text("G\(gen) · #\(seq)").font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(FWColors.ink)
                Spacer(minLength: 0)
                EvoBadge(text: st.label, tone: st.tone)
            }
            if isChamp { EvoBadge(text: "当前冠军", tone: "accent") }
            if let parent, let parentGen = parent["generation"]?.intValue, let parentSeq = parent["seq"]?.intValue {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(parent["id"]?.stringValue ?? "", anchor: .leading) }
                } label: {
                    Text("父代 G\(parentGen) · #\(parentSeq) · \(generatorLabel(hyp))")
                        .font(.system(size: 11)).foregroundStyle(FWColors.accentText)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Text("根假设 · \(generatorLabel(hyp))").font(.system(size: 11)).foregroundStyle(FWColors.quiet)
            }
            Text(hyp["thesis"]?.stringValue ?? "").font(.system(size: 12)).foregroundStyle(FWColors.ink)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 4)], alignment: .leading, spacing: 4) {
                ForEach(evoSpecChips(hyp["spec"]), id: \.self) { chip in
                    Text(chip).font(.system(size: 11)).monospacedDigit().foregroundStyle(FWColors.muted)
                        .lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
                }
            }
            if let critic = hyp["critic"], critic["verdict"]?.stringValue == "reject" {
                Text("红队否决：" + (critic["veto_reasons"]?.arrayValue?.compactMap { $0.stringValue }.joined(separator: "；") ?? ""))
                    .font(.system(size: 11)).foregroundStyle(FWColors.warningText).fixedSize(horizontal: false, vertical: true)
            }
            if let stats = oosStats {
                Text("样本外 \(evoFormatPct(stats["return_pct"]?.doubleValue)) · 回撤 \(evoFormatPct(stats["drawdown_pct"]?.doubleValue)) · 平仓 \(sellCount) 笔 · 留出 \(evoFormatPct(shadowStats?["return_pct"]?.doubleValue))")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(FWColors.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let run {
                Text(evoGateSummary(run))
                    .font(.system(size: 11)).foregroundStyle(run["status"]?.stringValue == "error" ? FWColors.upText : FWColors.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let hTraces = allTraces.filter { $0["hypothesis_id"]?.stringValue == hid }
            if !hTraces.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("ReAct 轨迹").font(.system(size: 11, weight: .medium)).foregroundStyle(FWColors.quiet)
                    ForEach(hTraces.indices, id: \.self) { idx in traceRowView(hTraces[idx]) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                if hyp["backtest_run_id"]?.stringValue != nil {
                    Button("查看回测") { model.selected = .portfolio }
                        .buttonStyle(FWSecondaryButtonStyle())
                }
                if status == "gate_passed" && psID == nil {
                    Button("确认晋级模拟盘") { Task { await promote(hypID: hid) } }
                        .buttonStyle(FWPrimaryButtonStyle()).disabled(busy)
                }
                if psID != nil {
                    Button("去模拟盘查看") { model.selected = .paper }
                        .buttonStyle(FWSecondaryButtonStyle())
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
            .stroke(isChamp ? FWColors.accent : FWColors.border, lineWidth: 1))
    }

    private var allTraces: [JSONValue] { detail?["traces"]?.arrayValue ?? [] }
    private var cioTraces: [JSONValue] { allTraces.filter { $0["role"]?.stringValue == "cio" } }

    private func traceRowView(_ t: JSONValue) -> some View {
        let tid = t["id"]?.stringValue ?? ""
        let isOpen = openTraceIDs.contains(tid)
        let isError = t["status"]?.stringValue == "error"
        let role = t["role"]?.stringValue ?? ""
        let steps = t["steps"]?.intValue ?? 0
        let tools = t["tool_calls"]?.intValue ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if isOpen { openTraceIDs.remove(tid) }
                else {
                    openTraceIDs.insert(tid)
                    if fullTraces[tid] == nil { Task { await loadFullTrace(tid) } }
                }
            } label: {
                HStack(spacing: 6) {
                    FWIcon(isOpen ? "lucide-chevron-down" : "lucide-chevron-right", size: 11)
                        .foregroundStyle(FWColors.muted).frame(width: 12, height: 12)
                    Text("\(evoRoleTraceLabel(role)) · \(steps) 步 / \(tools) 次工具")
                        .font(.system(size: 11)).foregroundStyle(FWColors.accentText).lineLimit(1)
                    Spacer(minLength: 0)
                    EvoBadge(text: isError ? "异常" : "完成", tone: isError ? "up" : "down")
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                VStack(alignment: .leading, spacing: 6) {
                    if let full = fullTraces[tid] {
                        if let err = full["error"]?.stringValue, !err.isEmpty {
                            Text(err).font(.system(size: 11)).foregroundStyle(FWColors.upText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(Array((full["trace"]?.arrayValue ?? []).enumerated()), id: \.offset) { _, step in
                            traceStepView(step)
                        }
                    } else {
                        Text("加载轨迹中…").font(.system(size: 11)).foregroundStyle(FWColors.quiet)
                    }
                }
                .padding(6)
                .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control))
            }
        }
    }

    private func traceStepView(_ step: JSONValue) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            let kind = step["kind"]?.stringValue ?? ""
            let action = step["action"]?.stringValue ?? ""
            Text("步骤 \(step["step"]?.intValue ?? 0) · \(evoTraceKindLabel(kind))\(action.isEmpty ? "" : " " + action)")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(FWColors.ink)
            if let thought = step["thought"]?.stringValue, !thought.isEmpty {
                Text("思考：" + thought).font(.system(size: 11)).foregroundStyle(FWColors.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let obs = step["observation_preview"]?.stringValue, !obs.isEmpty {
                Text("观察：" + String(obs.prefix(360))).font(.system(size: 10)).foregroundStyle(FWColors.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let err = step["error"]?.stringValue, !err.isEmpty {
                Text("错误：" + err).font(.system(size: 11)).foregroundStyle(FWColors.upText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.control))
    }

    private func loadFullTrace(_ tid: String) async {
        guard let selectedID, !tid.isEmpty else { return }
        do {
            let value = try await model.api.request("/api/evolution/campaigns/\(selectedID)/traces/\(tid)",
                                                    account: model.activeAccountID, timeout: 20)
            fullTraces[tid] = value
        } catch {
            errorText = (error as? APIError)?.message ?? error.fireWatchMessage
        }
    }

    private func generatorLabel(_ hyp: JSONValue) -> String {
        if hyp["generator"]?.stringValue == "react_ai" { return "AI · ReAct" }
        if hyp["generator"]?.stringValue == "model" { return "模型生成" }
        return "历史代码记录"
    }

    private func memoryCard(_ m: JSONValue) -> some View {
        let outcome = m["outcome"]?.stringValue ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(evoFailureModeLabel(m["failure_mode"]?.stringValue ?? ""))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(FWColors.ink)
                Spacer(minLength: 0)
                EvoBadge(text: outcome == "success" ? "成功记忆" : "避坑记忆", tone: outcome == "success" ? "down" : "warning")
            }
            Text(m["summary"]?.stringValue ?? "").font(.system(size: 12)).foregroundStyle(FWColors.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let note = m["note"]?.stringValue, !note.isEmpty {
                Text("分析师补充：" + note).font(.system(size: 12)).foregroundStyle(FWColors.accentText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let confidence = Int(((m["confidence"]?.doubleValue ?? 0) * 100).rounded())
            Text("置信度 \(confidence)% · 样本 \(m["sample_count"]?.intValue ?? 1)")
                .font(.system(size: 11)).foregroundStyle(FWColors.quiet)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(FWColors.inset, in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous).stroke(FWColors.border, lineWidth: 1))
    }

    // MARK: - Actions

    private func openCreate() async {
        showCreate = true
        if overview == nil { await loadOverview() }
        if gateTexts.isEmpty {
            for (key, value) in gateDefaults { gateTexts[key] = String(format: "%g", value) }
        }
    }

    private func useWatchlistSymbols() {
        let items = model.account.stocks
            .filter { $0.symbol.hasPrefix("sh") || $0.symbol.hasPrefix("sz") || $0.symbol.hasPrefix("bj") }
            .map { StockCapsuleItem(symbol: $0.symbol, name: $0.name.isEmpty ? $0.symbol : $0.name) }
        if items.isEmpty {
            notice = "当前账户自选没有可用的 A 股标的，请手动搜索名称。"
        } else {
            selectedStocks = mergeCapsuleItems(existing: selectedStocks, incoming: items)
        }
    }

    private func loadOverview() async {
        guard !loadingOverview else { return }
        loadingOverview = true
        errorText = ""
        do {
            let value = try await model.api.request("/api/evolution/overview", account: model.activeAccountID, timeout: 30)
            overview = value
            if let gateObj = value["defaults"]?["gate"]?.objectValue, gateTexts.isEmpty {
                for (key, val) in gateObj { gateDefaults[key] = val.doubleValue }
            }
            let list = value["campaigns"]?.arrayValue ?? []
            if selectedID == nil || !list.contains(where: { $0["id"]?.stringValue == selectedID }) {
                selectedID = list.first?["id"]?.stringValue
            }
            if let selectedID {
                detail = try await model.api.request("/api/evolution/campaigns/\(selectedID)", account: model.activeAccountID, timeout: 30)
            } else {
                detail = nil
            }
        } catch {
            errorText = (error as? APIError)?.message ?? error.fireWatchMessage
        }
        loadingOverview = false
    }

    private func loadDetailQuiet() async {
        guard let selectedID else { return }
        if let value = try? await model.api.request("/api/evolution/campaigns/\(selectedID)", account: model.activeAccountID, timeout: 20) {
            detail = value
        }
    }

    private func selectCampaign(_ cid: String) async {
        selectedID = cid
        detail = nil
        await loadDetailQuiet()
    }

    private func saveRole(_ role: String, effort: String) async {
        errorText = ""
        do {
            let body: JSONValue = .object(["use_model": .boolean(true), "reasoning_effort": .text(effort)])
            _ = try await model.api.request("/api/evolution/roles/\(role)", method: "PUT", body: body,
                                            account: model.activeAccountID, timeout: 30)
            await loadOverview()
            notice = "角色推理强度已保存。"
        } catch { errorText = (error as? APIError)?.message ?? error.fireWatchMessage }
    }

    private func submitCampaign() async {
        guard !busy else { return }
        busy = true
        errorText = ""
        defer { busy = false }
        do {
            let parts = selectedStocks.map(\.symbol)
            guard !parts.isEmpty else { throw APIError.http(status: 422, detail: "请至少添加一个股票名称胶囊，或点击「使用当前自选」。") }
            guard let maxG = Int(maxGenText), let perG = Int(perGenText) else {
                throw APIError.http(status: 422, detail: "代数与候选数须为整数。")
            }
            var gateObj: [String: JSONValue] = [:]
            for (key, _) in Self.gateFields {
                let text = gateBinding(key).wrappedValue
                guard let num = Double(text) else {
                    throw APIError.http(status: 422, detail: "门控参数 \(key) 须为数字。")
                }
                gateObj[key] = .number(key == "min_oos_trades" ? Double(Int(num)) : num)
            }
            let config: JSONValue = .object([
                "max_generations": .number(Double(maxG)), "per_generation": .number(Double(perG)),
                "training_sessions": .number(50), "shadow_sessions": .number(15),
                "auto_deploy": .boolean(autoDeploy), "gate": .object(gateObj),
            ])
            var payload: [String: JSONValue] = [
                "goal": .text(goalText), "symbols": .array(parts.map { .text($0) }),
                "config": config, "auto_start": .boolean(true),
            ]
            if !startText.isEmpty && !endText.isEmpty {
                payload["start"] = .text(startText)
                payload["end"] = .text(endText)
            }
            let value = try await model.api.request("/api/evolution/campaigns", method: "POST", body: .object(payload),
                                                    account: model.activeAccountID, timeout: 60)
            detail = value
            selectedID = value["campaign"]?["id"]?.stringValue
            showCreate = false
            notice = "进化计划已创建并开始运行。"
            await loadOverview()
        } catch { errorText = (error as? APIError)?.message ?? error.fireWatchMessage }
    }

    private func startSelected() async {
        guard let selectedID else { return }
        errorText = ""
        do {
            _ = try await model.api.request("/api/evolution/campaigns/\(selectedID)/start", method: "POST",
                                            body: .object(["wait": .boolean(false)]), account: model.activeAccountID, timeout: 30)
            notice = "已启动进化，可随时暂停。"
            await loadDetailQuiet()
        } catch { errorText = (error as? APIError)?.message ?? error.fireWatchMessage }
    }

    private func pauseSelected() async {
        guard let selectedID else { return }
        do {
            _ = try await model.api.request("/api/evolution/campaigns/\(selectedID)/pause", method: "POST",
                                            body: .object([:]), account: model.activeAccountID, timeout: 30)
            notice = "已请求在当前候选完成后暂停。"
            await loadDetailQuiet()
        } catch { errorText = (error as? APIError)?.message ?? error.fireWatchMessage }
    }

    private func promote(hypID: String) async {
        guard let selectedID, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let value = try await model.api.request("/api/evolution/campaigns/\(selectedID)/promote", method: "POST",
                                                    body: .object(["hypothesis_id": .text(hypID)]),
                                                    account: model.activeAccountID, timeout: 60)
            notice = "候选策略已发布版本并部署到模拟策略列表（模拟盘交易）。"
            if let d = value["detail"] { detail = d }
            await loadOverview()
        } catch { errorText = (error as? APIError)?.message ?? error.fireWatchMessage }
    }

    private func deleteSelected() async {
        guard let selectedID else { return }
        do {
            _ = try await model.api.request("/api/evolution/campaigns/\(selectedID)", method: "DELETE",
                                            account: model.activeAccountID, timeout: 30)
            self.selectedID = nil
            detail = nil
            notice = "进化实验记录已删除（已发布的策略版本与已部署的模拟策略保留）。"
            await loadOverview()
        } catch { errorText = (error as? APIError)?.message ?? error.fireWatchMessage }
    }

    private func syncPaper() async {
        guard let selectedID else { return }
        do {
            let value = try await model.api.request("/api/evolution/campaigns/\(selectedID)/sync-paper", method: "POST",
                                                    body: .object([:]), account: model.activeAccountID, timeout: 60)
            notice = "已同步模拟盘前向复盘，新增 \(value["memories_added"]?.intValue ?? 0) 条经验记忆卡。"
            if let d = value["detail"] { detail = d }
        } catch { errorText = (error as? APIError)?.message ?? error.fireWatchMessage }
    }

    private func pollLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            if Task.isCancelled { return }
            let status = detail?["campaign"]?["status"]?.stringValue ?? ""
            if status == "running" || status == "pause_requested" {
                await loadDetailQuiet()
                if let listValue = try? await model.api.request("/api/evolution/overview", account: model.activeAccountID, timeout: 15) {
                    let updatedList = listValue["campaigns"]?.arrayValue ?? []
                    overview = .object(["campaigns": .array(updatedList), "roles": overview?["roles"] ?? .array([])])
                }
            }
        }
    }
}

private struct EvoPanel<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous).stroke(FWColors.border, lineWidth: 1))
    }
}

private struct EvoSummaryCard: View {
    let icon: String
    let title: String
    let value: String
    let note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12)).foregroundStyle(FWColors.muted)
                Spacer(minLength: 0)
                FWIcon(icon, size: 16).foregroundStyle(FWColors.accent)
            }
            .frame(height: 16)
            Text(value).font(.system(size: 24, weight: .semibold)).monospacedDigit().foregroundStyle(FWColors.ink).lineLimit(1)
            Text(note).font(.system(size: 12)).foregroundStyle(FWColors.quiet).lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous).stroke(FWColors.border, lineWidth: 1))
    }
}

private struct EvoBadge: View {
    let text: String
    var tone: String = "muted"

    private var color: Color {
        switch tone {
        case "accent": FWColors.accent
        case "down": FWColors.down
        case "warning": FWColors.warning
        case "up": FWColors.up
        default: FWColors.muted
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: FWRadius.pill, style: .continuous))
        .foregroundStyle(color)
    }
}


private struct EvoRoleEffortPicker: View {
    @State private var selection: String
    let onChange: (String) -> Void

    init(effort: String, onChange: @escaping (String) -> Void) {
        _selection = State(initialValue: effort)
        self.onChange = onChange
    }

    var body: some View {
        FWDropdown(
            selection: $selection,
            options: [
                FWDropdownOption(value: "", label: "默认强度"),
                FWDropdownOption(value: "low", label: "low"),
                FWDropdownOption(value: "medium", label: "medium"),
                FWDropdownOption(value: "high", label: "high"),
            ],
            minWidth: 88,
            compact: false,
            fieldStyle: true,
            boxHeight: 28
        )
        .onChange(of: selection) { _, value in onChange(value) }
    }
}
