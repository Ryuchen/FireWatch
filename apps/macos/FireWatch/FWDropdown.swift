import AppKit
import Combine
import SwiftUI

struct FWDropdownOption<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var disabled: Bool = false
    var id: Value { value }
}

func dropdownSelectedLabel<Value: Hashable>(selection: Value, options: [FWDropdownOption<Value>], placeholder: String) -> String {
    options.first(where: { $0.value == selection })?.label ?? placeholder
}

func dropdownNextIndex(current: Int, delta: Int, count: Int) -> Int {
    guard count > 0 else { return 0 }
    return ((current + delta) % count + count) % count
}

func dropdownPopoverWidth(triggerWidth: CGFloat, maxTextWidth: CGFloat, viewportWidth: CGFloat) -> CGFloat {
    let avail = max(160, viewportWidth - 24)
    let minW = min(max(160, triggerWidth), avail)
    let maxW = min(max(480, triggerWidth), avail)
    let contentWidth = maxTextWidth + 62
    return min(max(contentWidth, minW), maxW)
}

func dropdownRowHeight(label: String, maxTextWidth: CGFloat) -> CGFloat {
    let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    let width = (label as NSString).size(withAttributes: [.font: font]).width
    let lines = max(1, Int(ceil(width / max(1, maxTextWidth))))
    return max(44, CGFloat(lines) * 18 + 24)
}

func dropdownPopoverHeight(labels: [String], maxTextWidth: CGFloat, viewportHeight: CGFloat) -> CGFloat {
    let rows = labels.isEmpty ? [""] : labels
    let contentH = rows.reduce(0.0) { $0 + dropdownRowHeight(label: $1, maxTextWidth: maxTextWidth) } + 12
    let maxH = max(64, min(368, viewportHeight * 0.58))
    return min(maxH, contentH)
}

func dropdownPanelOrigin(anchor: CGRect, cardSize: CGSize, visibleFrame: CGRect, preferAbove: Bool, gap: CGFloat = 8) -> CGPoint {
    let maxX = visibleFrame.maxX - cardSize.width - 8
    let minX = visibleFrame.minX + 8
    let x = min(max(anchor.minX, minX), max(minX, maxX))

    let belowY = anchor.minY - gap - cardSize.height
    let aboveY = anchor.maxY + gap
    let minY = visibleFrame.minY + 8
    let maxY = visibleFrame.maxY - cardSize.height - 8

    let belowFits = belowY >= minY
    let aboveFits = aboveY <= maxY
    var y: CGFloat
    if preferAbove {
        if aboveFits { y = aboveY }
        else if belowFits { y = belowY }
        else { y = min(max(aboveY, minY), max(minY, maxY)) }
    } else {
        if belowFits { y = belowY }
        else if aboveFits { y = aboveY }
        else { y = min(max(belowY, minY), max(minY, maxY)) }
    }
    return CGPoint(x: x, y: y)
}

private struct FWDropdownChevron: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let y0 = rect.minY + rect.height * 0.2
        p.move(to: CGPoint(x: rect.minX, y: y0))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.12))
        p.addLine(to: CGPoint(x: rect.maxX, y: y0))
        return p
    }
}

private final class FWAnchorBox {
    weak var view: NSView?
}

