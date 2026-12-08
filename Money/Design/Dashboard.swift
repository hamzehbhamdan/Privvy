import SwiftUI

/// Where a card sits on the Mac's two-column pages. The iPhone stacks cards in one column and ignores this.
enum DashboardSlot: Sendable {
    /// Across the whole page (the default, so headers, pickers and banners stay full width).
    case wide
    /// The wider left column: charts and the page's main subject.
    case main
    /// The narrower right column: lists, summaries and side facts.
    case side
}

private struct DashboardSlotKey: LayoutValueKey {
    static let defaultValue: DashboardSlot = .wide
}

extension View {
    /// Puts a card in a column of the Mac's dashboard pages. No effect on iPhone.
    func slot(_ slot: DashboardSlot) -> some View {
        layoutValue(key: DashboardSlotKey.self, value: slot)
    }
}

/// Two columns, main and side, filled top to bottom in the order the cards are written. A wide card starts below
/// everything before it. Narrower than `minTwoColumnWidth`, it is one column in the same order, like the iPhone.
struct DashboardColumns: Layout {
    var spacing: CGFloat = Theme.gap
    var minTwoColumnWidth: CGFloat = 800
    /// A page with no columns (a detail screen) reads as one column no wider than this.
    var singleColumnWidth: CGFloat = 760

    struct Cache {
        var width: CGFloat = -1
        var frames: [CGRect] = []
        var height: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 900
        arrange(width: width, subviews: subviews, cache: &cache)
        return CGSize(width: width, height: cache.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        arrange(width: bounds.width, subviews: subviews, cache: &cache)
        for (index, frame) in cache.frames.enumerated() where index < subviews.count {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  anchor: .topLeading,
                                  proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    /// Main and side column widths, or nil when the page is too narrow for two.
    private func columns(_ width: CGFloat) -> (main: CGFloat, side: CGFloat)? {
        guard width >= minTwoColumnWidth else { return nil }
        let side = min(max((width - spacing) * 0.4, 320), 460)
        return (width - spacing - side, side)
    }

    private func arrange(width: CGFloat, subviews: Subviews, cache: inout Cache) {
        // Measured fresh each pass: a card that grows (an opened "?" note) changes height without changing the
        // subviews, and SwiftUI doesn't reset the cache for that.
        var frames = Array(repeating: CGRect.zero, count: subviews.count)
        func height(_ view: LayoutSubview, _ w: CGFloat) -> CGFloat {
            view.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
        }

        let hasColumns = subviews.contains { $0[DashboardSlotKey.self] != .wide }
        guard hasColumns, let cols = columns(width) else {
            let w = hasColumns ? width : min(width, singleColumnWidth)
            var y: CGFloat = 0
            for (i, view) in subviews.enumerated() {
                let h = height(view, w)
                frames[i] = CGRect(x: 0, y: y, width: w, height: h)
                if h > 0 { y += h + spacing }
            }
            cache = Cache(width: width, frames: frames, height: max(0, y - spacing))
            return
        }

        var mainY: CGFloat = 0
        var sideY: CGFloat = 0
        for (i, view) in subviews.enumerated() {
            switch view[DashboardSlotKey.self] {
            case .wide:
                let y = max(mainY, sideY)
                let h = height(view, width)
                frames[i] = CGRect(x: 0, y: y, width: width, height: h)
                if h > 0 { mainY = y + h + spacing; sideY = mainY }
            case .main:
                let h = height(view, cols.main)
                frames[i] = CGRect(x: 0, y: mainY, width: cols.main, height: h)
                if h > 0 { mainY += h + spacing }
            case .side:
                let h = height(view, cols.side)
                frames[i] = CGRect(x: cols.main + spacing, y: sideY, width: cols.side, height: h)
                if h > 0 { sideY += h + spacing }
            }
        }
        cache = Cache(width: width, frames: frames, height: max(0, max(mainY, sideY) - spacing))
    }
}
