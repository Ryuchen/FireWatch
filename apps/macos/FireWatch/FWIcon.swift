import SwiftUI

struct FWIcon: View {
    let name: String
    var size: CGFloat = 14

    init(_ name: String, size: CGFloat = 14) {
        self.name = name
        self.size = size
    }

    var body: some View {
        Image(name, bundle: .fireWatch)
            .resizable()
            .renderingMode(.template)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }
}

enum LucideMapping {
    static let sfToLucide: [String: String] = [
        "radio-tower": "lucide-radio-tower",
        "square.stack.3d.up": "lucide-layers",
        "layers-3": "lucide-layers",
        "layers": "lucide-layers",
        "calendar.badge.clock": "lucide-calendar-clock",
        "calendar-clock": "lucide-calendar-clock",
        "book.open": "lucide-book-open",
        "book-open": "lucide-book-open",
        "point.topleft.down.curve.to.point.bottomright.up": "lucide-git-fork",
        "git-fork": "lucide-git-fork",
        "point.3.connected.trianglepath.dotted": "lucide-workflow",
        "workflow": "lucide-workflow",
        "wallet.pass": "lucide-wallet",
        "wallet": "lucide-wallet",
        "chart.line.uptrend.xyaxis": "lucide-trending-up",
        "chart-line": "lucide-trending-up",
        "trending-up": "lucide-trending-up",
        "chart.pie": "lucide-chart-pie",
        "pie-chart": "lucide-chart-pie",
        "clock.arrow.2.circlepath": "lucide-clock",
        "clock": "lucide-clock",
        "antenna.radiowaves.left.and.right": "lucide-radio",
        "radio": "lucide-radio",
        "gearshape.2": "lucide-settings",
        "gearshape": "lucide-settings",
        "settings": "lucide-settings",
        "magnifyingglass": "lucide-search",
        "search": "lucide-search",
        "message": "lucide-message-circle",
        "message-circle": "lucide-message-circle",
        "plus": "lucide-plus",
        "chevron.down": "lucide-chevron-down",
        "chevron-down": "lucide-chevron-down",
        "exclamationmark.triangle.fill": "lucide-triangle-alert",
        "triangle-alert": "lucide-triangle-alert",
        "tray": "lucide-inbox",
        "inbox": "lucide-inbox",
        "checkmark.circle.fill": "lucide-circle-check",
        "circle-check": "lucide-circle-check",
        "checkmark": "lucide-check",
        "check": "lucide-check",
        "xmark": "lucide-circle-x",
        "activity": "lucide-activity",
        "refresh-cw": "lucide-refresh-cw",
        "arrow.clockwise": "lucide-refresh-cw",
        "arrow.down.to.line": "lucide-download",
        "download": "lucide-download",
        "doc.text": "lucide-file-text",
        "file-text": "lucide-file-text",
        "info.circle": "lucide-info",
        "info": "lucide-info",
        "calendar-days": "lucide-calendar-days",
        "database": "lucide-database",
        "network": "lucide-network",
        "git-branch": "lucide-git-branch",
        "heart-pulse": "lucide-heart-pulse",
        "shield-check": "lucide-shield-check",
        "key-round": "lucide-key-round",
        "calendar": "lucide-calendar-days",
        "clock.badge.checkmark": "lucide-clock",
        "clock.badge.xmark": "lucide-clock",
        "doc.text.magnifyingglass": "lucide-file-text",
        "bubble.left.and.text.bubble.right": "lucide-message-circle",
        "books.vertical": "lucide-book-open",
        "newspaper": "lucide-file-text",
        "pencil.and.outline": "lucide-file-text",
        "cursorarrow.click": "lucide-layers",
        "book.closed": "lucide-book-open",
        "banknote": "lucide-wallet",
    ]

    static func lucide(_ sfName: String) -> String {
        sfToLucide[sfName] ?? "lucide-inbox"
    }
}

extension WorkspaceSection {
    var lucideIcon: String { LucideMapping.lucide(icon) }
}
