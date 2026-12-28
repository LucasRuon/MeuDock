import CoreGraphics

/// When the dock magnifies, how much each item grows and where an item sits when none does. Math only, no UI.
enum DockMagnification {
    /// An item as it is on the bar now, in dock coordinates.
    struct Item {
        let frame: CGRect
        let grows: Bool
    }

    /// Only with the setting on, with no panel of this dock open, no click held on the resting bar and the pointer
    /// over it. Never in edit mode: the ⊖ must not run away from the mouse.
    static func isActive(setting: Bool, editing: Bool, held: Bool, openPanel: String?, pointer: CGPoint?) -> Bool {
        setting && !editing && !held && openPanel == nil && pointer != nil
    }

    /// Widgets and separators keep their size.
    static func grows(_ entry: DockEntry) -> Bool { entry.kind != .separator && entry.widget == nil }

    /// The scale of each item, computed on the unmagnified layout, so the icon under the mouse doesn't "run
    /// away". `along` is the pointer's distance from the middle of the bar.
    static func scales(_ entries: [DockEntry], along: CGFloat, size: CGFloat, maxScale: CGFloat,
                       vertical: Bool) -> [CGFloat] {
        let slots = entries.map { entry -> CGFloat in
            if entry.kind == .separator { return DockMetrics.separatorSlot }
            if let widget = entry.widget { return size * widget.span(vertical: vertical) }
            return size
        }
        let total = slots.reduce(0, +) + DockMetrics.spacing * CGFloat(max(entries.count - 1, 0))
        let range = size * 2.4
        var cursor = -total / 2
        return slots.enumerated().map { index, slot in
            let center = cursor + slot / 2
            cursor += slot + DockMetrics.spacing
            guard grows(entries[index]) else { return 1 }
            let distance = abs(along - center)
            guard distance < range else { return 1 }
            return 1 + (maxScale - 1) * (cos(.pi * distance / range) + 1) / 2
        }
    }

    /// What magnification adds to the length of these items right now.
    static func stretch(_ items: [Item], iconSize: CGFloat, vertical: Bool) -> CGFloat {
        items.reduce(0) { sum, item in
            item.grows ? sum + max((vertical ? item.frame.height : item.frame.width) - iconSize, 0) : sum
        }
    }

    /// The frame of `item` with every icon at rest. The bar is centered on the screen, so its middle stays put:
    /// the item moves by half of all the stretch, less the stretch of what comes before it on screen.
    static func resting(_ item: Item, among items: [Item], iconSize: CGFloat, vertical: Bool) -> CGRect {
        func start(_ frame: CGRect) -> CGFloat { vertical ? frame.minY : frame.minX }
        let before = items.filter { start($0.frame) < start(item.frame) }
        let shift = stretch(items, iconSize: iconSize, vertical: vertical) / 2
            - stretch(before, iconSize: iconSize, vertical: vertical)
        let own = stretch([item], iconSize: iconSize, vertical: vertical)
        var frame = item.frame
        if vertical {
            frame.origin.y += shift
            frame.size.height -= own
        } else {
            frame.origin.x += shift
            frame.size.width -= own
        }
        return frame
    }
}
