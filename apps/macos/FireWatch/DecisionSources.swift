import SwiftUI

extension DecisionEvidence {
    static func market(_ quote: Quote?) -> Self? {
        guard let q = quote else { return nil }
        let zone = NativePaper.zones[q.currency] ?? "时区未知"
        let price = q.price.map { String($0) } ?? "—"
        let now = Date()
        let stamp = try? ResearchDataset.time(.text(q.asOf))
        let valid = !q.stale && !q.source.isEmpty && stamp.map { $0 <= now } == true &&
            q.price.map { $0.isFinite && $0 > 0 } == true && (try? MarketSymbol.tradingCurrency(q.symbol)) == q.currency
        let day = stamp.map { DecisionPlan(symbol:q.symbol).day($0) } ?? "—"
        let recent = stamp.map { now.timeIntervalSince($0) <= 60 } == true
        let state = q.stale ? "已过期" : !valid ? "需核验行情来源、币种和时点" : recent ? "行情快照" : "历史快照"
        let security = q.name == q.symbol ? q.symbol : "\(q.name) \(q.symbol)"
        let text = "\(security) · \(price) \(q.currency) · \(Money.percent(q.changePct)) · \(state)"
        return Self(kind: valid ? .fact : .gap, text: text,
                    source: .quote, key: q.symbol, origin: "\(q.source) · 不复权 · \(zone) · 交易日 \(day)",
                    occurred: q.asOf.isEmpty ? nil : q.asOf, known: now.ISO8601Format())
    }

    static func chart(_ input: JSONValue, symbol: String, period: String) -> Self? {
        guard input["symbol"] == .text(symbol), input["period"] == .text(period),
              let basis = input["adjustment"]?.stringValue, let row = input["rows"]?.arrayValue?.last,
              let bar = Bar(value:row), let currency = try? MarketSymbol.tradingCurrency(symbol) else { return nil }
        let basisCurrency = input["currency"] ?? (NativeFeed.domestic(symbol) ? .text("CNY") : .null)
        let current = input["stale"] == .bool(false) && basisCurrency == .text(currency) && input["source"]?.stringValue != nil
        let volume = row["volume"]?.doubleValue.map { String($0) } ?? "—"
        let label = ["raw":"不复权","qfq":"前复权"][basis] ?? basis
        let zone = NativePaper.zones[currency] ?? "时区未知"
        return Self(kind: current ? .fact : .gap,
                    text: "\(symbol) · \(period) · \(bar.time) · 收盘字段 \(bar.close) \(currency) · 成交量 \(volume)" + (current ? "" : " · 需核验时效和币种"),
                    source: .chart, key: "\(symbol)/\(period)/\(basis)",
                    origin: "\(input["source"]?.stringValue ?? "来源未知") · \(label) · \(zone)",
                    occurred: bar.time, known: Date().ISO8601Format())
    }
}

extension BriefConditionDTO {
    func evidence(report: Int) -> DecisionEvidence {
        let test = code == "volume" ? "≥" : code == "lower" ? "<" : ">"
        let thresholdText = threshold?.double.map { String($0) } ?? "—"
        let actualText = actual?.double.map { String($0) } ?? "—"
        let result = ["triggered":"已触发","follow":"未触发","unverified":"无法核验"][status ?? ""] ?? "待复核"
        let value = "\(metric) \(test) \(thresholdText) · 基准日 \(basisDay ?? "—") · 观察值 \(actualText) · \(result)"
        return DecisionEvidence(kind: .gap, text: value, source: .brief, key: "\(report)/\(code)",
                                origin: "简报 #\(report) · 不复权日线", occurred: basisDay)
    }
}

struct DecisionCapture: View {
    let symbol: String
    let origin: String
    let item: DecisionEvidence?
    var title = "记录机会"
    private struct Capture: Identifiable {
        let id = UUID()
        let symbol, origin: String
        let item: DecisionEvidence?
    }
    @State private var captured: Capture?

    var body: some View {
        Button(title) { captured = Capture(symbol:symbol,origin:origin,item:item) }.buttonStyle(.fwSecondary)
            .sheet(item: $captured) { input in
                CaptureSheet(symbol: input.symbol, origin: input.origin, item: input.item)
            }
    }
}

private struct CaptureSheet: View {
    @EnvironmentObject private var store: DecisionStore
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var symbol: String
    let origin: String
    let item: DecisionEvidence?
    @State private var reason = ""
    @State private var target = ""
    @State private var busy = false
    @State private var error: String?

