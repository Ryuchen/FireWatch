import Foundation
import SwiftUI

enum AnnotationKind: String, Codable, CaseIterable {
    case line, rectangle

    var title: String {
        switch self {
        case .line: "线段"
        case .rectangle: "矩形"
        }
    }
}

struct AnnotationPoint: Codable, Equatable {
    var time: String
    var price: Double
}

struct ChartAnnotation: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind: AnnotationKind
    var start: AnnotationPoint
    var end: AnnotationPoint

    var label: String {
        "\(kind.title) · \(start.time.prefix(10)) / \(price(start.price)) → \(end.time.prefix(10)) / \(price(end.price))"
    }

    private func price(_ value: Double) -> String {
        String(format: "%.4f", value)
    }
}

final class AnnotationStore: @unchecked Sendable {
    static let shared = AnnotationStore()
    private let defaults = UserDefaults.standard
    private let prefix = "firewatch.chart-annotations.v1:"
    var onLocalChange: ((String, String, String, String, [ChartAnnotation]) -> Void)?
    private var remoteLoader: ((String, String, String, String) async throws -> [ChartAnnotation]?)?

    func attachRemoteLoader(_ loader: @escaping (String, String, String, String) async throws -> [ChartAnnotation]?) {
        remoteLoader = loader
    }

    func pullAnnotations(account: String, symbol: String, period: String, adjustment: String) async -> [ChartAnnotation] {
        guard let remoteLoader else { return annotations(account: account, symbol: symbol, period: period, adjustment: adjustment) }
        do {
            if let remote = try await remoteLoader(account, symbol, period, adjustment) {
                save(remote, account: account, symbol: symbol, period: period, adjustment: adjustment, syncRemote: false)
                return remote
            }
            return annotations(account: account, symbol: symbol, period: period, adjustment: adjustment)
        } catch {
            return annotations(account: account, symbol: symbol, period: period, adjustment: adjustment)
        }
    }

