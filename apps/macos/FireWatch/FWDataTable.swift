import SwiftUI

// MARK: - Column model

enum FWTableAlignment {
    case leading, center, trailing

    var horizontal: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var text: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var swiftUI: Alignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

enum FWTableColumnWidth {
    case fixed(CGFloat)
    case flex(min: CGFloat, weight: CGFloat = 1)
}

struct FWTableColumnSpec: Identifiable {
    let id: String
    let title: String
    let width: FWTableColumnWidth
    let alignment: FWTableAlignment
}

/// Pure column-width resolution shared with tests: fixed columns keep their width,
/// flex columns first receive their minimum, then split the remaining space by weight.
/// When the sum of fixed and minimum widths exceeds the available width, columns keep
/// their minimums so the table scrolls horizontally instead of squeezing (Web `overflow-x: auto`).
/// Converging hysteresis for measured table container width: ignores sub-point jitter so
/// width-dependent layout never oscillates across view updates.
func nextTableContainerWidth(previous: CGFloat, candidate: CGFloat) -> CGFloat {
    guard candidate.isFinite, candidate >= 0 else { return previous }
    if abs(candidate - previous) < 1.0 { return previous }
    return candidate.rounded(.down)
}

func resolveTableColumnWidths(specs: [FWTableColumnSpec], availableWidth: CGFloat) -> [CGFloat] {
    var widths: [CGFloat] = []
    var reserved: CGFloat = 0
    for spec in specs {
        switch spec.width {
        case .fixed(let value):
            widths.append(value)
            reserved += value
        case .flex(let min, _):
            widths.append(min)
            reserved += min
        }
    }
    let flexSpecs = specs.enumerated().filter { _, spec in
        if case .flex = spec.width { return true }
        return false
    }
    guard !flexSpecs.isEmpty else { return widths }
    let remaining = max(0, availableWidth - reserved)
    let totalWeight = flexSpecs.reduce(CGFloat(0)) { $0 + $1.element.flexWeight }
    guard totalWeight > 0 else { return widths }
    for (index, spec) in flexSpecs {
        widths[index] += remaining * spec.flexWeight / totalWeight
    }
    return widths
}

/// Minimum table width in points: sum of fixed widths and flex minimums. Drives horizontal scrolling.
func tableMinimumWidth(specs: [FWTableColumnSpec]) -> CGFloat {
    specs.reduce(CGFloat(0)) { total, spec in
        switch spec.width {
        case .fixed(let value): return total + value
        case .flex(let min, _): return total + min
        }
    }
}

extension FWTableColumnSpec {
    var flexWeight: CGFloat {
        if case .flex(_, let weight) = width { return weight }
        return 0
    }
}

// MARK: - Sort model (mirrors apps/web/src/table-sort.js)

enum FWTableSortType {
    case text, number, date

