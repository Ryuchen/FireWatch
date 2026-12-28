import SwiftUI

struct DecisionChallenge: Sendable {
    enum Objective: String, CaseIterable, Sendable {
        case counter = "寻找反证", gaps = "核对资料缺口", draft = "拟修订草稿"
    }
    let account: String
    let ref: DecisionRef
    let route: JSONValue
    let selected: Set<UUID>
    let objective: Objective

    static func eligible(_ item: DecisionEvidence) -> Bool {
        !item.localOnly && item.source != .lesson && item.source != .mind
    }

    func frame(plan: DecisionPlan, agent: JSONValue) throws -> JSONValue {
        let items = plan.evidence.filter { selected.contains($0.id) }
        guard items.count == selected.count, items.allSatisfy(Self.eligible),
              agent["revision"] == route["agent_revision"] else { throw NativeDecision.invalid }
        let question = "\(objective.rawValue)。只复核本次列出的假设与材料，按材料序号引用。无依据处请明确标记待核实。"
        let request = try NativeResearch(question, selected: [plan.symbol]) { _ in throw NativeDecision.invalid }
        var rows: [NativeResearch.Row] = [["symbol": .text(plan.symbol), "hypothesis": .text(plan.thesis)]]
        for (i, item) in items.enumerated() {
            rows.append(["index": .number(Double(i + 1)), "kind": .text(item.kind.rawValue),
                         "text": .text(item.text), "known": item.known.map(JSONValue.text) ?? .null])
        }
        let frame = try request.frame(rows: rows, history: [], references: [], agent: agent)
        guard (frame["content"]?.stringValue?.utf8.count ?? 0) <= 48_000 else {
            throw APIError.http(status: 422, detail: "本轮材料过长，请减少勾选。")
        }
        return frame
    }

    func records(_ plan: DecisionPlan) -> [JSONValue] {
        let items = plan.evidence.filter { selected.contains($0.id) }
        return items.enumerated().map { i, item in
            .object(["channel": .text("决策 \(ref.title)"), "provider": .text("本机"),
                     "title": .text("材料 \(i + 1) · \(item.text.prefix(200))"),
                     "date": item.known.map(JSONValue.text) ?? .null, "status": .text("available")])
        }
    }
}

struct DecisionChallengeSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: DecisionStore
    @Environment(\.dismiss) private var dismiss
    let ref: DecisionRef
    let plan: DecisionPlan
    @State private var objective = DecisionChallenge.Objective.counter
    @State private var selected = Set<UUID>()
    @State private var route: JSONValue?
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: "助手复核 · \(plan.symbol) \(ref.title)", subtitle: "会发送标的、下方假设和勾选材料的类型、内容、已知时间。")
            decisionChoice("复核目的", $objective)
            ScrollView {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    Text(plan.thesis).fwText(.cardTitle)
                    ForEach(plan.evidence) { item in
                        let allowed = DecisionChallenge.eligible(item)
                        Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: { on in
                            if on { selected.insert(item.id) } else { selected.remove(item.id) }
                        })) {
                            VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                Text("\(item.kind.rawValue) · \(item.known ?? "时间未知")\(allowed ? "" : " · 仅本机")")
                                    .fwText(.detail).foregroundStyle(FWColors.muted)
                                Text(item.text).fixedSize(horizontal: false, vertical: true)
                            }
                        }.disabled(!allowed)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 268)
            Text("不带入其他会话或账户数据。回答仅作推断，引用、修订和发布都需要你确认。").fwText(.detail)
            if let error {
                ErrorBanner(text: error)
            } else if !loading && route == nil {
                Text("未配置模型。仍可在本机查阅复盘、补充反证或修改草稿。")
            }
            HStack {
                if let route {
                    Text("\(route["provider"]?.stringValue ?? "") · \(route["model"]?.stringValue ?? "")").lineLimit(2)
                        .help(URL(string: route["base_url"]?.stringValue ?? "")?.host ?? "")
                }
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(.fwSecondary)
                Button(model.researchBusy ? "助手忙碌中" : "发送复核") { send() }
                    .buttonStyle(.fwPrimary).disabled(route == nil || model.researchBusy)
            }
        }.fwText(.body).fwDialog(width: 536)
        .task {
            defer { loading = false }
            do { route = try await model.api.reviewRoute() }
            catch { self.error = error.fireWatchMessage }
        }
    }

    private func send() {
        guard let route, !model.researchBusy else { return }
        let challenge = DecisionChallenge(account: store.account, ref: ref, route: route,
                                          selected: selected, objective: objective)
        let session = store.session
        let name = route["model"]?.stringValue ?? ""
        var prompt = ChatMessage(role: .user, text: "\(plan.symbol) \(ref.title) · \(objective.rawValue) · \(selected.count) 条材料 · \(name)")
        prompt.localOnly = true
        prompt.decision = ref
        model.messages.append(prompt)
        dismiss()
        model.assistantOpen = true
        Task {
            guard store.session == session, model.messages.last?.id == prompt.id else { return }
            await model.askResearch(symbols: [plan.symbol], challenge: challenge)
        }
    }
}
