import SwiftUI

private let nodeWidth = MindGraphEngine.cardSize.width
private let nodeHeight = MindGraphEngine.cardSize.height

struct MindMapView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var decisions: DecisionStore
    @State private var engine: MindGraphEngine?
    @State private var notes: [MindNote] = []
    @State private var editor = false
    @FocusState private var addFocused: Bool
    @State private var editing: MindNote?
    @State private var title = ""
    @State private var kind = "thesis"
    @State private var noteStatus = "open"
    @State private var parent = ""
    @State private var error: String?
    @State private var status: String?
    @State private var canvasSize: CGSize = .zero
    @State private var didInitialFit = false

    var body: some View {
        FWPage(
            title: "选股脑图",
            subtitle: "自选 · 研究 · 假设 · 风险 · 验证",
            scrolls: false,
            trailing: {
                if let engine {
                    HStack(spacing: FWSpacing.sm) {
                        MindZoomControls(engine: engine, size: canvasSize)
                        Button("适应画布") { fit(engine) }.buttonStyle(.fwSecondary)
                        Button("添加笔记") { addNote() }.buttonStyle(.fwPrimary).focused($addFocused)
                    }
                }
            },
            bar: {
                if let error { ErrorBanner(text: error) { rebuild() } }
                if let status { StatusMessage(text: status) }
            },
            content: {
                HStack(alignment: .top, spacing: FWSpacing.lg) {
                    if let engine {
                        MindGraphCanvas(engine: engine, model: model, onNote: addNote(parent:), onSizeChange: handleCanvasSize)
                            .background(FWColors.canvas, in: RoundedRectangle(cornerRadius: FWRadius.card))
                            .overlay(RoundedRectangle(cornerRadius: FWRadius.card).stroke(FWColors.border, lineWidth: 1))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        MindReaderPanel(engine: engine, model: model, onEdit: edit(note:))
                            .frame(width: FWLayout.rightColumnWidth).frame(maxHeight: .infinity, alignment: .top)
                    } else {
                        FWSection { LoadingBlock(rows: 6) }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        )
        .onAppear { restoreNotes(); rebuild() }
        .onChange(of: model.activeAccountID) { _, _ in restoreNotes(); rebuild() }
        .onChange(of: model.mindNotesRevision) { _, _ in restoreNotes(); rebuild() }
        .onChange(of: model.messages.count) { _, _ in rebuild() }
        .onChange(of: decisions.files.map(\.ref)) { rebuild() }
        .onChange(of: engine?.positions.count ?? 0) { _, count in if count > 0, !didInitialFit { handleCanvasSize(canvasSize) } }
        .sheet(isPresented: $editor, onDismiss: { if editing == nil { addFocused = true } }) { noteEditor }
    }

    private var noteEditor: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            FWDialogHeader(title: editing == nil ? "添加研究笔记" : "编辑研究笔记", subtitle: "记录可追溯的假设、证据、风险与验证事项")
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                FWField("关联标的") {
                    FWDropdown(
                        selection: $parent,
                        options: model.account.stocks.map { FWDropdownOption(value: $0.symbol, label: $0.name) },
                        placeholder: "选择关联标的",
                        fillWidth: true
                    )
                }
                FWField("类型") {
                    FWDropdown(
                        selection: $kind,
                        options: [FWDropdownOption(value: "thesis", label: "研究假设"), FWDropdownOption(value: "evidence", label: "证据"), FWDropdownOption(value: "risk", label: "风险"), FWDropdownOption(value: "check", label: "验证事项")],
                        fillWidth: true
                    )
                }
                FWField("状态") {
                    FWSegmentedControl(
                        options: [FWSegmentedOption(value: "open", label: "待复核"), FWSegmentedOption(value: "verified", label: "已验证"), FWSegmentedOption(value: "invalid", label: "已失效")],
                        selection: $noteStatus
                    )
                }
                FWField("笔记") { TextEditor(text: $title).fwEditorBox(minHeight: 140) }
            }
            HStack {
                Spacer()
                Button("取消") { editor = false }.buttonStyle(.fwSecondary)
                Button("保存", action: save).buttonStyle(.fwPrimary)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || parent.isEmpty)
            }
        }
        .fwDialog()
    }

    private func handleCanvasSize(_ newSize: CGSize) {
        canvasSize = newSize
        if !didInitialFit, newSize.width > 100, newSize.height > 100, let engine, !engine.positions.isEmpty {
            didInitialFit = true
            if engine.edges.isEmpty { engine.layout(size: newSize) }
            fit(engine)
        }
    }

    private func rebuild() {
        let engine = MindGraphEngine(accountID: model.activeAccountID)
        engine.restorePositions()
        engine.build(stocks: model.account.stocks, messages: model.messages, notes: notes, decisions: decisions.files)
        if let key = model.focusMindNode {
            if engine.nodes[key] != nil { engine.selected = key }
            else { error = "原节点无法定位，决策中的快照仍然保留。" }
            model.focusMindNode = nil
        }
        if engine.positions.isEmpty { engine.layout() }
        self.engine = engine
        didInitialFit = false
        handleCanvasSize(canvasSize)
    }

    private func fit(_ engine: MindGraphEngine) {
        let points = engine.positions.values
        guard let minX = points.min(by: { $0.x < $1.x })?.x,
              let minY = points.min(by: { $0.y < $1.y })?.y,
              let maxX = points.max(by: { $0.x < $1.x })?.x,
              let maxY = points.max(by: { $0.y < $1.y })?.y else { return }
        let rect = CGRect(x: minX - nodeWidth / 2, y: minY - nodeHeight / 2,
                          width: maxX - minX + nodeWidth, height: maxY - minY + nodeHeight)
        engine.camera.fit(rect: rect, into: canvasSize, padding: FWSpacing.xxl)
        if engine.camera.scale > 1.0 {
            engine.camera.scale = 1.0
            engine.camera.offset = CGSize(width: canvasSize.width / 2 - (minX + maxX) / 2,
                                          height: canvasSize.height / 2 - (minY + maxY) / 2)
        }
    }

    private func addNote(parent: String = "") {
        editing = nil
        self.parent = parent.isEmpty ? model.account.stocks.first?.symbol ?? "" : parent
        title = ""
        kind = "thesis"
        noteStatus = "open"
        editor = true
    }

    private func edit(note: MindNote) {
        editing = note
        parent = note.parent
        title = note.title
        kind = note.kind
        noteStatus = note.status
        editor = true
    }

    private func save() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !parent.isEmpty else { return }
        if var note = editing, let index = notes.firstIndex(of: note) {
            note.parent = parent
            note.title = trimmed
            note.kind = kind
            note.status = noteStatus
            notes[index] = note
        } else {
            notes.append(MindNote(parent: parent, kind: kind, title: trimmed, status: noteStatus))
        }
        persistNotes()
        editor = false
        status = "笔记已保存。"
        rebuild()
    }

    private func persistNotes() {
        guard let data = try? JSONEncoder().encode(notes) else { return }
        var all = UserDefaults.standard.dictionary(forKey: "native-mind-notes") ?? [:]
        all[model.activeAccountID] = data
        UserDefaults.standard.set(all, forKey: "native-mind-notes")
        model.scheduleMindNotesUpload(notes)
    }

    private func restoreNotes() {
        let data = UserDefaults.standard.dictionary(forKey: "native-mind-notes")?[model.activeAccountID] as? Data
        notes = (data.flatMap { try? JSONDecoder().decode([MindNote].self, from: $0) }) ?? []
    }
}

