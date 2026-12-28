import Foundation
import SwiftUI

enum MindNodeKind: String, Codable, CaseIterable {
    case stock, run, sector, citation, thesis, evidence, risk, check

    var label: String {
        switch self {
        case .stock: "标的"
        case .run: "研究问答"
        case .sector: "研究主题"
        case .citation: "机构研报"
        case .thesis: "研究假设"
        case .evidence: "证据"
        case .risk: "风险"
        case .check: "验证事项"
        }
    }

    var icon: String {
        switch self {
        case .stock: "lucide-trending-up"
        case .run: "lucide-messages-square"
        case .sector: "lucide-layers"
        case .citation: "lucide-file-text"
        case .thesis: "lucide-square-pen"
        case .evidence: "lucide-circle-check"
        case .risk: "lucide-triangle-alert"
        case .check: "lucide-check-square"
        }
    }

    var color: Color {
        switch self {
        case .stock, .run: FWColors.accentText
        case .sector, .citation: FWColors.muted
        case .thesis, .check: FWColors.warningText
        case .evidence: FWColors.connected
        case .risk: FWColors.upText
        }
    }
}

struct MindNode: Identifiable, Codable, Equatable {
    let id: String
    let kind: MindNodeKind
    var title: String
    var summary: String?
    var symbols: [String]
    var parent: String?
    var links: [String]
    var status: String?
    var decision: DecisionRef?

    init(id: String, kind: MindNodeKind, title: String, summary: String? = nil, symbols: [String] = [],
         parent: String? = nil, links: [String] = [], status: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.summary = summary
        self.symbols = symbols
        self.parent = parent
        self.links = links
        self.status = status
    }

    var displayTitle: String {
        title.isEmpty ? "未命名" : title
    }

    var displaySubtitle: String {
        if let summary, !summary.isEmpty { return summary }
        if symbols.count == 1 { return symbols[0] }
        if symbols.count > 1 { return "\(symbols.count) 只标的" }
        return kind.label
    }
}

struct MindEdge: Identifiable, Codable, Equatable {
    let from: String
    let to: String
    let label: String
    var id: String { "\(from)->\(to):\(label)" }
}

struct MindPoint: Codable, Equatable {
    var x: CGFloat
    var y: CGFloat
}

final class MindGraphEngine: ObservableObject {
    static let cardSize = CGSize(width: 240, height: 112)
    @Published private(set) var nodes: [String: MindNode] = [:]
    @Published private(set) var edges: [MindEdge] = []
    @Published private(set) var positions: [String: MindPoint] = [:]
    @Published var camera = MindCamera()
    @Published var selected: String?
    @Published var focused: String?

    private let accountID: String
    private var savedPositions: [String: MindPoint] {
        get {
            guard let data = UserDefaults.standard.dictionary(forKey: "native-mind-positions")?[accountID] as? Data,
                  let value = try? JSONDecoder().decode([String: MindPoint].self, from: data) else { return [:] }
            return value
        }
        set {
            var all = UserDefaults.standard.dictionary(forKey: "native-mind-positions") ?? [:]
            if let data = try? JSONEncoder().encode(newValue) {
                all[accountID] = data
                UserDefaults.standard.set(all, forKey: "native-mind-positions")
            }
        }
    }

    init(accountID: String) {
        self.accountID = accountID
    }