    /// Web default first direction: text sorts ascending first, number/date descending first.
    var firstAscending: Bool { self == .text }
}

enum FWTableSortValue {
    case text(String)
    case number(Double)
    case none
}

/// Missing values always sort last in both directions (Web compareSortValues does not
/// multiply the missing-value result by the direction sign). Equal values keep original order.
func compareTableSortValues(_ a: FWTableSortValue, _ b: FWTableSortValue, ascending: Bool) -> ComparisonResult {
    switch (a, b) {
    case (.none, .none):
        return .orderedSame
    case (.none, _):
        return .orderedDescending
    case (_, .none):
        return .orderedAscending
    case (.text(let x), .text(let y)):
        let order = x.localizedStandardCompare(y)
        return ascending ? order : flipped(order)
    case (.number(let x), .number(let y)):
        if x == y { return .orderedSame }
        let order = x < y ? ComparisonResult.orderedAscending : .orderedDescending
        return ascending ? order : flipped(order)
    case (.text, .number), (.number, .text):
        return .orderedSame
    }
}

private func flipped(_ result: ComparisonResult) -> ComparisonResult {
    switch result {
    case .orderedAscending: return .orderedDescending
    case .orderedDescending: return .orderedAscending
    case .orderedSame: return .orderedSame
    }
}

/// Three-state sort cycle: first click uses the column's default direction, second click
/// flips it, third click clears sorting back to the original order.
func nextTableSortState(currentKey: String?, currentAscending: Bool, column: FWTableColumnSpec, sortType: FWTableSortType) -> (key: String?, ascending: Bool) {
    let first = sortType.firstAscending
    if currentKey != column.id { return (column.id, first) }
    if currentAscending == first { return (column.id, !first) }
    return (nil, true)
}

/// Sort arrow opacities per Web table-sort.css: the inactive direction triangle is dimmed to 0.2.
func sortArrowOpacities(sortKey: String?, currentColumnKey: String?, ascending: Bool) -> (up: Double, down: Double, active: Bool) {
    guard sortKey == currentColumnKey else { return (1.0, 1.0, false) }
    return ascending ? (1.0, 0.2, true) : (0.2, 1.0, true)
}

/// Stable sort preserving original order for equal values.
func sortedTableRows<Row>(_ rows: [Row], sortKey: String?, ascending: Bool, value: (Row) -> FWTableSortValue) -> [Row] {
    guard sortKey != nil else { return rows }
    return rows.enumerated().sorted { lhs, rhs in
        let result = compareTableSortValues(value(lhs.element), value(rhs.element), ascending: ascending)
        if result != .orderedSame { return result == .orderedAscending }
        return lhs.offset < rhs.offset
    }.map(\.element)
}

// MARK: - Column builder

struct FWTableColumn<Row> {
    let id: String
    let title: String
    let width: FWTableColumnWidth
    let alignment: FWTableAlignment
    var sortType: FWTableSortType?
    var sortValue: ((Row) -> FWTableSortValue)?
    let builder: (Row) -> AnyView

    init(id: String, title: String, width: FWTableColumnWidth = .flex(min: 120),
         alignment: FWTableAlignment = .leading, sortType: FWTableSortType? = nil,
         sortValue: ((Row) -> FWTableSortValue)? = nil,
         builder: @escaping (Row) -> AnyView) {
        self.id = id
        self.title = title
        self.width = width
        self.alignment = alignment
        self.sortType = sortType
        self.sortValue = sortValue
        self.builder = builder
    }
}

extension FWTableColumn {
    static func text(_ id: String, _ title: String, width: FWTableColumnWidth = .flex(min: 120),
                     alignment: FWTableAlignment = .leading, sortType: FWTableSortType? = nil,
                     sortValue: ((Row) -> FWTableSortValue)? = nil,
                     _ text: @escaping (Row) -> String) -> FWTableColumn<Row> {
        FWTableColumn(id: id, title: title, width: width, alignment: alignment, sortType: sortType, sortValue: sortValue) { row in
            AnyView(Text(text(row)).font(FWTypography.body).foregroundStyle(FWColors.ink).lineLimit(1))
        }
    }

    static func number(_ id: String, _ title: String, width: FWTableColumnWidth = .flex(min: 90),
                       alignment: FWTableAlignment = .trailing, sortType: FWTableSortType? = nil,
                       sortValue: ((Row) -> FWTableSortValue)? = nil,
                       _ text: @escaping (Row) -> String) -> FWTableColumn<Row> {
        FWTableColumn(id: id, title: title, width: width, alignment: alignment, sortType: sortType, sortValue: sortValue) { row in
            AnyView(Text(text(row)).font(FWTypography.body).monospacedDigit().foregroundStyle(FWColors.ink).lineLimit(1))
        }
    }

    /// Signed numeric column: positive values render in `up` red, negative in `down` green (Web data-sign rules).
    static func signed(_ id: String, _ title: String, width: FWTableColumnWidth = .flex(min: 90),
                       alignment: FWTableAlignment = .trailing, sortType: FWTableSortType? = nil,
                       _ text: @escaping (Row) -> String, sign: @escaping (Row) -> Double?) -> FWTableColumn<Row> {
        FWTableColumn(id: id, title: title, width: width, alignment: alignment, sortType: sortType,
                      sortValue: { row in
                          guard let value = sign(row), value.isFinite else { return .none }
                          return .number(value)
                      }) { row in
            let tone: Color
            if let value = sign(row), value.isFinite {
                tone = value > 0 ? FWColors.up : value < 0 ? FWColors.down : FWColors.ink
            } else {
                tone = FWColors.quiet
            }
            return AnyView(Text(text(row)).font(FWTypography.body).monospacedDigit().foregroundStyle(tone).lineLimit(1))
        }
    }