private struct FWDropdownAnchorProbe: NSViewRepresentable {
    let onResolve: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { self.onResolve(view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct FWDropdownOptionsList<Value: Hashable>: View {
    let options: [FWDropdownOption<Value>]
    let selectedValue: Value
    let highlightIndex: Int
    let width: CGFloat
    let height: CGFloat
    let maxTextWidth: CGFloat
    let onSelect: (Value) -> Void

    @State private var hoveredValue: Value?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if options.isEmpty {
                    Text("暂无可用选项")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(FWColors.quiet)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                } else {
                    ForEach(options.indices, id: \.self) { index in
                        optionRow(options[index], index: index)
                    }
                }
            }
            .padding(6)
        }
        .scrollIndicators(.automatic)
        .frame(width: width, height: height, alignment: .topLeading)
        .background(FWColors.panel, in: RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FWRadius.card, style: .continuous).stroke(FWColors.border, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.14), radius: 16, x: 0, y: 12)
        .shadow(color: Color.black.opacity(0.08), radius: 4, x: 0, y: 2)
        .padding(32)
    }

    private func optionRow(_ option: FWDropdownOption<Value>, index: Int) -> some View {
        let isSelected = option.value == selectedValue
        let isHovered = hoveredValue == option.value
        let isActive = (isHovered || (hoveredValue == nil && index == highlightIndex)) && !option.disabled
        return Button {
            if !option.disabled { onSelect(option.value) }
        } label: {
            HStack(spacing: 12) {
                Text(option.label)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(option.disabled ? FWColors.quiet : (isSelected ? FWColors.accent : FWColors.ink))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if isSelected {
                    FWIcon("lucide-check", size: 14)
                        .foregroundStyle(option.disabled ? FWColors.quiet : FWColors.accent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(isActive ? FWColors.hover : (isSelected && !option.disabled ? FWColors.accentDim : Color.clear),
                        in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
                .stroke(isActive ? FWColors.lighterBorder : Color.clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(option.disabled)
        .onHover { h in
            hoveredValue = h ? option.value : (hoveredValue == option.value ? nil : hoveredValue)
        }
    }
}

@MainActor
private final class FWDropdownPanelController: ObservableObject {
    private var panel: NSPanel?
    private weak var parentWindow: NSWindow?
    private weak var anchorView: NSView?
    private var cardScreenRect: CGRect = .zero
    private var mouseMonitor: Any?
    private var keyMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var closeCallback: (() -> Void)?
    private var moveHandler: ((Int) -> Void)?
    private var selectHandler: (() -> Void)?
    private var currentHighlight: Int = 0
    private var enabledIndices: [Int] = []

    var isOpen: Bool { panel != nil }

    func open<Value: Hashable>(anchor: NSView, options: [FWDropdownOption<Value>], selected: Value,
                              preferAbove: Bool, onSelect: @escaping (Value) -> Void, onClose: @escaping () -> Void) {
        close()
        guard let window = anchor.window else { return }

        let anchorScreen = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let visibleFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let labels = options.isEmpty ? ["暂无可用选项"] : options.map(\.label)
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let maxTextWidth = labels.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 80
        let width = dropdownPopoverWidth(triggerWidth: anchor.bounds.width, maxTextWidth: maxTextWidth, viewportWidth: visibleFrame.width)
        let textWidth = width - 24 - 12 - 26
        let height = dropdownPopoverHeight(labels: labels, maxTextWidth: max(40, textWidth), viewportHeight: visibleFrame.height)

        let selectedIndex = options.firstIndex(where: { $0.value == selected }) ?? 0
        currentHighlight = max(0, selectedIndex)
        enabledIndices = options.indices.filter { !options[$0].disabled }
        if !enabledIndices.isEmpty && !enabledIndices.contains(currentHighlight) {
            currentHighlight = enabledIndices[0]
        }

        let margin: CGFloat = 32
        let cardSize = CGSize(width: width, height: height)
        let origin = dropdownPanelOrigin(anchor: anchorScreen, cardSize: cardSize, visibleFrame: visibleFrame, preferAbove: preferAbove)
        cardScreenRect = CGRect(origin: origin, size: cardSize)

        let panelFrame = NSRect(x: origin.x - margin, y: origin.y - margin,
                                width: width + margin * 2, height: height + margin * 2)
        let p = NSPanel(contentRect: panelFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = NSWindow.Level(rawValue: max(NSWindow.Level.popUpMenu.rawValue, window.level.rawValue))
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = true
        p.animationBehavior = .none
        p.acceptsMouseMovedEvents = true

        let makeRoot: (Int) -> FWDropdownOptionsList<Value> = { highlight in
            FWDropdownOptionsList(options: options, selectedValue: selected, highlightIndex: highlight,
                                  width: width, height: height, maxTextWidth: max(40, textWidth),
                                  onSelect: { value in onSelect(value); self.close() })
        }
        let hosting = NSHostingView(rootView: makeRoot(currentHighlight))
        p.contentView = hosting

        parentWindow = window
        anchorView = anchor
        self.panel = p
        window.addChildWindow(p, ordered: .above)
        p.setFrameOrigin(panelFrame.origin)
        p.orderFrontRegardless()

        closeCallback = onClose
        moveHandler = { next in
            self.currentHighlight = next
            hosting.rootView = makeRoot(next)
        }

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.close() }
        })
        observers.append(nc.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.close() }
        })
        observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.close() }
        })

        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, self.panel != nil else { return event }
            let pt = NSEvent.mouseLocation
            if self.cardScreenRect.contains(pt) { return event }
            let anchorFrame = anchor.convert(anchor.bounds, to: nil)
            let anchorScreenRect = window.convertToScreen(anchorFrame)
            if anchorScreenRect.contains(pt) { return event }
            self.close()
            return event
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel != nil else { return event }
            switch event.keyCode {
            case 53:
                self.close()
                return nil
            case 125:
                self.stepHighlight(delta: 1)
                return nil
            case 126:
                self.stepHighlight(delta: -1)
                return nil
            case 36, 76:
                self.selectHandler?()
                return nil
            default:
                return event
            }
        }
        selectHandler = {
            guard self.currentHighlight >= 0, self.currentHighlight < options.count else { return }
            let chosen = options[self.currentHighlight]
            if !chosen.disabled { onSelect(chosen.value) }
            self.close()
        }
    }

    private func stepHighlight(delta: Int) {
        guard !enabledIndices.isEmpty else { return }
        guard let pos = enabledIndices.firstIndex(of: currentHighlight) else {
            currentHighlight = enabledIndices[0]
            moveHandler?(currentHighlight)
            return
        }
        let nextPos = dropdownNextIndex(current: pos, delta: delta, count: enabledIndices.count)
        currentHighlight = enabledIndices[nextPos]
        moveHandler?(currentHighlight)
    }

    func close() {
        guard let existing = panel else { return }
        panel = nil
        parentWindow?.removeChildWindow(existing)
        existing.close()
        if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        let nc = NotificationCenter.default
        for obs in observers { nc.removeObserver(obs) }
        observers.removeAll()
        moveHandler = nil
        selectHandler = nil
        let cb = closeCallback
        closeCallback = nil
        cb?()
    }
}

