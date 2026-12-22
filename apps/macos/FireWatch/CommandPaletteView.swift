import SwiftUI

struct CommandPaletteView: View {
    @ObservedObject var model: AppModel
    @Binding var isPresented: Bool
    @State private var query = ""
    @State private var selection = 0
    var openStock: (String) -> Void
    var switchSection: (WorkspaceSection) -> Void

    struct Command: Identifiable {
        let id = UUID()
        let title: String
        let subtitle: String
        let icon: String
        let action: () -> Void
    }

    var commands: [Command] {
        let term = query.trimmingCharacters(in: .whitespaces).lowercased()
        var result: [Command] = []

        let sections = WorkspaceSection.allCases.filter { section in
            term.isEmpty || section.title.lowercased().contains(term)
        }
        for section in sections {
            result.append(Command(title: section.title, subtitle: "工作台", icon: section.icon) {
                dismiss { switchSection(section) }
            })
        }

        let stocks = model.account.stocks.filter { stock in
            term.isEmpty || stock.symbol.lowercased().contains(term)
                || stock.name.lowercased().contains(term)
                || displayTicker(stock.symbol).lowercased().contains(term)
        }
        for stock in stocks {
            result.append(Command(title: stock.name, subtitle: displayTicker(stock.symbol), icon: "chart.line.uptrend.xyaxis") {
                dismiss { openStock(stock.symbol) }
            })
        }

        if !term.isEmpty, !model.account.stocks.contains(where: { $0.symbol.lowercased() == term }) {
            result.append(Command(title: "查看 \(term.uppercased())", subtitle: "直接打开证券详情", icon: "magnifyingglass") {
                dismiss { openStock(term.uppercased()) }
            })
        }

        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: FWSpacing.md) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary)
                TextField("搜索页面、自选证券或输入代码…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focusedValue(\.commandPaletteQuery, $query)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).padding(4).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                }
            }
            .padding(FWSpacing.lg)
            Divider().opacity(0.5)
            if commands.isEmpty {
                EmptyState(title: "没有匹配结果", detail: "可输入证券代码直接查看。", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(commands.enumerated()), id: \.offset) { index, command in
                                CommandRow(command: command, selected: selection == index)
                                    .id(index)
                                    .contentShape(Rectangle())
                                    .onHover { if $0 { selection = index } }
                                    .onTapGesture { command.action() }
                            }
                        }
                        .padding(.vertical, FWSpacing.sm)
                    }
                    .onChange(of: selection) { _, index in
                        withAnimation { proxy.scrollTo(index, anchor: .center) }
                    }
                }
            }
            Divider().opacity(0.5)
            HStack(spacing: FWSpacing.md) {
                Label("选择", systemImage: "return").font(.caption).foregroundStyle(.secondary)
                Label("上/下", systemImage: "arrow.up.arrow.down").font(.caption).foregroundStyle(.secondary)
                Label("关闭", systemImage: "escape").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("\(commands.count) 个结果").font(.caption).foregroundStyle(.secondary)
            }
            .padding(FWSpacing.md)
        }
        .frame(width: 680, height: 480)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: FWRadius.sheet, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.sheet, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.15), radius: 40, x: 0, y: 16)
        .onAppear { selection = 0 }
        .onChange(of: query) { _, _ in selection = 0 }
        .onKeyPress(.upArrow) { moveSelection(by: -1); return .handled }
        .onKeyPress(.downArrow) { moveSelection(by: 1); return .handled }
        .onKeyPress(.return) { runSelected(); return .handled }
        .onKeyPress(.escape) { isPresented = false; return .handled }
    }

    func moveSelection(by delta: Int) {
        guard !commands.isEmpty else { return }
        selection = (selection + delta + commands.count) % commands.count
    }

    func runSelected() {
        guard commands.indices.contains(selection) else { return }
        commands[selection].action()
    }

    func dismiss(after: @escaping () -> Void) {
        isPresented = false
        after()
    }

    func displayTicker(_ symbol: String) -> String {
        symbol.replacingOccurrences(of: "sh", with: "").replacingOccurrences(of: "sz", with: "").replacingOccurrences(of: "bj", with: "")
    }
}

struct CommandRow: View {
    let command: CommandPaletteView.Command
    let selected: Bool

    var body: some View {
        HStack(spacing: FWSpacing.md) {
            Image(systemName: command.icon)
                .frame(width: 24, alignment: .center)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                Text(command.title).font(.callout.weight(.semibold))
                Text(command.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if selected {
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tint)
            }
        }
        .padding(.horizontal, FWSpacing.lg)
        .padding(.vertical, FWSpacing.md)
        .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
        .contentShape(Rectangle())
    }
}

private struct CommandPaletteQueryKey: FocusedValueKey {
    typealias Value = Binding<String>
}

extension FocusedValues {
    var commandPaletteQuery: Binding<String>? {
        get { self[CommandPaletteQueryKey.self] }
        set { self[CommandPaletteQueryKey.self] = newValue }
    }
}
