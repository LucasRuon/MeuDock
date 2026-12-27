import AppKit
import SwiftUI

/// The menu of an app or of the Trash, shown in a panel fused to the dock (F11.8). The rows are the very
/// items of `DockStore`'s `NSMenu`: what the menu offers, the panel offers.
struct DockMenuModel: Equatable {
    let entryID: String
    let title: String
    let subtitle: String
    let icon: NSImage
    let items: [NSMenuItem]
    /// Height the list can take on the dock's screen; above that it scrolls.
    let maxHeight: CGFloat

    /// One panel per item: clicking the same item again closes it.
    static func == (a: DockMenuModel, b: DockMenuModel) -> Bool { a.entryID == b.entryID }

    /// Without the disabled items (emptying an empty Trash, notices) or leftover dividers.
    static func visible(_ items: [NSMenuItem]) -> [NSMenuItem] {
        var result: [NSMenuItem] = []
        for item in items where item.isSeparatorItem || item.isEnabled || item.submenu != nil {
            if item.isSeparatorItem && (result.last?.isSeparatorItem ?? true) { continue }
            result.append(item)
        }
        if result.last?.isSeparatorItem == true { result.removeLast() }
        return result
    }
}

struct DockMenuPanel: View {
    let model: DockMenuModel
    @State private var expanded: Set<Int> = []
    @State private var option = NSEvent.modifierFlags.contains(.option)
    @State private var monitor: Any?

    private static let rowHeight: CGFloat = 34
    private static let separatorHeight: CGFloat = 9

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if height > model.maxHeight {
                ScrollView { rows }.frame(height: model.maxHeight)
            } else {
                rows
            }
        }
        .frame(width: 288, alignment: .leading)
        .onAppear {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                option = event.modifierFlags.contains(.option)
                return event
            }
        }
        .onDisappear { monitor.map(NSEvent.removeMonitor) }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: model.icon).resizable().interpolation(.high).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title).dockFont(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(model.subtitle).dockFont(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.horizontal, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var height: CGFloat {
        var total: CGFloat = 0
        for (index, item) in model.items.enumerated() where !item.isAlternate {
            total += item.isSeparatorItem ? Self.separatorHeight : Self.rowHeight
            if expanded.contains(index), let submenu = item.submenu {
                total += CGFloat(submenu.items.count) * Self.rowHeight
            }
        }
        return total
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.items.enumerated()), id: \.offset) { index, item in
                if item.isSeparatorItem {
                    Divider().padding(.horizontal, 8).frame(height: Self.separatorHeight)
                } else if let submenu = item.submenu {
                    DockMenuRow(title: item.title, symbol: "list.bullet", trailing: expanded.contains(index) ? "chevron.down" : "chevron.right") {
                        expanded.formSymmetricDifference([index])
                    }
                    .accessibilityValue(expanded.contains(index) ? Text("Expanded") : Text("Closed"))
                    if expanded.contains(index) {
                        ForEach(Array(submenu.items.enumerated()), id: \.offset) { _, child in
                            row(child).padding(.leading, 20)
                        }
                    }
                } else if !item.isAlternate {
                    // With ⌥, the alternate item (Force Quit) takes the previous one's place.
                    if let alternate = alternate(after: index) {
                        row(option ? alternate : item)
                            .accessibilityAction(named: Text(alternate.title)) { run(alternate) }
                    } else {
                        row(item)
                    }
                }
            }
        }
    }

    private func alternate(after index: Int) -> NSMenuItem? {
        let next = index + 1
        return model.items.indices.contains(next) && model.items[next].isAlternate ? model.items[next] : nil
    }

    private func row(_ item: NSMenuItem) -> some View {
        let closure = item as? ClosureMenuItem
        return DockMenuRow(title: item.title, symbol: closure?.symbol, image: item.image,
                           trailing: item.state == .on ? "checkmark" : item.state == .mixed ? "minus" : nil,
                           destructive: closure?.destructive ?? false) { run(item) }
            .accessibilityAddTraits(item.state == .on ? .isSelected : [])
    }

    private func run(_ item: NSMenuItem) {
        WidgetPanelController.shared.close()
        // After the panel leaves, so that it doesn't compete for focus with whatever the action opens.
        DispatchQueue.main.async { (item as? ClosureMenuItem)?.perform() }
    }
}

private struct DockMenuRow: View {
    let title: String
    var symbol: String?
    var image: NSImage?
    var trailing: String?
    var destructive = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFit().frame(width: 16, height: 16)
                    } else if let symbol {
                        Image(systemName: symbol).font(.system(size: 13))
                    }
                }
                .frame(width: 20)
                .accessibilityHidden(true)
                Text(title).dockFont(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let trailing {
                    Image(systemName: trailing).font(.system(size: 11, weight: .semibold)).accessibilityHidden(true)
                }
            }
            .foregroundStyle(destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary))
            .padding(.horizontal, 8)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(hovering ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