struct FWDropdown<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [FWDropdownOption<Value>]
    var placeholder: String = "请选择"
    var minWidth: CGFloat = 120
    var arrowEdge: Edge = .bottom
    var compact: Bool = false
    var fillWidth: Bool = false
    var compactIcon: String? = nil
    var fieldStyle: Bool = false
    var boxHeight: CGFloat? = nil

    @StateObject private var controller = FWDropdownPanelController()
    @State private var anchorBox = FWAnchorBox()
    @State private var hovering = false
    @State private var isOpen = false
    @Environment(\.isEnabled) private var isEnabled

    private var selectedLabel: String {
        dropdownSelectedLabel(selection: selection, options: options, placeholder: placeholder)
    }

    private var resolvedHeight: CGFloat {
        boxHeight ?? (compact ? 36 : 38)
    }

    private var triggerBackground: Color {
        if !isEnabled { return FWColors.inset }
        if isOpen { return FWColors.panel }
        return hovering ? FWColors.inset : FWColors.panel
    }

    private var triggerBorder: Color {
        if !isEnabled { return FWColors.border }
        return isOpen ? FWColors.accent : FWColors.lighterBorder
    }

    var body: some View {
        Button { togglePanel() } label: {
            Group {
                if compact {
                    FWIcon(compactIcon ?? "lucide-chevron-down", size: 16)
                        .foregroundStyle(isEnabled ? FWColors.navMuted : FWColors.quiet)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    HStack(spacing: 12) {
                        Text(selectedLabel)
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .foregroundStyle(isEnabled ? FWColors.ink : FWColors.quiet)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        FWDropdownChevron()
                            .stroke(FWColors.quiet, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                            .frame(width: 8, height: 8)
                            .padding(.trailing, 2)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                            .animation(.easeOut(duration: 0.15), value: isOpen)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: resolvedHeight, maxHeight: resolvedHeight, alignment: .center)
                }
            }
            .background(triggerBackground, in: RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous)
                .stroke(triggerBorder, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: FWRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .frame(minWidth: compact ? resolvedHeight : (fillWidth ? 0 : minWidth),
               maxWidth: compact ? resolvedHeight : (fillWidth ? .infinity : nil),
               minHeight: resolvedHeight, maxHeight: resolvedHeight)
        .fixedSize(horizontal: !fillWidth, vertical: true)
        .onHover { h in hovering = h }
        .background(FWDropdownAnchorProbe { view in
            anchorBox.view = view
            if controller.isOpen { controller.close() }
        })
        .onDisappear { controller.close() }
    }

    private func togglePanel() {
        if controller.isOpen {
            controller.close()
            return
        }
        guard let anchor = anchorBox.view else { return }
        controller.open(anchor: anchor, options: options, selected: selection,
                        preferAbove: arrowEdge == .top,
                        onSelect: { value in
                            selection = value
                        },
                        onClose: { isOpen = false })
        isOpen = controller.isOpen
    }
}