private struct MindZoomControls: View {
    @ObservedObject var engine: MindGraphEngine
    let size: CGSize

    var body: some View {
        Text("\(Int((engine.camera.scale * 100).rounded()))%")
            .fwText(.caption).monospacedDigit().foregroundStyle(FWColors.quiet)
            .frame(width: 44, alignment: .trailing)
        Button("缩小") { engine.camera.zoom(1 / 1.2, in: size) }.buttonStyle(.fwSecondary)
        Button("重置") { engine.camera.zoom(1 / engine.camera.scale, in: size) }.buttonStyle(.fwSecondary)
            .help("恢复到 100%")
        Button("放大") { engine.camera.zoom(1.2, in: size) }.buttonStyle(.fwSecondary)
    }
}

struct MindGraphCanvas: View {
    @ObservedObject var engine: MindGraphEngine
    @ObservedObject var model: AppModel
    let onNote: (String) -> Void
    var onSizeChange: (CGSize) -> Void = { _ in }

    @State private var dragStart: MindPoint?
    @State private var canvasDrag: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            ZStack {
                gridBackground
                    .contentShape(Rectangle())
                    .gesture(canvasPanGesture)
                    .onTapGesture { engine.selected = nil }
                edgesLayer.allowsHitTesting(false)
                nodesLayer
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipShape(Rectangle())
            .onChange(of: geo.size, initial: true) { _, new in onSizeChange(new) }
        }
    }

    private var gridBackground: some View {
        Canvas { context, size in
            let step = max(8, engine.camera.scale * 24)
            let offset = engine.camera.offset
            let startX = fmod(offset.width, step)
            let startY = fmod(offset.height, step)
            var path = Path()
            var x = startX
            while x < size.width {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                x += step
            }
            var y = startY
            while y < size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += step
            }
            context.stroke(path, with: .color(FWColors.border.opacity(0.5)), lineWidth: 1)
        }
    }

    private var edgesLayer: some View {
        Canvas { context, size in
            for edge in engine.edges {
                guard let from = engine.positions[edge.from], let to = engine.positions[edge.to] else { continue }
                let start = worldToScreen(MindPoint(x: from.x, y: from.y))
                let end = worldToScreen(MindPoint(x: to.x, y: to.y))
                let selected = engine.selected == edge.from || engine.selected == edge.to
                context.stroke(
                    Path { path in
                        path.move(to: start)
                        path.addCurve(to: end, control1: CGPoint(x: start.x, y: start.y + (end.y - start.y) * 0.3),
                                      control2: CGPoint(x: end.x, y: end.y - (end.y - start.y) * 0.3))
                    },
                    with: .color(selected ? FWColors.accentText : FWColors.quiet.opacity(0.5)),
                    lineWidth: selected ? 2.5 : 1.5
                )
                let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                let text = Text(edge.label).font(FWTypography.detail.font).foregroundColor(FWColors.quiet)
                context.draw(text, at: mid)
            }
        }
    }

    private var nodesLayer: some View {
        ForEach(Array(engine.nodes.values)) { node in
            Button { engine.selected = node.id } label: {
                MindNodeCard(node: node, engine: engine, model: model, onNote: onNote)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(engine.selected == node.id ? .isSelected : [])
            .highPriorityGesture(nodeDragGesture(for: node))
            .scaleEffect(engine.camera.scale)
            .position(worldToScreen(engine.positions[node.id] ?? MindPoint(x: 0, y: 0)))
        }
    }

    private var canvasPanGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let delta = CGSize(width: value.translation.width - canvasDrag.width,
                                   height: value.translation.height - canvasDrag.height)
                engine.camera.move(by: delta)
                canvasDrag = value.translation
            }
            .onEnded { _ in canvasDrag = .zero }
    }

    private func nodeDragGesture(for node: MindNode) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                if dragStart == nil { dragStart = engine.positions[node.id] }
                guard let start = dragStart else { return }
                let point = engine.camera.dragged(from: start, translation: value.translation)
                engine.updatePosition(id: node.id, point: point)
            }
            .onEnded { _ in
                engine.persistPositions()
                dragStart = nil
            }
    }

    private func worldToScreen(_ point: MindPoint) -> CGPoint {
        CGPoint(x: point.x * engine.camera.scale + engine.camera.offset.width,
                y: point.y * engine.camera.scale + engine.camera.offset.height)
    }
}