    func build(stocks: [WatchStock], messages: [ChatMessage], notes: [MindNote], decisions: [DecisionFile] = []) {
        var next: [String: MindNode] = [:]
        var nextEdges: [MindEdge] = []

        for stock in stocks {
            next["stock:\(stock.symbol)"] = MindNode(id: "stock:\(stock.symbol)", kind: .stock, title: stock.name, symbols: [stock.symbol])
        }

        var previousRunID: String?
        let assistantMessages = messages.filter { $0.role == .assistant }
        for (index, message) in assistantMessages.enumerated() {
            let id = "run:\(message.id.uuidString)"
            let title = extractQuestion(from: messages, at: index)
            let excerpt = extractExcerpt(from: message.text)
            let relatedSymbols = stocks.filter { message.text.contains($0.symbol) || message.text.contains($0.name) }.map(\.symbol)
            next[id] = MindNode(id: id, kind: .run, title: title, summary: excerpt.summary, symbols: relatedSymbols)

            for symbol in relatedSymbols {
                nextEdges.append(MindEdge(from: id, to: "stock:\(symbol)", label: "研究标的"))
            }

            if let thesis = excerpt.thesis, !thesis.isEmpty {
                let noteID = "excerpt:\(message.id.uuidString):thesis"
                next[noteID] = MindNode(id: noteID, kind: .thesis, title: thesis, symbols: relatedSymbols)
                nextEdges.append(MindEdge(from: id, to: noteID, label: "提出假设"))
            }
            if let evidence = excerpt.evidence, !evidence.isEmpty {
                let noteID = "excerpt:\(message.id.uuidString):evidence"
                next[noteID] = MindNode(id: noteID, kind: .evidence, title: evidence, symbols: relatedSymbols)
                nextEdges.append(MindEdge(from: id, to: noteID, label: "给出证据"))
            }
            if let risk = excerpt.risk, !risk.isEmpty {
                let noteID = "excerpt:\(message.id.uuidString):risk"
                next[noteID] = MindNode(id: noteID, kind: .risk, title: risk, symbols: relatedSymbols)
                nextEdges.append(MindEdge(from: id, to: noteID, label: "指出风险"))
            }
            if let check = excerpt.check, !check.isEmpty {
                let noteID = "excerpt:\(message.id.uuidString):check"
                next[noteID] = MindNode(id: noteID, kind: .check, title: check, symbols: relatedSymbols)
                nextEdges.append(MindEdge(from: id, to: noteID, label: "待核验"))
            }

            if let previous = previousRunID {
                nextEdges.append(MindEdge(from: previous, to: id, label: "后续问答"))
            }
            previousRunID = id
        }

        for note in notes where !note.title.isEmpty {
            let id = note.id.uuidString
            let node = MindNode(id: id, kind: MindNodeKind(rawValue: note.kind) ?? .thesis, title: note.title,
                                summary: nil, symbols: [], parent: note.parent, status: note.status)
            next[id] = node
            let parent = note.parent
            if !parent.isEmpty {
                let parentID: String? = {
                    if parent.hasPrefix("stock:") { return parent }
                    if next[parent] != nil { return parent }
                    if next["stock:\(parent)"] != nil { return "stock:\(parent)" }
                    return nil
                }()
                if let parentID { nextEdges.append(MindEdge(from: parentID, to: id, label: "关联笔记")) }
            }
        }

        for file in decisions {
            for version in file.versions {
                let ref = DecisionRef(id: file.id, revision: version.revision)
                let id = "decision:\(file.id):\(version.revision)"
                let plan = version.document
                var node = MindNode(id: id, kind: .thesis, title: "\(file.symbol) \(ref.title) · \(plan.action.rawValue)",
                                    summary: plan.thesis, symbols: [file.symbol])
                node.decision = ref
                next[id] = node
                nextEdges.append(MindEdge(from: "stock:" + file.symbol, to: id, label: "决策"))
                for item in plan.evidence {
                    guard let key = item.key, [.mind,.chat].contains(item.source) else { continue }
                    nextEdges.append(MindEdge(from: item.source == .chat ? "run:" + key : key, to: id, label: "引用"))
                }
            }
        }
        nodes = next
        edges = nextEdges.filter { next[$0.from] != nil && next[$0.to] != nil }
        layout()
    }

    func updatePosition(id: String, point: MindPoint) {
        positions[id] = point
    }

    func persistPositions() {
        savedPositions = positions
    }

    func restorePositions() {
        positions = savedPositions
    }

