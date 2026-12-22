import SwiftUI

struct StockCapsuleItem: Equatable, Hashable, Identifiable {
    let symbol: String
    let name: String
    var id: String { symbol.lowercased() }
}

func displayCodeUpper(_ symbol: String) -> String {
    let raw = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = raw.lowercased()
    for prefix in ["sh", "sz", "bj"] where lower.hasPrefix(prefix) {
        let rest = String(lower.dropFirst(2))
        if rest.count == 6 && rest.allSatisfy(\.isNumber) {
            return "\(rest).\(prefix.uppercased())"
        }
    }
    for suffix in [".SH", ".SZ", ".BJ"] where raw.uppercased().hasSuffix(suffix) {
        let code = String(raw.uppercased().dropLast(3))
        if code.count == 6 && code.allSatisfy(\.isNumber) {
            return "\(code)\(suffix)"
        }
    }
    return raw.uppercased()
}

func mergeCapsuleItems(existing: [StockCapsuleItem], incoming: [StockCapsuleItem]) -> [StockCapsuleItem] {
    var out: [StockCapsuleItem] = []
    var seen = Set<String>()
    for item in existing + incoming where !item.symbol.isEmpty {
        let key = item.symbol.lowercased()
        if seen.contains(key) { continue }
        seen.insert(key)
        out.append(StockCapsuleItem(symbol: key, name: item.name.isEmpty ? key : item.name))
    }
    return out
}

func removeCapsuleItems(_ items: [StockCapsuleItem], symbol: String) -> [StockCapsuleItem] {
    items.filter { $0.symbol.lowercased() != symbol.lowercased() }
}

struct StockCapsulePicker: View {
    @Binding var items: [StockCapsuleItem]
    let client: APIClient
    let account: String
    var placeholder: String = "输入股票名称搜索…"

    @State private var query = ""
    @State private var suggestions: [StockCapsuleItem] = []
    @State private var errorText = ""
    @State private var committing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FWFlowLayout(spacing: 6) {
                ForEach(items) { item in
                    selectedCapsule(item)
                }
                TextField(placeholder, text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(FWColors.ink)
                    .frame(minWidth: 130, idealWidth: 180, maxWidth: 240)
                    .onSubmit { Task { await commitQuery() } }
                    .onChange(of: query) { _, value in
                        guard !committing else { return }
                        if let last = value.last, [",", "，", "、"].contains(String(last)) {
                            query = String(value.dropLast())
                            Task { await commitQuery() }
                        }
                    }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous).stroke(FWColors.border, lineWidth: 1))
            .contentShape(Rectangle())

            if !suggestions.isEmpty {
                FWFlowLayout(spacing: 6) {
                    ForEach(suggestions) { item in
                        Button { addFromSuggestion(item) } label: {
                            Text("+ \(item.name) · \(displayCodeUpper(item.symbol))")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(FWColors.ink)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 26)
                                .background(FWColors.inset, in: Capsule())
                                .overlay(Capsule().stroke(FWColors.border, lineWidth: 1))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !errorText.isEmpty {
                Text(errorText).font(.system(size: 11)).foregroundStyle(FWColors.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("已选 \(items.count) 个标的 · 点候选胶囊或回车添加，点 × 移除")
                    .font(.system(size: 11)).foregroundStyle(FWColors.quiet)
            }
        }
        .task(id: query) { await searchTail(query) }
    }

    private func selectedCapsule(_ item: StockCapsuleItem) -> some View {
        HStack(spacing: 4) {
            Text(item.name != item.symbol ? "\(item.name) · \(displayCodeUpper(item.symbol))" : displayCodeUpper(item.symbol))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(FWColors.ink)
                .lineLimit(1)
            Button { remove(item.symbol) } label: {
                Text("×")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(FWColors.muted)
                    .frame(width: 16, height: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("移除 \(item.name)")
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
        .background(FWColors.accentDim, in: Capsule())
        .overlay(Capsule().stroke(FWColors.accent.opacity(0.25), lineWidth: 1))
    }

    private func remove(_ symbol: String) {
        items = removeCapsuleItems(items, symbol: symbol)
    }

    private func addFromSuggestion(_ item: StockCapsuleItem) {
        items = mergeCapsuleItems(existing: items, incoming: [item])
        query = ""
        suggestions = []
        errorText = ""
    }

    private func searchTail(_ raw: String) async {
        let tail = raw.split(whereSeparator: { ",，、".contains($0) }).last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        if tail.isEmpty || tail.count > 24 || committing {
            suggestions = []
            return
        }
        try? await Task.sleep(for: .milliseconds(260))
        if Task.isCancelled { return }
        let encoded = tail.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tail
        do {
            let value = try await client.request("/api/symbols/search?q=\(encoded)", account: account, timeout: 15)
            if Task.isCancelled || committing { return }
            suggestions = (value["results"]?.arrayValue ?? []).compactMap { row in
                guard let symbol = row["symbol"]?.stringValue, let name = row["name"]?.stringValue else { return nil }
                return StockCapsuleItem(symbol: symbol, name: name)
            }
        } catch {
            if !Task.isCancelled { suggestions = [] }
        }
    }

    private func commitQuery() async {
        guard !committing else { return }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        committing = true
        defer { committing = false }
        do {
            let value = try await client.request("/api/symbols/resolve", method: "POST",
                                                 body: .object(["text": .text(text)]), account: account, timeout: 20)
            let incoming = (value["items"]?.arrayValue ?? []).compactMap { item -> StockCapsuleItem? in
                guard let symbol = item["symbol"]?.stringValue, let name = item["name"]?.stringValue else { return nil }
                return StockCapsuleItem(symbol: symbol, name: name)
            }
            guard !incoming.isEmpty else { throw APIError.http(status: 422, detail: "没有识别出有效标的") }
            items = mergeCapsuleItems(existing: items, incoming: incoming)
            query = ""
            suggestions = []
            errorText = ""
        } catch {
            errorText = (error as? APIError)?.message ?? error.fireWatchMessage
        }
    }
}