struct MindNodeCard: View {
    let node: MindNode
    @ObservedObject var engine: MindGraphEngine
    @ObservedObject var model: AppModel
    let onNote: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: FWSpacing.sm) {
            HStack(spacing: FWSpacing.sm) {
                FWIcon(node.kind.icon).accessibilityHidden(true)
                    .foregroundStyle(node.kind.color)
                Text(node.kind.label)
                    .fwText(.label)
                    .foregroundStyle(FWColors.quiet)
                Spacer()
            }
            Text(node.displayTitle)
                .fwText(.cardTitle)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(node.displaySubtitle)
                .fwText(.detail)
                .foregroundStyle(FWColors.quiet)
                .lineLimit(1)
        }
        .padding(FWSpacing.md)
        .frame(width: nodeWidth, height: nodeHeight, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
                .fill(engine.selected == node.id ? FWColors.accentDim : FWColors.canvas)
        )
        .overlay(
            RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
                .stroke(engine.selected == node.id ? FWColors.accent : FWColors.lighterBorder, lineWidth: engine.selected == node.id ? 2 : 1)
        )
        .contextMenu {
            if model.canFollowup(node) { Button("从此追问") { model.followup(node) } }
            if node.kind == .stock, let symbol = node.symbols.first {
                Button("添加笔记") { onNote(symbol) }
            } else {
                Button("添加关联笔记") { onNote(node.id) }
            }
        }
    }

}

