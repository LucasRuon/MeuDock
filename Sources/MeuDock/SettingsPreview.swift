import SwiftUI

/// Dock preview in Settings: the same items, theme and indicator, horizontal and scaled down to fit.
/// Editable (in workspaces), ⊖ removes the item, dragging sideways changes the order and outward removes.
struct DockPreview: View {
    var editable = false

    @ObservedObject private var store = DockStore.shared
    @ObservedObject private var settings = DockSettings.shared
    @ObservedObject private var workspaces = WorkspaceStore.shared
    @ObservedObject private var icons = IconStore.shared
    @State private var frames: [String: CGRect] = [:]
    @State private var dragging: (id: String, offset: CGSize)?
    @State private var hovered: String?

    private static let height: CGFloat = 108

    /// Minimized windows are not part of the dock arrangement.
    private var entries: [DockEntry] {
        var list = store.entries.filter { if case .window = $0.kind { return false } else { return true } }
        // With no folders or Trash, the separator for minimized windows would be left over at the end.
        if list.last?.kind == .separator { list.removeLast() }
        return list
    }

    var body: some View {
        GeometryReader { geo in
            bar(size: size(fitting: geo.size.width))
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: Self.height)
        .background(LinearGradient(colors: [Color(red: 0.27, green: 0.31, blue: 0.5), Color(red: 0.55, green: 0.38, blue: 0.47)],
                                   startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .coordinateSpace(name: "dock")
        // Thumbnail of the arrangement: the 9 pt floor of the faces does not apply here.
        .environment(\.faceTextFloor, 0)
        .onPreferenceChange(DockFramesKey.self) { frames = $0 }
    }

    private func size(fitting width: CGFloat) -> CGFloat {
        let entries = entries
        var units: CGFloat = 0
        var fixed = DockMetrics.padding * 2 + DockMetrics.spacing * CGFloat(max(entries.count - 1, 0)) + 32
        for entry in entries {
            if entry.kind == .separator { fixed += DockMetrics.separatorSlot } else { units += entry.widget?.span ?? 1 }
        }
        guard units > 0 else { return 44 }
        return min(44, max(12, (width - fixed) / units))
    }

    private func bar(size: CGFloat) -> some View {
        let own = workspaces.active.indicator
        let style = own.flatMap { IndicatorStyle(rawValue: $0.style) } ?? settings.indicatorStyle
        let color = IndicatorColor.color(own?.color ?? settings.indicatorColor)
        return HStack(alignment: .bottom, spacing: DockMetrics.spacing) {
            ForEach(entries) { entry in
                item(entry, size: size, style: style, color: color)
                    .overlay(alignment: .topLeading) { removeButton(entry) }
                    .offset(dragging?.id == entry.id ? dragging?.offset ?? .zero : .zero)
                    .zIndex(dragging?.id == entry.id ? 1 : 0)
                    .onHover { hovered = $0 ? entry.id : (hovered == entry.id ? nil : hovered) }
                    .gesture(drag(entry, size: size), including: editable && removable(entry) ? .all : .subviews)
            }
        }
        .padding(DockMetrics.padding)
        .dockThemed()
        .background(DockBarBackground(cornerRadius: (size + DockMetrics.padding * 2) * 0.3, vertical: false,
                                      thickness: size + DockMetrics.padding * 2, revealed: false))
        // A theme that forces light or dark applies here too, whatever the window's appearance.
        .transformEnvironment(\.colorScheme) { scheme in
            if let appearance = settings.theme.appearance { scheme = appearance.name == .darkAqua ? .dark : .light }
        }
    }

    @ViewBuilder private func item(_ entry: DockEntry, size: CGFloat, style: IndicatorStyle, color: Color?) -> some View {
        if let widget = entry.widget {
            // The face controls (play, pause) do not respond in the preview.
            DockWidgetEntryView(entryID: entry.id, widget: widget, span: widget.span, baseSize: size, edge: .bottom,
                                hovered: false, dragging: false)
                .allowsHitTesting(false)
                .overlay { Color.clear.contentShape(Rectangle()) }
        } else {
            DockEntryView(entry: entry, scale: 1, baseSize: size, edge: .bottom, hovered: false, launching: false,
                          dragging: false, dropTarget: false, trashFull: store.trashFull,
                          iconRevision: icons.revision, showIndicator: settings.showIndicators,
                          indicatorStyle: style, indicatorColor: color, windowCount: 1, badge: nil)
                .contentShape(Rectangle())
        }
    }

    // MARK: Editing

    /// Pinned apps (except Finder) and widgets; an app that is only open leaves the dock when it is quit.
    private func removable(_ entry: DockEntry) -> Bool {
        if entry.widget != nil { return true }
        guard let url = entry.itemURL, url.standardizedFileURL.path != finderURL.path else { return false }
        return entry.app?.pinned ?? true
    }

    @ViewBuilder private func removeButton(_ entry: DockEntry) -> some View {
        if editable, hovered == entry.id, dragging == nil, removable(entry) {
            Button { remove(entry) } label: {
                Image(systemName: "minus.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .red)
                    .font(.system(size: 14))
            }
            .buttonStyle(.plain)
            .offset(x: -4, y: -4)
            .help("Remove from dock")
        }
    }

    private func remove(_ entry: DockEntry) {
        if let widget = entry.widget { DockWidgetStore.shared.remove(widget) }
        else if let url = entry.itemURL { store.remove(url) }
        hovered = nil
    }

    private func drag(_ entry: DockEntry, size: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("dock"))
            .onChanged { dragging = (entry.id, $0.translation) }
            .onEnded { value in
                dragging = nil
                if abs(value.translation.height) > size * 1.2 { remove(entry) } else { drop(entry, at: value.location.x) }
            }
    }

    /// Drops in the place of the item under the pointer.
    private func drop(_ entry: DockEntry, at x: CGFloat) {
        // The dragged item's frame moves with it: left out of the
        // search, otherwise going right it would find itself.
        guard let target = entries.first(where: { other in
            guard other.id != entry.id, let frame = frames[other.id] else { return false }
            return x >= frame.minX && x <= frame.maxX
        }) else { return }
        if let widget = entry.widget {
            if let other = target.widget, let index = DockWidgetStore.shared.widgets.firstIndex(of: other) {
                DockWidgetStore.shared.move(widget, to: index)
            }
        } else if let url = entry.itemURL, let other = target.itemURL {
            if let index = position(of: other, in: store.pinned) { store.place(url, side: .apps, at: index) }
            else if entry.canSitByTrash, let index = position(of: other, in: store.folders) { store.place(url, side: .trash, at: index) }
        }
    }

    private func position(of url: URL, in list: [URL]) -> Int? {
        list.firstIndex { $0.standardizedFileURL.path == url.standardizedFileURL.path }
    }
}