    func key(account: String, symbol: String, period: String, adjustment: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [account, symbol, period, adjustment])
        let suffix = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return prefix + suffix
    }

    func annotations(account: String, symbol: String, period: String, adjustment: String) -> [ChartAnnotation] {
        guard let data = defaults.data(forKey: key(account: account, symbol: symbol, period: period, adjustment: adjustment)) else { return [] }
        return (try? JSONDecoder().decode([ChartAnnotation].self, from: data)) ?? []
    }

    func save(_ annotations: [ChartAnnotation], account: String, symbol: String, period: String, adjustment: String, syncRemote: Bool = true) {
        let key = key(account: account, symbol: symbol, period: period, adjustment: adjustment)
        if annotations.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(annotations) {
            defaults.set(data, forKey: key)
        }
        if syncRemote {
            onLocalChange?(account, symbol, period, adjustment, annotations)
        }
    }

    func add(_ annotation: ChartAnnotation, account: String, symbol: String, period: String, adjustment: String) {
        var list = annotations(account: account, symbol: symbol, period: period, adjustment: adjustment)
        list.append(annotation)
        save(list, account: account, symbol: symbol, period: period, adjustment: adjustment)
    }

    func update(_ annotation: ChartAnnotation, account: String, symbol: String, period: String, adjustment: String) {
        var list = annotations(account: account, symbol: symbol, period: period, adjustment: adjustment)
        guard let index = list.firstIndex(where: { $0.id == annotation.id }) else { return }
        list[index] = annotation
        save(list, account: account, symbol: symbol, period: period, adjustment: adjustment)
    }

    func delete(id: UUID, account: String, symbol: String, period: String, adjustment: String) {
        var list = annotations(account: account, symbol: symbol, period: period, adjustment: adjustment)
        list.removeAll { $0.id == id }
        save(list, account: account, symbol: symbol, period: period, adjustment: adjustment)
    }

    func removeAll(for account: String) {
        let accountPrefix = prefix + "[\"" + account + "\","
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(accountPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    static func validPoint(_ point: AnnotationPoint) -> Bool {
        let pattern = #"^\d{4}-\d{2}-\d{2}(?:T.{1,30})?$"#
        guard point.price >= 0,
              point.time.range(of: pattern, options: .regularExpression) != nil else { return false }
        return true
    }

    static func shape(kind: AnnotationKind, start: AnnotationPoint, end: AnnotationPoint) -> ChartAnnotation? {
        guard validPoint(start), validPoint(end) else { return nil }
        let horizontal = start.time != end.time
        let vertical = start.price != end.price
        switch kind {
        case .rectangle:
            guard horizontal && vertical else { return nil }
        case .line:
            guard horizontal || vertical else { return nil }
        }
        return ChartAnnotation(kind: kind, start: start, end: end)
    }

    static func hit(shapes: [ChartAnnotation], selected: Int?, x: Double, y: Double,
                    project: (String, Double) -> CGPoint, tolerance: Double = 8) -> (index: Int, handle: (time: String, price: String)?)? {
        if let selected, selected < shapes.count {
            let current = shapes[selected]
            let handles: [(time: String, price: String)] = current.kind == .line
                ? [("start", "start"), ("end", "end")]
                : [("start", "start"), ("start", "end"), ("end", "start"), ("end", "end")]
            for handle in handles {
                let point = project(current.point(handle.time).time, current.point(handle.price).price)
                if hypot(x - Double(point.x), y - Double(point.y)) <= tolerance {
                    return (selected, handle)
                }
            }
        }
        for (index, shape) in shapes.enumerated().reversed() {
            let a = project(shape.start.time, shape.start.price)
            let b = project(shape.end.time, shape.end.price)
            guard a.x.isFinite && a.y.isFinite && b.x.isFinite && b.y.isFinite else { continue }
            if shape.kind == .rectangle {
                let minX = min(a.x, b.x) - CGFloat(tolerance)
                let maxX = max(a.x, b.x) + CGFloat(tolerance)
                let minY = min(a.y, b.y) - CGFloat(tolerance)
                let maxY = max(a.y, b.y) + CGFloat(tolerance)
                if CGFloat(x) >= minX && CGFloat(x) <= maxX && CGFloat(y) >= minY && CGFloat(y) <= maxY {
                    return (index, nil)
                }
            } else {
                let dx = Double(b.x - a.x)
                let dy = Double(b.y - a.y)
                let t = ((x - Double(a.x)) * dx + (y - Double(a.y)) * dy) / (dx * dx + dy * dy + 1e-10)
                let clamped = max(0, min(1, t))
                let distance = hypot(x - Double(a.x) - clamped * dx, y - Double(a.y) - clamped * dy)
                if distance <= tolerance { return (index, nil) }
            }
        }
        return nil
    }
}

private extension ChartAnnotation {
    func point(_ key: String) -> AnnotationPoint {
        key == "start" ? start : end
    }
}

private func hypot(_ a: Double, _ b: Double) -> Double {
    sqrt(a * a + b * b)
}

struct ChartAnnotationListView: View {
    let account: String
    let symbol: String
    let period: String
    let adjustment: String
    @State private var annotations: [ChartAnnotation] = []
    @State private var kind: AnnotationKind = .line
    @State private var startTime = ""
    @State private var startPrice = ""
    @State private var endTime = ""
    @State private var endPrice = ""
    @State private var message: String?

    var body: some View {
        ScrollView {
            FWSection {
                VStack(alignment: .leading, spacing: FWSpacing.md) {
                    SectionHeader(title: "图表标注", subtitle: "线段 / 矩形 · 按账户-证券-周期隔离存储")
                    addForm
                    Divider().opacity(0.5)
                    if annotations.isEmpty {
                        EmptyState(title: "还没有标注", detail: "在下方输入起点与终点，添加第一个标注。", systemImage: "pencil.and.outline")
                    } else {
                        VStack(alignment: .leading, spacing: FWSpacing.sm) {
                            ForEach(annotations) { annotation in
                                HStack(spacing: FWSpacing.md) {
                                    VStack(alignment: .leading, spacing: FWSpacing.xs) {
                                        Text(annotation.label).fwText(.body)
                                        Text(annotation.id.uuidString.prefix(8)).fwText(.caption).foregroundStyle(FWColors.quiet)
                                    }
                                    Spacer()
                                    DecisionCapture(symbol: symbol, origin: "图表标注",
                                        item: DecisionEvidence(text: annotation.label, source: .chart,
                                            key: "\(symbol)/\(period)/\(adjustment)/\(annotation.id.uuidString)",
                                            origin: "用户标注 · \(symbol) · \(period) · \(adjustment)",
                                            occurred: annotation.end.time, known: Date().ISO8601Format(), localOnly: true),
                                        title: "存入决策").disabled(MarketSymbol.isIndex(symbol))
                                    Button("删除", role: .destructive) { delete(annotation) }
                                        .buttonStyle(.fwSecondary)
                                        .controlSize(.small)
                                }
                                .padding(FWSpacing.sm)
                                .background(.quaternary.opacity(0.15), in: RoundedRectangle(cornerRadius: FWRadius.control))
                            }
                        }
                    }
                    if let message { StatusMessage(text: message) }
                }
            }
        }
        .task(id: "\(account)-\(symbol)-\(period)-\(adjustment)") { load() }
    }

    var addForm: some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            FWSegmentedControl(
                options: AnnotationKind.allCases.map { FWSegmentedOption(value: $0, label: $0.title) },
                selection: $kind
            )
            .frame(maxWidth: 360, alignment: .leading)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: FWSpacing.md), GridItem(.flexible())], spacing: FWSpacing.md) {
                FWField("起点时间") { fwInput("YYYY-MM-DD", text: $startTime).textFieldStyle(FWTextFieldStyle()) }
                FWField("起点价格") { fwInput("0.0000", text: $startPrice).textFieldStyle(FWTextFieldStyle()) }
                FWField("终点时间") { fwInput("YYYY-MM-DD", text: $endTime).textFieldStyle(FWTextFieldStyle()) }
                FWField("终点价格") { fwInput("0.0000", text: $endPrice).textFieldStyle(FWTextFieldStyle()) }
            }
            HStack {
                Button("添加标注") { add() }.buttonStyle(.fwPrimary)
                Button("清空当前视图标注") { clear() }.buttonStyle(.fwSecondary)
            }
        }
    }

    func load() {
        annotations = AnnotationStore.shared.annotations(account: account, symbol: symbol, period: period, adjustment: adjustment)
        Task { await refreshRemoteAnnotations() }
    }

    private func refreshRemoteAnnotations() async {
        let remote = await AnnotationStore.shared.pullAnnotations(account: account, symbol: symbol, period: period, adjustment: adjustment)
        if !remote.isEmpty, remote != annotations {
            annotations = remote
        }
    }

    func add() {
        let start = AnnotationPoint(time: startTime.trimmingCharacters(in: .whitespaces), price: Double(startPrice) ?? -1)
        let end = AnnotationPoint(time: endTime.trimmingCharacters(in: .whitespaces), price: Double(endPrice) ?? -1)
        guard let annotation = AnnotationStore.shape(kind: kind, start: start, end: end) else {
            message = "请输入有效的时间和价格（时间形如 2024-01-02，矩形需要不同时间与价格）。"
            return
        }
        AnnotationStore.shared.add(annotation, account: account, symbol: symbol, period: period, adjustment: adjustment)
        load()
        startTime = ""; startPrice = ""; endTime = ""; endPrice = ""
        message = "已添加 \(annotation.kind.title)。"
    }

    func delete(_ annotation: ChartAnnotation) {
        AnnotationStore.shared.delete(id: annotation.id, account: account, symbol: symbol, period: period, adjustment: adjustment)
        load()
        message = "已删除标注。"
    }

    func clear() {
        AnnotationStore.shared.save([], account: account, symbol: symbol, period: period, adjustment: adjustment)
        load()
        message = "已清空当前视图标注。"
    }
}