    private var matches: [DecisionFile] {
        store.files.filter { $0.archived == nil && $0.symbol == (try? MarketSymbol.normalize(symbol)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: "存入决策草稿", subtitle: "\(origin) · \(model.account.name)")
            if let item {
                Text("\(item.source.rawValue) · \(item.kind.rawValue)").fwText(.label).foregroundStyle(FWColors.muted)
                if item.source == .quote || item.source == .chart {
                    Text("\(item.origin) · \(item.occurred ?? "时点待核实")").fwText(.detail).foregroundStyle(FWColors.quiet)
                }
                ScrollView { Text(item.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 112)
            }
            decisionField("证券代码", $symbol, "例如 sh600017")
                .disabled(item?.source == .quote || item?.source == .chart || item?.source == .brief)
            if item?.source == .lesson {
                Text("引用后建立新档案，原决定和复盘保持不变。").fwText(.detail)
            } else {
                FWField("目标档案") {
                    FWDropdown(selection: $target, options: [.init(value: "", label: "建立新档案")] + matches.map { file in
                        let title = (file.draft ?? file.current?.document)?.thesis ?? ""
                        return .init(value: file.id, label: "\(file.id.prefix(6)) · \(title.isEmpty ? file.symbol : title)")
                    }, fillWidth: true)
                }
            }
            decisionField(target.isEmpty ? "发现原因" : "补充说明", $reason, "保留原有依据和已发布版本")
            if let issue = error ?? store.error { ErrorBanner(text: issue) }
            HStack {
                Button("取消") { dismiss() }.buttonStyle(.fwSecondary)
                Spacer()
                Button("保存并留在此页") { save(open: false) }.buttonStyle(.fwSecondary)
                Button("保存并查看") { save(open: true) }.buttonStyle(.fwPrimary)
            }
        }.fwDialog(width: 470).disabled(busy).interactiveDismissDisabled(busy)
            .task { await store.load() }
            .onChange(of: symbol) { target = "" }
    }

    private func save(open: Bool) {
        let file = matches.first { $0.id == target }
        guard target.isEmpty || file != nil else { error = "档案已变更，请重新选择。"; return }
        var plan = file?.draft ?? file?.current?.document ?? DecisionPlan(symbol: symbol, origin: origin)
        if file?.draft == nil { plan.change = "" }
        if let item, !plan.evidence.contains(where: { $0.id == item.id }) { plan.evidence.append(item) }
        if !reason.isEmpty {
            if plan.reason.isEmpty { plan.reason = reason }
            plan.evidence.append(DecisionEvidence(text: reason, origin: origin))
        }
        guard item != nil || !reason.isEmpty else { error = "请填写发现原因。"; return }
        let op = DecisionEdit.save(id: file?.id ?? UUID().uuidString.lowercased(), edit: file?.edit ?? 0, base: file?.revision ?? 0,
                                   plan: plan, publish: false)
        let session = store.session
        busy = true
        Task {
            defer { busy = false }
            do {
                if item?.source == .chat || item?.source == .mind {
                    model.flushResearch()
                    let key = item?.source == .mind && UUID(uuidString: item?.key ?? "") != nil
                        ? WorkspaceSyncCoordinator.mindNotesDocKey : WorkspaceSyncCoordinator.researchDocKey
                    await model.workspaceSync.finishUpload(key, account: store.account)
                    guard session == store.session else { return }
                }
                let ref = try await store.submit(op)
                dismiss()
                if open { model.openDecision(ref) }
            } catch { self.error = error.fireWatchMessage }
        }
    }
}

struct DecisionLinkButton: View {
    @EnvironmentObject private var store: DecisionStore
    @EnvironmentObject private var model: AppModel
    let kind: DecisionLink.Kind
    let target: String
    var symbols: [String] = []
    var side: String? = nil
    var occurred: String?
    @State private var includeOutside = false
    @State private var open = false
    @State private var selected: DecisionRef?
    @State private var error: String?
    @State private var busy = false

    private var refs: [DecisionRef] {
        store.files.flatMap { file in
            file.links.filter { $0.removed == nil && $0.kind == kind && $0.target == target }
                .map { DecisionRef(id: file.id, revision: $0.revision) }
        }
    }

