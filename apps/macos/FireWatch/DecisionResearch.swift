import SwiftUI

extension ChatMessage {
    static func trackingRecord(_ snapshot: JSONValue?, version: JSONValue?, question: String) -> [JSONValue] {
        guard let day = snapshot?["trading_date"]?.stringValue, let version,
              let rows = snapshot?["rows"]?.arrayValue, (1...20).contains(rows.count) else { return [] }
        let symbols = rows.compactMap { $0["symbol"]?.stringValue }
        guard symbols.count == rows.count, symbols.allSatisfy(NativeFeed.domestic) else { return [] }
        let tracker: JSONValue = .object(["skill_version": version, "symbols": .array(symbols.map(JSONValue.text)),
            "question": .text(question), "trading_date": .text(day), "plan": snapshot?["plan"] ?? .null])
        return [.object(["tracker": tracker])]
    }

    mutating func complete(with records: [JSONValue]) {
        let time = Date().ISO8601Format()
        completed = time
        tracker = records.compactMap { $0["tracker"] }.first
        var items = [DecisionEvidence]()
        for item in records where items.count < 80 && item["tracker"] == nil {
            let channel = item["channel"]?.stringValue ?? "研究来源"
            let provider = item["provider"]?.stringValue ?? "本机"
            let date = item["date"]?.stringValue ?? item["published"]?.stringValue
            let title = item["title"]?.stringValue ?? item["symbol"]?.stringValue ?? "研究资料"
            let status = item["status"] == .text("available") ? (item["stale"] == .bool(true) ? "过期" : "已取得") : "无法核验"
            let address = item["url"]?.stringValue ?? ""
            if channel == "report", provider == "research-index", let institution = item["institution"]?.stringValue {
                items.append(DecisionEvidence(kind:.gap, text:"\(title.prefix(300)) · \(institution.prefix(160)) · \(date ?? "发布日期待核实")",
                    source:.chat, key:id.uuidString, origin:address, occurred:date, known:time, localOnly:localOnly == true))
                continue
            }
            items.append(DecisionEvidence(kind: .gap, text: "\(title.prefix(300)) · \(channel) · \(date ?? "日期不明") · \(status)",
                source: .chat, key: id.uuidString, origin: "\(provider) · \(address.prefix(600))",
                occurred: date, known: time, localOnly: localOnly == true))
        }
        citations = items
    }

    var researchPreview: String {
        if reportListing == true, let first = citations?.first { return first.text }
        return text.trimmingCharacters(in:.whitespacesAndNewlines)
    }

    var answer: DecisionEvidence? {
        guard role == .assistant, reportListing != true, let completed, !completed.isEmpty, !text.isEmpty else { return nil }
        return DecisionEvidence(id: id, kind: .inference, text: String(text.prefix(4000)), source: .chat, key: id.uuidString,
                                origin: text.count > 4000 ? "回答节选 · 前 4000 字" : "回答摘要 · 未经核验",
                                occurred: completed, known: completed, localOnly: localOnly == true)
    }
}

extension NativeDecision {
    func verifySource(_ item: inout DecisionEvidence, symbol: String) throws {
        if item.source == .quote, item.key != symbol { throw Self.invalid }
        if item.source == .chart, item.key?.hasPrefix(symbol + "/") != true { throw Self.invalid }
        if item.source == .brief {
            let parts = item.key?.components(separatedBy: "/") ?? []
            guard parts.count == 2, let id = Int(parts[0]), String(id) == parts[0],
                  let row = try db.rows("SELECT report FROM station_reports WHERE client=? AND account=? AND id=?",scope + [parts[0]]).first else {
                throw Self.missing
            }
            let report = try NativeWorkspace.decode(row["report"])
            let values = report["conditions"]?.arrayValue ?? report["comparison"]?["checks"]?.arrayValue ?? []
            guard let value = values.first(where: { $0["symbol"] == .text(symbol) && $0["code"] == .text(parts[1]) }),
                  let time = report["generated_at"]?.stringValue else { throw Self.invalid }
            let condition = try value.decoded(BriefConditionDTO.self)
            var source = condition.evidence(report:id)
            guard source.text == item.text else { throw Self.conflict }
            source.id = item.id
            source.saved = item.saved
            source.known = time
            source.occurred = condition.status == nil ? condition.basisDay : report["session_day"]?.stringValue
            source.version = report["version"]?.intValue
            if let day = report["session_day"]?.stringValue { source.origin += " · 目标日 \(day)" }
            if let provider = value["source"]?.stringValue ?? report["observations"]?.arrayValue?.first(where: {
                $0["symbol"] == .text(symbol)
            })?["source"]?.stringValue { source.origin += " · \(provider.prefix(100))" }
            item = source
            return
        }
        guard item.source == .chat || item.source == .mind else { return }
        guard let id = item.key else { throw Self.invalid }
        if item.source == .mind, id.hasPrefix("stock:") {
            guard id == "stock:" + (try MarketSymbol.normalize(String(id.dropFirst(6)))) else { throw Self.invalid }
            item.version = nil
            return
        }
        let owner = scope[0].hasPrefix("user:") ? scope[0] : "guest:" + scope[0].lowercased()
        let note = item.source == .mind && UUID(uuidString: id) != nil
        let document = try db.document(note ? "native-mind-notes" : "native-research-history", account: scope[1],
                                       owner: owner, method: "GET", body: nil)
        let parts = id.components(separatedBy: ":")
        let key = item.source == .mind && parts.count > 1 ? parts[1] : id
        guard let row = document["value"]?.arrayValue?.first(where: { $0["id"] == .text(key) }) else {
            throw APIError.http(status: 404, detail: "当前账户无法定位这份材料，请等待保存完成或手动补充。")
        }
        if item.source == .chat {
            let message = try row.decoded(ChatMessage.self)
            guard message.role == .assistant, let completed = message.completed, !completed.isEmpty else { throw Self.invalid }
            let original = item.id == message.id ? message.answer : message.citations?.first { $0.id == item.id }
            guard var source = original, source.key == id, source.source == .chat,
                  source.kind == (item.id == message.id ? .inference : .gap) else { throw Self.invalid }
            source.localOnly = source.localOnly || message.localOnly == true
            source.saved = item.saved
            item = source
        } else if note {
            guard row["title"] == .text(item.text) else { throw Self.conflict }
        } else {
            let message = try row.decoded(ChatMessage.self)
            guard message.role == .assistant, message.completed != "" else { throw Self.invalid }
            item.localOnly = message.localOnly == true
            item.kind = .gap
        }
        item.version = document["revision"]?.intValue
    }
}