    /// Two-line entity column: primary title plus muted subtitle (Web `tbody th small`).
    static func entity(_ id: String, _ title: String, width: FWTableColumnWidth = .flex(min: 160),
                       alignment: FWTableAlignment = .leading, sortType: FWTableSortType? = nil,
                       sortValue: ((Row) -> FWTableSortValue)? = nil,
                       _ primary: @escaping (Row) -> String, _ secondary: @escaping (Row) -> String) -> FWTableColumn<Row> {
        FWTableColumn(id: id, title: title, width: width, alignment: alignment, sortType: sortType, sortValue: sortValue) { row in
            AnyView(VStack(alignment: .leading, spacing: FWSpacing.xxs) {
                Text(primary(row)).font(FWTypography.bodySemibold).foregroundStyle(FWColors.ink).lineLimit(1)
                Text(secondary(row)).font(.system(size: 11)).foregroundStyle(FWColors.muted).lineLimit(1)
            })
        }
    }
}

// MARK: - JSON-backed table helpers

struct FWTableJSONRow: Identifiable {
    let id: String
    let fields: [String: JSONValue]
}

func fwJSONRows(_ values: [JSONValue]) -> [FWTableJSONRow] {
    values.enumerated().map { FWTableJSONRow(id: "\($0.offset)", fields: $0.element.objectValue ?? [:]) }
}

func fwJSONTableColumns(_ specs: [(key: String, title: String, numeric: Bool, signed: Bool)]) -> [FWTableColumn<FWTableJSONRow>] {
    specs.map { spec in
        FWTableColumn(id: spec.key, title: spec.title, width: .flex(min: 90), alignment: spec.numeric ? .trailing : .leading) { row in
            let value = row.fields[spec.key]
            let text = RecordText.value(value, key: spec.key)
            if spec.signed, let number = value?.doubleValue, number.isFinite {
                let tone = number > 0 ? FWColors.up : number < 0 ? FWColors.down : FWColors.ink
                return AnyView(Text(text).font(FWTypography.body).monospacedDigit().foregroundStyle(tone).lineLimit(1))
            }
            if spec.numeric {
                return AnyView(Text(text).font(FWTypography.body).monospacedDigit().foregroundStyle(FWColors.ink).lineLimit(1))
            }
            return AnyView(Text(text).font(FWTypography.body).foregroundStyle(FWColors.ink).lineLimit(1))
        }
    }
}

// MARK: - Sort arrows (Web table-sort.css double triangle)

private struct FWTableTriangle: Shape {
    let pointsUp: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if pointsUp {
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            path.move(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        }
        path.closeSubpath()
        return path
    }
}

private struct FWTableSortArrows: View {
    let active: Bool
    let ascending: Bool