    func layout(size: CGSize? = nil) {
        guard !nodes.isEmpty else {
            positions = [:]
            return
        }

        let saved = savedPositions.filter { nodes[$0.key] != nil }
        var result = saved
        let ordered = nodes.values.sorted { $0.id < $1.id }
        var layout = ForceDirectedLayout(nodes: ordered, edges: edges)
        if !edges.isEmpty { layout.run(iterations: 120) }

        // 只给新节点留出卡片间距，用户拖放过的位置保持原样。
        let dx = Self.cardSize.width + FWSpacing.xxl
        let dy = Self.cardSize.height + FWSpacing.xxl
        let aspect = size.map { max(1, $0.width - 2 * FWSpacing.xxl) / max(1, $0.height - 2 * FWSpacing.xxl) } ?? 1
        let columns = max(1, Int(ceil(sqrt(CGFloat(nodes.count) * dy / dx * aspect))))
        for (index, point) in layout.points.enumerated() where saved[point.id] == nil {
            var candidate = edges.isEmpty
                ? MindPoint(x: CGFloat(index % columns) * dx, y: CGFloat(index / columns) * dy)
                : MindPoint(x: point.x, y: point.y)
            let column = result.values.filter { abs($0.x - candidate.x) < dx }.sorted { $0.y < $1.y }
            for blocker in column where abs(blocker.y - candidate.y) < dy {
                candidate.y = blocker.y + dy
            }
            result[point.id] = candidate
        }
        positions = result
    }

    func neighbors(of id: String) -> [MindNode] {
        let set = Set(edges.flatMap { [$0.from, $0.to] }.filter { $0 != id })
        return set.compactMap { nodes[$0] }
    }

    func edges(connectedTo id: String) -> [MindEdge] {
        edges.filter { $0.from == id || $0.to == id }
    }

