import CoreGraphics

/// Where the item name goes, when it appears and how much the panel reserves for it. Math only, no UI.
enum DockLabelLayout {
    /// Gap between the icon frame and the name.
    static let gap: CGFloat = 8
    /// Maximum bubble width, with the inner margins.
    static let maxWidth: CGFloat = 240
    /// Space for the name above the magnified icon. It is also what the panel took up at the sides, before.
    private static let bottomReserve: CGFloat = 44

    /// The name doesn't appear on the dragged item, with its preview, menu or panel open, or during the bounce.
    static func showsName(id: String, hovered: String?, dragging: String?, preview: String?, openWidget: String?,
                          launching: Set<String>) -> Bool {
        hovered == id && dragging == nil && preview != id && openWidget != id && !launching.contains(id)
    }

    /// Point of the name's frame that touches the gap: the bottom when below, the inner side on the sides.
    static func point(icon: CGRect, edge: DockEdge) -> CGPoint {
        switch edge {
        case .bottom: return CGPoint(x: icon.midX, y: icon.minY - gap)
        case .left: return CGPoint(x: icon.maxX + gap, y: icon.midY)
        case .right: return CGPoint(x: icon.minX - gap, y: icon.midY)
        }
    }

    /// On the sides the bubble fits entirely beside the magnified icon.
    static func reserve(edge: DockEdge) -> CGFloat { edge.isVertical ? maxWidth + gap : bottomReserve }

    /// Panel thickness: the bar, the margin to the edge, the magnification overflow and the name's reserve.
    static func thickness(iconSize: CGFloat, maxIconSize: CGFloat, edge: DockEdge) -> CGFloat {
        depth(iconSize: iconSize, maxIconSize: maxIconSize) + reserve(edge: edge)
    }

    private static func depth(iconSize: CGFloat, maxIconSize: CGFloat) -> CGFloat {
        iconSize + DockMetrics.padding * 2 + DockMetrics.margin + (maxIconSize - iconSize)
    }

    /// Drops from outside only count in the band the panel already took up: the extra side width is the name's.
    static func acceptsDrop(at point: CGPoint, panel: CGSize, iconSize: CGFloat, maxIconSize: CGFloat,
                            edge: DockEdge) -> Bool {
        let band = depth(iconSize: iconSize, maxIconSize: maxIconSize) + bottomReserve
        switch edge {
        case .bottom: return point.y >= panel.height - band
        case .left: return point.x <= band
        case .right: return point.x >= panel.width - band
        }
    }

    /// Region that counts as "over the dock": the bar, the magnified icons' overflow and the margin to the edge.
    static func activeRect(bar: CGRect, overflow: CGFloat, panel: CGSize, edge: DockEdge) -> CGRect {
        guard bar != .zero else { return .zero }
        switch edge {
        case .bottom:
            let top = bar.minY - overflow
            return CGRect(x: bar.minX, y: top, width: bar.width, height: panel.height - top)
        case .left:
            return CGRect(x: 0, y: bar.minY, width: bar.maxX + overflow, height: bar.height)
        case .right:
            let left = bar.minX - overflow
            return CGRect(x: left, y: bar.minY, width: panel.width - left, height: bar.height)
        }
    }
}