    private var candidates: [FWDropdownOption<DecisionRef?>] {
        let all = store.choices(symbols: symbols, side: side)
        guard kind == .ledger || kind == .paper, !includeOutside, let occurred,
              let date = try? ResearchDataset.time(.text(occurred)) else { return all }
        let valid = DecisionSample.all(store.files).filter { sample in
            guard let publication = sample.date else { return false }
            return date >= publication && (sample.cutover.map { date < $0 } ?? true) &&
                (sample.plan.expires.isEmpty || sample.plan.day(date) <= sample.plan.expires)
        }
        let ids = Set(valid.map(\.id))
        return all.filter { $0.value.map(ids.contains) == true }
    }

    var body: some View {
        Button(refs.isEmpty ? "关联决策" : "查看决策 · \(refs.count)") {
            selected = nil
            includeOutside = false
            error = nil
            open = true
        }.buttonStyle(.fwSecondary)
        .sheet(isPresented: $open) {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                FWDialogHeader(title: kind.label, subtitle: "来源 \(target) · \(model.account.name)")
                ForEach(refs, id: \.self) { ref in
                    if let file = store.files.first(where: { $0.id == ref.id }) {
                        Button("查看 \(file.symbol) · \(ref.title) · \(ref.id.prefix(6))") {
                            open = false
                            model.openDecision(ref)
                        }.buttonStyle(.fwSecondary)
                    }
                }
                if refs.isEmpty || ![.paper,.ledger,.order].contains(kind) {
                    let choices = candidates
                    if kind == .ledger || kind == .paper {
                        if let occurred {
                            Text("发生于 \(occurred)").fwText(.detail)
                            Toggle("同时显示计划时段外的版本",isOn:$includeOutside).onChange(of:includeOutside) { selected = nil }
                        } else {
                            Text("缺少发生时间，仅按账户、标的和方向列出候选。").fwText(.detail)
                        }
                    }
                    if choices.isEmpty {
                        Text("没有可关联的已发布版本，请先在决策中确认判断。").fwText(.detail)
                    } else {
                        FWField("选择已发布版本") {
                            FWDropdown(selection: $selected, options: choices, fillWidth: true)
                        }
                        Text("请核对标的、方向与执行时点。关联只补充来源，不重复记账。").fwText(.detail).foregroundStyle(FWColors.muted)
                    }
                }
                if let issue = error ?? store.error { ErrorBanner(text: issue) }
                HStack {
                    Spacer()
                    Button("关闭") { open = false }.buttonStyle(.fwSecondary)
                    if let selected {
                        Button("确认关联") {
                            busy = true
                            Task {
                                defer { busy = false }
                                do {
                                    try await store.submit(.attach(selected, kind: kind, target: target))
                                    self.selected = nil
                                } catch { self.error = error.fireWatchMessage }
                            }
                        }.buttonStyle(.fwPrimary)
                    }
                }
            }.fwDialog(width: 456).disabled(busy).interactiveDismissDisabled(busy)
                .task { await store.load() }
        }
    }
}

private struct DecisionReceiptContent: View {
    let value: JSONValue
    var body: some View {
        ScrollView { RecordInspector(value: value) }.frame(maxHeight: 380)
    }
}

struct DecisionReceipt: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let link: DecisionLink
    @State private var value: JSONValue?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title:link.kind.label,subtitle:link.label)
            if let value { DecisionReceiptContent(value:value) }
            else if let error { ErrorBanner(text:error) }
            else { LoadingBlock(rows:3) }
            if let strategy = link.strategy, let plan = link.target.split(separator:"/").first {
                Button("查看对应模拟计划") {
                    dismiss()
                    model.openStrategy(strategy,plan:String(plan))
                }.buttonStyle(.fwSecondary)
            }
        }.fwDialog(width:560)
        .task {
            do {
                let path: String
                if link.kind == .ledger, let fill = link.fill {
                    value = try .encoding(fill)
                    return
                } else if let strategy = link.strategy, link.kind == .order {
                    let ids = link.target.components(separatedBy:"/")
                    guard ids.count == 2 else { throw APIError.invalidResponse }
                    path = "/api/paper/strategies/\(strategy)/plans/\(ids[0])/orders/\(ids[1])/events"
                } else { path = "/api/paper/fills/" + link.target }
                value = try await model.api.request(path,account:model.activeAccountID)
            } catch { self.error = error.fireWatchMessage }
        }
    }
}