    private func extractQuestion(from messages: [ChatMessage], at assistantIndex: Int) -> String {
        let assistantMessages = messages.filter { $0.role == .assistant }
        guard assistantIndex < assistantMessages.count else { return "研究问答" }
        let target = assistantMessages[assistantIndex]
        guard let targetIndex = messages.firstIndex(where: { $0.id == target.id }) else { return "研究问答" }
        for i in (0..<targetIndex).reversed() {
            if messages[i].role == .user {
                let trimmed = messages[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? "研究问答" : String(trimmed.prefix(80))
            }
        }
        return "研究问答"
    }

    private func extractExcerpt(from text: String) -> (summary: String?, thesis: String?, evidence: String?, risk: String?, check: String?) {
        var result: (summary: String?, thesis: String?, evidence: String?, risk: String?, check: String?) = (nil, nil, nil, nil, nil)
        let labels = [
            ("研究假设", "thesis"), ("选股假设", "thesis"), ("关键证据", "evidence"), ("支持证据", "evidence"),
            ("研究证据", "evidence"), ("核心结论", "summary"), ("研究结论", "summary"), ("选股结论", "summary"),
            ("核心观点", "summary"), ("结论与判断", "summary"), ("结论", "summary"), ("判断", "summary"),
            ("摘要", "summary"), ("风险与失效条件", "risk"), ("失效条件", "risk"), ("主要风险", "risk"),
            ("风险提示", "risk"), ("风险", "risk"), ("待验证事项", "check"), ("下一步验证", "check"),
            ("待验证", "check"), ("下一步", "check")
        ]
        var section = ""
        var fallback = ""
        let lines = text.components(separatedBy: .newlines)
        for raw in lines {
            let line = clean(raw)
            guard !line.isEmpty else { continue }
            var found = false
            for (label, key) in labels {
                if line.hasPrefix(label) {
                    section = key
                    found = true
                    let rest = line.dropFirst(label.count).trimmingCharacters(in: .whitespacesAndNewlines)
                    let value = rest.isEmpty ? nil : String(rest.prefix(200))
                    switch key {
                    case "summary": if result.summary == nil { result.summary = value }
                    case "thesis": if result.thesis == nil { result.thesis = value }
                    case "evidence": if result.evidence == nil { result.evidence = value }
                    case "risk": if result.risk == nil { result.risk = value }
                    case "check": if result.check == nil { result.check = value }
                    default: break
                    }
                    break
                }
            }
            if !found && !section.isEmpty {
                if section == "summary" && result.summary == nil { result.summary = String(line.prefix(200)) }
                else if fallback.isEmpty { fallback = String(line.prefix(200)) }
            }
        }
        result.summary = result.summary ?? fallback
        return result
    }

    private func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\*\*"#, with: "")
            .replacingOccurrences(of: #"^(?:[-*>•]\s+|[一二三四五六七八九十0-9]+[.)、．]\s*)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct ForcePoint {
    let id: String
    var x: CGFloat
    var y: CGFloat
    var vx: CGFloat = 0
    var vy: CGFloat = 0
}

private struct ForceDirectedLayout {
    let linkDistance: CGFloat = 260
    let repulsionStrength: CGFloat = 4500
    let centerStrength: CGFloat = 0.04
    let damping: CGFloat = 0.7

    var points: [ForcePoint]
    private let edges: [MindEdge]
    private let neighbors: [String: Set<String>]

    init(nodes: [MindNode], edges: [MindEdge]) {
        var index: [String: Int] = [:]
        self.points = nodes.enumerated().map { i, node in
            index[node.id] = i
            let angle = CGFloat(i) * .pi * (3 - sqrt(5))
            let radius = sqrt(CGFloat(i)) * 60
            return ForcePoint(id: node.id, x: cos(angle) * radius, y: sin(angle) * radius)
        }
        self.edges = edges
        var neighbors: [String: Set<String>] = [:]
        for edge in edges {
            neighbors[edge.from, default: []].insert(edge.to)
            neighbors[edge.to, default: []].insert(edge.from)
        }
        self.neighbors = neighbors
    }

    mutating func run(iterations: Int) {
        for _ in 0..<iterations {
            tick()
        }
    }

    mutating func tick() {
        let n = points.count
        guard n > 0 else { return }

        for i in 0..<n {
            points[i].vx += -points[i].x * centerStrength
            points[i].vy += -points[i].y * centerStrength
        }

        for i in 0..<n {
            for j in (i + 1)..<n {
                var dx = points[i].x - points[j].x
                var dy = points[i].y - points[j].y
                var dist = sqrt(dx * dx + dy * dy)
                if dist < 1 { dist = 1; dx = 1; dy = 0 }
                let force = repulsionStrength / (dist * dist)
                let fx = dx / dist * force
                let fy = dy / dist * force
                points[i].vx += fx
                points[i].vy += fy
                points[j].vx -= fx
                points[j].vy -= fy
            }
        }

        for edge in edges {
            guard let i = points.firstIndex(where: { $0.id == edge.from }),
                  let j = points.firstIndex(where: { $0.id == edge.to }) else { continue }
            let dx = points[j].x - points[i].x
            let dy = points[j].y - points[i].y
            let dist = max(1, sqrt(dx * dx + dy * dy))
            let force = (dist - linkDistance) * 0.02
            let fx = dx / dist * force
            let fy = dy / dist * force
            points[i].vx += fx
            points[i].vy += fy
            points[j].vx -= fx
            points[j].vy -= fy
        }

        for i in 0..<n {
            points[i].vx *= damping
            points[i].vy *= damping
            points[i].x += points[i].vx
            points[i].y += points[i].vy
        }
    }
}

struct MindCamera: Codable, Equatable {
    static let minScale: CGFloat = 0.15
    static let maxScale: CGFloat = 4.0

    var scale: CGFloat = 1.0
    var offset: CGSize = .zero

    mutating func zoom(_ factor: CGFloat, around point: CGPoint? = nil, in size: CGSize) {
        let next = min(max(scale * factor, MindCamera.minScale), MindCamera.maxScale)
        let anchor = point ?? CGPoint(x: size.width / 2, y: size.height / 2)
        let ratio = next / scale
        offset.width = anchor.x - (anchor.x - offset.width) * ratio
        offset.height = anchor.y - (anchor.y - offset.height) * ratio
        scale = next
    }

    func dragged(from start: MindPoint, translation: CGSize) -> MindPoint {
        MindPoint(x: start.x + translation.width / scale, y: start.y + translation.height / scale)
    }

    mutating func move(by delta: CGSize) {
        offset.width += delta.width
        offset.height += delta.height
    }

    mutating func reset() {
        scale = 1.0
        offset = .zero
    }

    mutating func fit(rect: CGRect, into size: CGSize, padding: CGFloat = 40) {
        guard rect.width > 0, rect.height > 0 else { reset(); return }
        let scaleX = (size.width - padding * 2) / rect.width
        let scaleY = (size.height - padding * 2) / rect.height
        scale = min(max(min(scaleX, scaleY), MindCamera.minScale), MindCamera.maxScale)
        offset.width = (size.width - rect.width * scale) / 2 - rect.minX * scale
        offset.height = (size.height - rect.height * scale) / 2 - rect.minY * scale
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