struct MessageEvidenceView: View {
    let message: ChatMessage
    @EnvironmentObject private var model: AppModel
    @State private var showTracking = false

    private var symbol: String {
        message.decision.flatMap { ref in model.decisionStore.files.first { $0.id == ref.id }?.symbol } ?? model.detailSymbol ?? ""
    }

    private func materials(_ sources: [DecisionEvidence]) -> some View {
        ForEach(sources) { source in
            VStack(alignment:.leading,spacing:FWSpacing.sm) {
                Text(verbatim:source.text).fwText(.body).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                HStack {
                    DecisionCapture(symbol:symbol,origin:"研究来源",item:source,title:"存为待核实材料")
                    if let url = source.reportURL { Link("打开原文",destination:url).fwText(.label) }
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,FWSpacing.sm)
        }
    }

    var body: some View {
        if message.reportListing == true {
            materials(message.citations ?? [])
        } else if let answer = message.answer {
            if let ref = message.decision {
                Button("查看复核原版 \(ref.title)") { model.openDecision(ref) }.buttonStyle(.fwSecondary)
                Text("模型推断 · 仅下方所列材料来自本机，回答中的其他来源未经核实。").fwText(.detail)
            }
            DecisionCapture(symbol:symbol, origin:"研究回答", item:answer, title:"保存为推断")
            if let sources = message.citations, !sources.isEmpty {
                DisclosureGroup("本轮来源 · \(sources.count)") {
                    materials(sources)
                }.fwText(.detail)
            }
            if let payload = message.tracker {
                Button("创建选股跟踪") { showTracking = true }.buttonStyle(.fwSecondary)
                    .sheet(isPresented: $showTracking) { CreateTrackingSheet(payload: payload, request: message.id) }
            }
        } else if !model.researchBusy {
            Text(message.completed == nil ? "旧回答没有逐条来源，请手动补充。" : "回答未完成，不能作为研究依据。")
                .fwText(.detail).foregroundStyle(FWColors.quiet)
        }
    }
}

private struct CreateTrackingSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let payload: JSONValue
    let request: UUID
    @State private var time = "16:20"
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: "跟踪原股票池", subtitle: "交易日按上海时间重跑选股。仅向行情源查询代码，不会发送研究附件。")
            Text(payload["symbols"]?.arrayValue?.compactMap(\.stringValue).joined(separator: "、") ?? "")
            Text("样本日 \(payload["trading_date"]?.stringValue ?? "—") · 技能 \(payload["skill_version"]?.stringValue ?? "—")")
            decisionField("运行时间", $time, "16:20")
            if let error { ErrorBanner(text: error) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(.fwSecondary)
                Button("创建跟踪") {
                    busy = true
                    let account = model.activeAccountID, token = model.decisionStore.session
                    Task {
                        defer { busy = false }
                        do {
                            var fields = payload.objectValue ?? [:]
                            fields["request_id"] = .text(request.uuidString.lowercased())
                            fields["frequency"] = .text("weekdays")
                            fields["time"] = .text(time)
                            _ = try await model.api.request("/api/tracking/tasks", method: "POST", body: .object(fields), account: account)
                            guard model.decisionStore.session == token else { return }
                            dismiss()
                            model.assistantOpen = false
                            model.selected = .tracking
                        } catch { self.error = error.fireWatchMessage }
                    }
                }.buttonStyle(.fwPrimary)
            }
        }.fwDialog().disabled(busy).interactiveDismissDisabled(busy)
    }
}
