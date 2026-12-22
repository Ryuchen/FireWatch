import SwiftUI

private let nodeWidth: CGFloat = 240
private let nodeHeight: CGFloat = 112

struct MindMapView: View {
    @ObservedObject var model: AppModel
    @State private var engine: MindGraphEngine?
    @State private var notes: [MindNote] = []
    @State private var editor = false
    @State private var editing: MindNote?
    @State private var title = ""
    @State private var kind = "thesis"
    @State private var noteStatus = "open"
    @State private var parent = ""
    @State private var error: String?
    @State private var status: String?

    var body: some View {
        HStack(alignment: .top, spacing: FWSpacing.xl) {
            VStack(alignment: .leading, spacing: FWSpacing.xl) {
                HStack(alignment: .firstTextBaseline) {
                    PageHeader(title: "选股脑图", subtitle: "自选 · 研究 · 假设 · 风险 · 验证")
                    Spacer()
                    if let engine {
                        HStack(spacing: FWSpacing.md) {
                            Text("\(Int(engine.camera.scale * 100))%").font(FWTypography.caption).monospacedDigit().frame(width: 48)
                            Button("", systemImage: "minus.magnifyingglass") { engine.camera.zoom(1 / 1.2, in: CGSize(width: 800, height: 600)) }
                            Button("", systemImage: "arrow.up.left.and.arrow.down.right") { engine.camera.reset() }
                            Button("", systemImage: "plus.magnifyingglass") { engine.camera.zoom(1.2, in: CGSize(width: 800, height: 600)) }
                            Button("适应画布", systemImage: "arrow.down.right.and.arrow.up.left") { fit(engine) }
                            Button("添加笔记", systemImage: "plus") { addNote() }.buttonStyle(FWPrimaryButtonStyle())
                        }
                    }
                }
                if let error { ErrorBanner(text: error) { rebuild() } }
                if let status { StatusMessage(text: status) }
                if let engine {
                    MindGraphCanvas(engine: engine, model: model, onNote: addNote(parent:))
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: FWRadius.card))
                        .overlay(RoundedRectangle(cornerRadius: FWRadius.card).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    GlassPanel { LoadingBlock(rows: 6) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if let engine {
                MindReaderPanel(engine: engine, model: model, onEdit: edit(note:), onFollowup: followup(node:))
                    .frame(width: FWLayout.rightColumnWidth)
            }
        }
        .onAppear { rebuild() }
        .onChange(of: model.activeAccountID) { _, _ in rebuild() }
        .onChange(of: model.messages.count) { _, _ in rebuild() }
        .sheet(isPresented: $editor) { noteEditor }
    }

    private var noteEditor: some View {
        VStack(alignment: .leading, spacing: FWSpacing.lg) {
            Text(editing == nil ? "添加研究笔记" : "编辑研究笔记").font(FWTypography.pageTitle)
            LabeledContent("关联标的") {
                Picker("关联标的", selection: $parent) {
                    ForEach(model.account.stocks) { Text($0.name).tag($0.symbol) }
                }.labelsHidden()
            }
            LabeledContent("类型") {
                Picker("类型", selection: $kind) {
                    Text("研究假设").tag("thesis")
                    Text("证据").tag("evidence")
                    Text("风险").tag("risk")
                    Text("验证事项").tag("check")
                }.labelsHidden()
            }
            LabeledContent("状态") {
                Picker("状态", selection: $noteStatus) {
                    Text("待复核").tag("open")
                    Text("已验证").tag("verified")
                    Text("已失效").tag("invalid")
                }.pickerStyle(.segmented)
            }
            LabeledContent("笔记") { TextEditor(text: $title).frame(height: 160).border(.quaternary) }
            HStack {
                Spacer()
                Button("取消") { editor = false }
                Button("保存", action: save).buttonStyle(FWPrimaryButtonStyle())
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || parent.isEmpty)
            }
        }
        .padding(FWSpacing.xxl)
        .frame(width: 520)
    }

    private func rebuild() {
        let engine = MindGraphEngine(accountID: model.activeAccountID)
        engine.restorePositions()
        engine.build(stocks: model.account.stocks, messages: model.messages, notes: notes)
        if engine.positions.isEmpty { engine.layout() }
        self.engine = engine
    }

    private func fit(_ engine: MindGraphEngine) {
        let points = engine.positions.values
        guard let minX = points.min(by: { $0.x < $1.x })?.x,
              let minY = points.min(by: { $0.y < $1.y })?.y,
              let maxX = points.max(by: { $0.x < $1.x })?.x,
              let maxY = points.max(by: { $0.y < $1.y })?.y else { return }
        let rect = CGRect(x: minX - nodeWidth / 2, y: minY - nodeHeight / 2,
                          width: maxX - minX + nodeWidth, height: maxY - minY + nodeHeight)
        engine.camera.fit(rect: rect, into: CGSize(width: 800, height: 600))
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

    private func followup(node: MindNode) {
        model.selected = .research
        model.messages.append(ChatMessage(role: .user, text: "继续验证：\(node.title)"))
        Task { await model.askResearch() }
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
    }

    private func restoreNotes() {
        let data = UserDefaults.standard.dictionary(forKey: "native-mind-notes")?[model.activeAccountID] as? Data
        notes = (data.flatMap { try? JSONDecoder().decode([MindNote].self, from: $0) }) ?? []
    }
}

struct MindGraphCanvas: View {
    @ObservedObject var engine: MindGraphEngine
    @ObservedObject var model: AppModel
    let onNote: (String) -> Void

    @State private var size: CGSize = .zero
    @State private var dragNode: String?
    @State private var dragStart: MindPoint?
    @State private var canvasDrag: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            ZStack {
                gridBackground
                edgesLayer
                nodesLayer
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(canvasPanGesture)
            .onAppear { size = geo.size }
            .onChange(of: geo.size) { _, new in size = new }
            .onTapGesture { engine.selected = nil }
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
            context.stroke(path, with: .color(.secondary.opacity(0.08)), lineWidth: 1)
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
                    with: .color(selected ? Color.accentColor.opacity(0.8) : .secondary.opacity(0.35)),
                    lineWidth: selected ? 2.5 : 1.5
                )
                let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                let text = Text(edge.label).font(.system(size: 10)).foregroundColor(.secondary)
                context.draw(text, at: mid)
            }
        }
    }

    private var nodesLayer: some View {
        ForEach(Array(engine.nodes.values)) { node in
            MindNodeCard(node: node, engine: engine, model: model, onNote: onNote)
                .position(worldToScreen(engine.positions[node.id] ?? MindPoint(x: 0, y: 0)))
                .gesture(nodeDragGesture(for: node))
                .onTapGesture { engine.selected = node.id }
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
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if dragNode == nil {
                    dragNode = node.id
                    dragStart = engine.positions[node.id]
                }
                guard let start = dragStart else { return }
                let delta = CGSize(width: value.translation.width - canvasDrag.width,
                                   height: value.translation.height - canvasDrag.height)
                let screen = CGPoint(x: start.x * engine.camera.scale + engine.camera.offset.width + delta.width,
                                     y: start.y * engine.camera.scale + engine.camera.offset.height + delta.height)
                engine.updatePosition(id: node.id, point: screenToWorld(screen))
                canvasDrag = value.translation
            }
            .onEnded { _ in
                engine.persistPositions()
                dragNode = nil
                dragStart = nil
                canvasDrag = .zero
            }
    }

    private func worldToScreen(_ point: MindPoint) -> CGPoint {
        CGPoint(x: point.x * engine.camera.scale + engine.camera.offset.width,
                y: point.y * engine.camera.scale + engine.camera.offset.height)
    }

    private func screenToWorld(_ point: CGPoint) -> MindPoint {
        MindPoint(x: (point.x - engine.camera.offset.width) / engine.camera.scale,
                  y: (point.y - engine.camera.offset.height) / engine.camera.scale)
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
                Image(systemName: node.kind.icon)
                    .foregroundStyle(node.kind.color)
                Text(node.kind.label)
                    .font(FWTypography.captionMedium)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Text(node.displayTitle)
                .font(FWTypography.bodySemibold)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(node.displaySubtitle)
                .font(FWTypography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(FWSpacing.md)
        .frame(width: nodeWidth, height: nodeHeight, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
                .fill(engine.selected == node.id ? node.kind.color.opacity(0.12) : Color(nsColor: .controlBackgroundColor).opacity(0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
                .stroke(engine.selected == node.id ? node.kind.color.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: engine.selected == node.id ? 2 : 1)
        )
        .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 4)
        .contextMenu {
            Button("从此追问") { followup() }
            if node.kind == .stock, let symbol = node.symbols.first {
                Button("添加笔记") { onNote(symbol) }
            } else {
                Button("添加关联笔记") { onNote(node.id) }
            }
        }
    }

    private func followup() {
        model.selected = .research
        model.messages.append(ChatMessage(role: .user, text: "继续验证：\(node.title)"))
        Task { await model.askResearch() }
    }
}

struct MindReaderPanel: View {
    @ObservedObject var engine: MindGraphEngine
    @ObservedObject var model: AppModel
    let onEdit: (MindNote) -> Void
    let onFollowup: (MindNode) -> Void

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: FWSpacing.lg) {
                SectionHeader(title: "节点详情")
                if let node = engine.selected.flatMap({ engine.nodes[$0] }) {
                    VStack(alignment: .leading, spacing: FWSpacing.md) {
                        HStack {
                            Image(systemName: node.kind.icon).foregroundStyle(node.kind.color)
                            Text(node.kind.label).font(FWTypography.captionMedium).foregroundStyle(.secondary)
                            Spacer()
                        }
                        Text(node.displayTitle).font(FWTypography.pageTitle).textSelection(.enabled)
                        if let summary = node.summary, !summary.isEmpty {
                            Text(summary).font(FWTypography.body).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        if node.symbols.count == 1 {
                            let symbol = node.symbols[0]
                            HStack {
                                Text(symbol).font(FWTypography.caption).foregroundStyle(.secondary)
                                QuoteValue(symbol: symbol, model: model)
                            }
                        } else if !node.symbols.isEmpty {
                            Text("\(node.symbols.count) 只标的").font(FWTypography.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: FWSpacing.md) {
                            Button("从此追问") { onFollowup(node) }
                            if let note = findNote(for: node) { Button("编辑笔记") { onEdit(note) } }
                        }
                        let related = engine.edges(connectedTo: node.id)
                        if !related.isEmpty {
                            Text("关联节点").font(FWTypography.cardTitle)
                            VStack(alignment: .leading, spacing: FWSpacing.sm) {
                                ForEach(related) { edge in
                                    let peerID = edge.from == node.id ? edge.to : edge.from
                                    if let peer = engine.nodes[peerID] {
                                        HStack {
                                            Image(systemName: peer.kind.icon).foregroundStyle(peer.kind.color)
                                            Text(peer.displayTitle).lineLimit(1)
                                            Spacer()
                                            Text(edge.label).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                } else {
                    EmptyState(title: "选择节点", detail: "点击脑图上的卡片查看详情、追问或编辑笔记。", systemImage: "cursorarrow.click")
                }
                Spacer()
            }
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