private extension AppModel {
    func canFollowup(_ node: MindNode) -> Bool {
        guard node.decision == nil else { return false }
        let parts = node.id.split(separator: ":")
        guard let kind = parts.first, kind == "run" || kind == "excerpt", parts.count > 1 else { return true }
        guard let message = messages.first(where: { $0.id.uuidString == parts[1] }) else { return false }
        return message.localOnly != true && message.completed != ""
    }

    func followup(_ node: MindNode) {
        guard canFollowup(node), !researchBusy else { return }
        assistantOpen = true
        messages.append(ChatMessage(role: .user, text: "继续验证：\(node.title)"))
        Task { await askResearch() }
    }
}

struct MindReaderPanel: View {
    @ObservedObject var engine: MindGraphEngine
    @ObservedObject var model: AppModel
    let onEdit: (MindNote) -> Void

    var body: some View {
        FWSection {
            VStack(alignment: .leading, spacing: FWSpacing.md) {
                SectionHeader(title: "节点详情")
                ScrollView {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        if let node = engine.selected.flatMap({ engine.nodes[$0] }) {
                            HStack {
                                FWIcon(node.kind.icon).accessibilityHidden(true).foregroundStyle(node.kind.color)
                                Text(node.kind.label).fwText(.label).foregroundStyle(FWColors.muted)
                                Spacer()
                            }
                            Text(node.displayTitle).fwText(.sectionTitle).foregroundStyle(FWColors.ink).textSelection(.enabled)
                            if let summary = node.summary, !summary.isEmpty {
                                Text(summary).fwText(.body).foregroundStyle(FWColors.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                            if node.symbols.count == 1 {
                                let symbol = node.symbols[0]
                                HStack {
                                    Text(symbol).fwText(.caption).foregroundStyle(FWColors.quiet)
                                    QuoteValue(symbol: symbol, model: model)
                                }
                            } else if !node.symbols.isEmpty {
                                Text("\(node.symbols.count) 只标的").fwText(.detail).foregroundStyle(FWColors.quiet)
                            }
                            if let ref = node.decision {
                                Button("查看决策 \(ref.title)") { model.openDecision(ref) }.buttonStyle(.fwSecondary)
                            } else {
                                DecisionCapture(symbol: node.symbols.first ?? node.parent ?? "", origin: "选股脑图",
                                    item: DecisionEvidence(kind: node.kind == .risk ? .counter : .gap, text: node.title,
                                        source: .mind, key: node.id, origin: node.kind.label), title: "存入决策")
                            }
                            HStack(spacing: FWSpacing.sm) {
                                if model.canFollowup(node) {
                                    Button("从此追问") { model.followup(node) }.buttonStyle(.fwPrimary)
                                }
                                if let note = findNote(for: node) { Button("编辑笔记") { onEdit(note) }.buttonStyle(.fwSecondary) }
                            }
                            let related = engine.edges(connectedTo: node.id)
                            if !related.isEmpty {
                                Text("关联节点").fwText(.cardTitle).foregroundStyle(FWColors.ink)
                                VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                    ForEach(related) { edge in
                                        let peerID = edge.from == node.id ? edge.to : edge.from
                                        if let peer = engine.nodes[peerID] {
                                            HStack(spacing: FWSpacing.sm) {
                                                Text(peer.displayTitle).fwText(.body).foregroundStyle(FWColors.ink).lineLimit(1)
                                                Spacer()
                                                Text(edge.label).fwText(.detail).foregroundStyle(FWColors.quiet)
                                            }
                                        }
                                    }
                                }
                            }
                        } else {
                            EmptyState(title: "选择节点", detail: "点击脑图上的卡片查看详情、追问或编辑笔记。", systemImage: "cursorarrow.click")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func findNote(for node: MindNode) -> MindNote? {
        guard let data = UserDefaults.standard.dictionary(forKey: "native-mind-notes")?[model.activeAccountID] as? Data,
              let notes = try? JSONDecoder().decode([MindNote].self, from: data) else { return nil }
        return notes.first { $0.id.uuidString == node.id }
    }
}

struct MindNote: Codable, Identifiable, Equatable {
    var id = UUID()
    var parent: String
    var kind: String
    var title: String
    var status = "open"
}