    var body: some View {
        let opacities = sortArrowOpacities(sortKey: active ? "active" : nil, currentColumnKey: "active", ascending: ascending)
        VStack(spacing: FWSpacing.xxs) {
            FWTableTriangle(pointsUp: true)
                .fill(active ? FWColors.accentText : FWColors.quiet)
                .opacity(opacities.up)
                .frame(width: 7, height: 4)
            FWTableTriangle(pointsUp: false)
                .fill(active ? FWColors.accentText : FWColors.quiet)
                .opacity(opacities.down)
                .frame(width: 7, height: 4)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - FWDataTable

/// Shared native table matching the Web table system pixel-for-pixel:
/// panel surface with 1px border and 8px continuous corners, inset header row with
/// semibold muted text and 0.24 tracking, 8x12 padded data rows separated by 1px borders
/// (last row borderless), full-row hover in `FWColors.hover`, and three-state header
/// sorting replicating apps/web/src/table-sort.js.
struct FWDataTable<Row: Identifiable>: View {
    let columns: [FWTableColumn<Row>]
    let rows: [Row]
    var emptyText: String = "暂无数据"
    var loading: Bool = false
    var maxHeight: CGFloat? = nil
    var expandsVertically: Bool = false
    var onRowTap: ((Row) -> Void)? = nil
    var initialSortKey: String? = nil
    var onSortChange: ((String?, Bool) -> Void)? = nil

    @State private var sortKey: String?
    @State private var sortAscending: Bool
    @State private var hoveredRowID: Row.ID?
    @State private var containerWidth: CGFloat = 0

    init(columns: [FWTableColumn<Row>], rows: [Row], emptyText: String = "暂无数据", loading: Bool = false,
         maxHeight: CGFloat? = nil, expandsVertically: Bool = false, onRowTap: ((Row) -> Void)? = nil,
         initialSortKey: String? = nil, onSortChange: ((String?, Bool) -> Void)? = nil) {
        self.columns = columns
        self.rows = rows
        self.emptyText = emptyText
        self.loading = loading
        self.maxHeight = maxHeight
        self.expandsVertically = expandsVertically
        self.onRowTap = onRowTap
        self.initialSortKey = initialSortKey
        self.onSortChange = onSortChange
        let initialAscending = initialSortKey.flatMap { key in
            columns.first(where: { $0.id == key })?.sortType?.firstAscending
        } ?? true
        _sortKey = State(initialValue: initialSortKey)
        _sortAscending = State(initialValue: initialAscending)
    }

    private var specs: [FWTableColumnSpec] {
        columns.map { FWTableColumnSpec(id: $0.id, title: $0.title, width: $0.width, alignment: $0.alignment) }
    }

    private var minimumWidth: CGFloat {
        tableMinimumWidth(specs: specs)
    }

    private var needsHorizontalScroll: Bool {
        minimumWidth > containerWidth + 0.5
    }

    private var tableContentWidth: CGFloat {
        max(containerWidth, minimumWidth)
    }

    private var resolvedWidths: [CGFloat] {
        resolveTableColumnWidths(specs: specs, availableWidth: tableContentWidth)
    }

    private var displayedRows: [Row] {
        sortedTableRows(rows, sortKey: sortKey, ascending: sortAscending) { row in
            columns.first(where: { $0.id == sortKey })?.sortValue?(row) ?? .none
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            tableBody.frame(width: tableContentWidth, alignment: .leading)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: expandsVertically ? .infinity : nil, alignment: .topLeading)
        .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous).stroke(FWColors.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
        .onGeometryChange(for: CGFloat.self) { proxy in proxy.size.width } action: { candidate in
            let next = nextTableContainerWidth(previous: containerWidth, candidate: candidate)
            if next != containerWidth { containerWidth = next }
        }
    }

    private var tableBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow
            if loading && rows.isEmpty {
                skeletonRows
            } else if rows.isEmpty {
                emptyRow
            } else {
                rowsList
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var headerRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                headerCell(column, width: resolvedWidths[index])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FWColors.inset)
        .overlay(alignment: .bottom) { Rectangle().fill(FWColors.border).frame(height: 1) }
    }

    @ViewBuilder
    private func headerCell(_ column: FWTableColumn<Row>, width: CGFloat) -> some View {
        let active = sortKey == column.id
        let background = active ? FWColors.accentDim : FWColors.inset
        let foreground = active ? FWColors.accentText : FWColors.muted
        let label = Text(column.title)
            .font(.system(size: 12, weight: .semibold))
            .tracking(0.24)
            .foregroundStyle(foreground)
            .lineLimit(1)
        if let sortType = column.sortType {
            Button {
                let next = nextTableSortState(currentKey: sortKey, currentAscending: sortAscending, column: FWTableColumnSpec(id: column.id, title: column.title, width: column.width, alignment: column.alignment), sortType: sortType)
                sortKey = next.key
                sortAscending = next.ascending
                onSortChange?(next.key, next.ascending)
            } label: {
                HStack(spacing: FWSpacing.xs) {
                    label
                    FWTableSortArrows(active: active, ascending: sortAscending)
                }
                .padding(.horizontal, FWSpacing.md)
                .padding(.vertical, FWSpacing.sm)
                .frame(width: width, alignment: column.alignment.swiftUI)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(background)
            .help(sortHelpText(column))
            .accessibilityLabel("\(column.title)，\(sortAccessibilityText(column))")
        } else {
            label
                .padding(.horizontal, FWSpacing.md)
                .padding(.vertical, FWSpacing.sm)
                .frame(width: width, alignment: column.alignment.swiftUI)
                .background(background)
        }
    }

    private func sortHelpText(_ column: FWTableColumn<Row>) -> String {
        guard let sortType = column.sortType else { return "" }
        let next = nextTableSortState(currentKey: sortKey, currentAscending: sortAscending,
                                      column: FWTableColumnSpec(id: column.id, title: column.title, width: column.width, alignment: column.alignment),
                                      sortType: sortType)
        switch next.key {
        case nil: return "恢复默认顺序"
        case .some(let key) where key == column.id && next.ascending: return "按\(column.title)升序排列"
        default: return "按\(column.title)降序排列"
        }
    }

    private func sortAccessibilityText(_ column: FWTableColumn<Row>) -> String {
        guard let sortType = column.sortType else { return "" }
        let next = nextTableSortState(currentKey: sortKey, currentAscending: sortAscending,
                                      column: FWTableColumnSpec(id: column.id, title: column.title, width: column.width, alignment: column.alignment),
                                      sortType: sortType)
        switch next.key {
        case nil: return "恢复默认顺序"
        case .some(let key) where key == column.id && next.ascending: return "切换为升序"
        default: return "切换为降序"
        }
    }

    private var rowsList: some View {
        Group {
            if expandsVertically {
                ScrollView(.vertical, showsIndicators: true) { rowsStack }
                    .frame(maxHeight: .infinity)
            } else if let maxHeight {
                ScrollView(.vertical, showsIndicators: true) { rowsStack }
                    .frame(maxHeight: maxHeight)
            } else {
                rowsStack
            }
        }
    }

    private var rowsStack: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(displayedRows.enumerated()), id: \.element.id) { index, row in
                dataRow(row, isLast: index == displayedRows.count - 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func dataRow(_ row: Row, isLast: Bool) -> some View {
        let hovered = hoveredRowID == row.id
        HStack(spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                cellView(column, row: row, width: resolvedWidths[index])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovered ? FWColors.hover : Color.clear)
        .contentShape(Rectangle())
        .onHover { inside in hoveredRowID = inside ? row.id : nil }
        .modifier(FWTableRowDivider(show: !isLast))
        .onTapGesture { onRowTap?(row) }
    }

    @ViewBuilder
    private func cellView(_ column: FWTableColumn<Row>, row: Row, width: CGFloat) -> some View {
        column.builder(row)
            .lineLimit(1)
            .padding(.horizontal, FWSpacing.md)
            .padding(.vertical, FWSpacing.sm)
            .frame(width: width, alignment: column.alignment.swiftUI)
    }

    private var emptyRow: some View {
        Text(emptyText)
            .font(FWTypography.body)
            .foregroundStyle(FWColors.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, FWSpacing.xxl)
            .padding(.horizontal, FWSpacing.md)
            .background(FWColors.inset)
    }

    private var skeletonRows: some View {
        VStack(spacing: 0) {
            ForEach(0..<5, id: \.self) { index in
                HStack(spacing: 0) {
                    ForEach(Array(columns.enumerated()), id: \.element.id) { _, column in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(FWColors.track)
                            .frame(width: max(40, resolvedWidths[index] - FWSpacing.md * 2), height: 12)
                            .padding(.horizontal, FWSpacing.md)
                            .padding(.vertical, FWSpacing.sm)
                    }
                }
                .overlay(alignment: .bottom) {
                    if index < 4 { Rectangle().fill(FWColors.border).frame(height: 1) }
                }
            }
        }
        .accessibilityLabel("正在加载")
    }
}

private struct FWTableRowDivider: ViewModifier {
    let show: Bool

    func body(content: Content) -> some View {
        if show {
            content.overlay(alignment: .bottom) {
                Rectangle().fill(FWColors.border).frame(height: 1)
            }
        } else {
            content
        }
    }
}