import SwiftUI

enum DockMetrics {
    static let padding: CGFloat = 8       // bar's inner padding
    static let spacing: CGFloat = 4       // between icons
    static let margin: CGFloat = 6        // distance from the bar to the screen edge
    static let separatorSlot: CGFloat = 14
    /// How far the bar moves off screen when hiding.
    static func hiddenDistance(iconSize: CGFloat) -> CGFloat { iconSize + padding * 2 + margin + 8 }
}

/// The edit mode ⊖, in the item's top corner.
enum EditBadge {
    static func diameter(_ size: CGFloat) -> CGFloat { max(16, size * 0.32) }
    /// Center, from the item's frame: the panel checks the click against it.
    static func center(in frame: CGRect, size: CGFloat) -> CGPoint {
        CGPoint(x: frame.minX + diameter(size) * 0.3, y: frame.minY + diameter(size) * 0.3)
    }
}

struct EditBadgeView: View {
    let size: CGFloat

    var body: some View {
        let d = EditBadge.diameter(size)
        Circle()
            .fill(Color(red: 1, green: 0.23, blue: 0.19))
            .overlay(Capsule().fill(.white).frame(width: d * 0.52, height: max(2, d * 0.13)))
            .frame(width: d, height: d)
            .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
            .offset(x: -d * 0.2, y: -d * 0.2)
    }
}

/// Empty slot in the bar for what is being dragged from outside: before or after an item, in list order.
struct DockGap: Equatable {
    let id: String
    let after: Bool
}

/// Interaction state of a panel (one per screen).
final class DockLayoutModel: ObservableObject {
    @Published var pointer: CGPoint?
    @Published var revealed = true
    @Published var hoveredID: String?
    @Published var draggingID: String?
    @Published var dragOutside = false
    @Published var dropTargetID: String?
    @Published var gap: DockGap?
    @Published var previewID: String?
    @Published var openWidgetID: String?
    /// The click that closed a panel of this dock hasn't been handled yet: the bar stays at rest under it, so it
    /// lands where it was aimed.
    @Published var heldAtRest = false
    /// Edit mode (press and hold an item): ⊖ on whatever can be removed.
    @Published var editing = false
    /// Icon size on this panel: smaller than the settings' one when the bar wouldn't fit on screen.
    @Published var iconSize: CGFloat = 52
    var frames: [String: CGRect] = [:]
    /// Frame of the visible name, for the debug log.
    var labelFrame: CGRect = .zero
    /// VoiceOver actions on apps and the Trash: press and open the menu (clicks go through AppKit).
    var press: ((String) -> Void)?
    var showMenu: ((String) -> Void)?
    /// Buttons drawn on the widget faces.
    var faceRegions: [FaceRegion] = []
    var barFrame: CGRect = .zero
    /// Stretch of the bar's edge that a seamed panel covers.
    let seam = BarSeam()
    let pet = PetStage()

    /// This item's name is showing now.
    func showsName(_ id: String, launching: Set<String>) -> Bool {
        DockLabelLayout.showsName(id: id, hovered: hoveredID, dragging: draggingID, preview: previewID,
                                  openWidget: openWidgetID, launching: launching)
    }

    /// The icons are magnified now. The pointer stays as it is either way: the theme's reflection follows it.
    func magnifies(_ setting: Bool) -> Bool {
        DockMagnification.isActive(setting: setting, editing: editing, held: heldAtRest, openPanel: openWidgetID,
                                   pointer: pointer)
    }

    /// Start of a step of the mouse loop: takes in the panel open on this dock, lets go of the click that closed
    /// one once it has been handled, and says whether the active zone includes the magnified icons' overflow.
    /// Not on a step that starts at rest: the mouse has to touch the bar, whatever pointer was left from before.
    func follow(openPanel: String?, clickPending: Bool, overPreview: Bool) -> Bool {
        let wasAtRest = openWidgetID != nil || heldAtRest
        if openPanel != openWidgetID { openWidgetID = openPanel }
        // After `openWidgetID`: when one panel follows another, the icons don't flash magnified in between.
        if heldAtRest, !clickPending { heldAtRest = false }
        return !wasAtRest && openWidgetID == nil && (pointer != nil || overPreview)
    }

    /// End of the step: the pointer it found. With a menu open it stays as it was.
    func track(_ found: CGPoint?, frozen: Bool) {
        if !frozen, found != pointer { pointer = found }
    }

    /// The scale of each item, in the order given.
    func scales(of entries: [DockEntry], setting: Bool, maxScale: CGFloat, vertical: Bool) -> [CGFloat] {
        guard magnifies(setting), let pointer, barFrame != .zero else { return entries.map { _ in 1 } }
        let along = vertical ? pointer.y - barFrame.midY : pointer.x - barFrame.midX
        return DockMagnification.scales(entries, along: along, size: iconSize, maxScale: maxScale, vertical: vertical)
    }

    /// The item's frame with every icon at rest, where its panel anchors. With magnification off in the
    /// settings, the frame it has.
    func restingFrame(of id: String, in entries: [DockEntry], setting: Bool, vertical: Bool) -> CGRect? {
        guard let frame = frames[id], let entry = entries.first(where: { $0.id == id }) else { return nil }
        guard setting else { return frame }
        return DockMagnification.resting(.init(frame: frame, grows: DockMagnification.grows(entry)),
                                         among: items(entries), iconSize: iconSize, vertical: vertical)
    }

    /// What magnification adds to the bar's length right now.
    func stretch(of entries: [DockEntry], vertical: Bool) -> CGFloat {
        DockMagnification.stretch(items(entries), iconSize: iconSize, vertical: vertical)
    }

    private func items(_ entries: [DockEntry]) -> [DockMagnification.Item] {
        entries.compactMap { entry in
            frames[entry.id].map { DockMagnification.Item(frame: $0, grows: DockMagnification.grows(entry)) }
        }
    }

    /// Where the pet is, in panel coordinates (the stage sits just above the bar).
    var petRect: CGRect {
        let rect = pet.hitRect
        guard !rect.isNull, barFrame != .zero else { return .null }
        return rect.offsetBy(dx: barFrame.minX, dy: barFrame.minY - PetStage.height)
    }
}

struct DockFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

struct DockRootView: View {
    @ObservedObject var store: DockStore
    @ObservedObject var settings: DockSettings
    @ObservedObject var layout: DockLayoutModel
    let edge: DockEdge
    let screen: NSScreen
    @ObservedObject var badges: BadgeStore
    @ObservedObject var minimized: MinimizedWindowStore
    @ObservedObject private var icons = IconStore.shared
    @ObservedObject private var windows = RunningWindowStore.shared
    @ObservedObject private var workspaces = WorkspaceStore.shared
    /// Version of the widgets folder: a new `size` in widget.json changes the width without changing the list.
    /// Doesn't observe the whole center, so the dock doesn't redraw on every command.
    @State private var widgetRevision = 0

    static let barKey = "__bar"
    static let labelKey = "__label"
    /// This screen's items: the dock's or those of its fixed workspace.
    /// In the order they appear: on the right side, from bottom to top.
    private var entries: [DockEntry] {
        let list = store.entries(of: settings.fixedWorkspaceID(for: screen))
        return edge == .right && settings.reverseOnRight ? list.reversed() : list
    }
    private var size: CGFloat { layout.iconSize }

    var body: some View {
        ZStack(alignment: rootAlignment) {
            Color.clear
            bar
                .padding(edgePadding, DockMetrics.margin)
                .offset(hiddenOffset)
                // Appears quickly and settles without overshooting; disappears faster, accelerating.
                .animation(settings.instantHide ? nil
                           : layout.revealed ? .timingCurve(0.15, 0.85, 0.25, 1, duration: 0.35) : .easeIn(duration: 0.13),
                           value: layout.revealed)
        }
        .coordinateSpace(name: "dock")
        .onPreferenceChange(DockFramesKey.self) { frames in
            var items = frames
            layout.barFrame = items.removeValue(forKey: DockRootView.barKey) ?? .zero
            layout.labelFrame = items.removeValue(forKey: DockRootView.labelKey) ?? .zero
            layout.frames = items
        }
        .onPreferenceChange(FaceRegionsKey.self) { layout.faceRegions = $0 }
        .onReceive(CustomWidgetCenter.shared.$revision) { widgetRevision = $0 }
    }

    /// Pointer along the bar, from its middle: the middle doesn't move with magnification, the ends do.
    private var pointerFromBarCenter: CGFloat? {
        layout.pointer.map { edge.isVertical ? $0.y - layout.barFrame.midY : $0.x - layout.barFrame.midX }
    }

    private var bar: some View {
        let stack = edge.isVertical
            ? AnyLayout(VStackLayout(alignment: edge == .left ? .leading : .trailing, spacing: DockMetrics.spacing))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: DockMetrics.spacing))
        let scales = magnificationScales()
        let fixed = settings.fixedWorkspaceID(for: screen)
        let own = (workspaces.list.first { $0.id == fixed } ?? workspaces.active).indicator
        let entries = entries
        let indicatorStyle = own.flatMap { IndicatorStyle(rawValue: $0.style) } ?? settings.indicatorStyle
        let indicatorColor = IndicatorColor.color(own?.color ?? settings.indicatorColor)
        _ = widgetRevision
        // On the right side the bar may be reversed: "before" in the list is "after" on screen.
        let reversed = edge == .right && settings.reverseOnRight
        let space = Color.clear.frame(width: size, height: size)
        return stack {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if let gap = layout.gap, gap.id == entry.id, gap.after == reversed { space }
                if let widget = entry.widget {
                    DockWidgetEntryView(
                        entryID: entry.id,
                        widget: widget,
                        span: widget.span(vertical: edge.isVertical),
                        baseSize: size,
                        edge: edge,
                        hovered: showsName(entry.id),
                        dragging: layout.draggingID == entry.id,
                        removing: layout.editing
                    )
                } else {
                DockEntryView(
                    entry: entry,
                    scale: scales[index],
                    baseSize: size,
                    edge: edge,
                    hovered: showsName(entry.id),
                    launching: store.launching.contains(entry.id),
                    dragging: layout.draggingID == entry.id,
                    dropTarget: layout.dropTargetID == entry.id,
                    trashFull: store.trashFull,
                    iconRevision: icons.revision,
                    showIndicator: settings.showIndicators,
                    indicatorStyle: indicatorStyle,
                    indicatorColor: indicatorColor,
                    // A browser profile shares the process with the others: the count would be the whole browser's.
                    windowCount: entry.app.flatMap { app in BrowserPin(app.url) == nil ? app.pid.flatMap { windows.counts[$0] } : nil } ?? 1,
                    badge: settings.showBadges ? badge(of: entry) : nil,
                    thumbnail: { if case .window(let w) = entry.kind { return minimized.thumbnails[w.key] } else { return nil } }(),
                    concealed: { if case .window(let w) = entry.kind { return minimized.hiddenTiles.contains(w.key) } else { return false } }(),
                    removing: layout.editing && entry.isRemovable
                )
                .modifier(DockEntryAccessibility(entry: entry, layout: layout))
                }
                if let gap = layout.gap, gap.id == entry.id, gap.after != reversed { space }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: entries.map(\.id))
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: layout.gap)
        .padding(DockMetrics.padding)
        .dockThemed()
        .background(DockBarBackground(cornerRadius: (size + DockMetrics.padding * 2) * 0.3, vertical: edge.isVertical,
                                      thickness: size + DockMetrics.padding * 2, revealed: layout.revealed,
                                      pointer: pointerFromBarCenter, seam: layout.seam))
        // After the background: the bar grows and shrinks on the same curve as the icons.
        .modifier(DockMagnificationAnimation(active: layout.magnifies(settings.magnify)))
        .modifier(DockTopLayers(edge: edge) {
            // Pets only with the dock at the bottom.
            if settings.pet != .none, !edge.isVertical {
                PetLayer(stage: layout.pet, kind: settings.pet, revealed: layout.revealed)
                    .offset(y: -PetStage.height)
            }
        })
        // The name layer stays outside the bar's `dockThemed`: its font is that of the theme in use.
        .environment(\.dockTheme, settings.theme)
        .background(GeometryReader { geo in
            Color.clear.preference(key: DockFramesKey.self, value: [DockRootView.barKey: geo.frame(in: .named("dock"))])
        })
    }

    private func showsName(_ id: String) -> Bool { layout.showsName(id, launching: store.launching) }

    /// The app's, or the first one there is in a group.
    private func badge(of entry: DockEntry) -> String? {
        if case .group(_, let group, _) = entry.kind { return group.apps.lazy.compactMap { badges.badges[$0] }.first }
        return entry.app.flatMap { badges.badges[$0.url.standardizedFileURL.path] }
    }

    private var rootAlignment: Alignment {
        switch edge {
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }

    private var edgePadding: Edge.Set {
        switch edge {
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }

    private var hiddenOffset: CGSize {
        guard !layout.revealed else { return .zero }
        let distance = DockMetrics.hiddenDistance(iconSize: size)
        switch edge {
        case .bottom: return CGSize(width: 0, height: distance)
        case .left: return CGSize(width: -distance, height: 0)
        case .right: return CGSize(width: distance, height: 0)
        }
    }

    private func magnificationScales() -> [CGFloat] {
        layout.scales(of: entries, setting: settings.magnify,
                      maxScale: CGFloat(max(1, settings.magnifiedSize / settings.iconSize)), vertical: edge.isVertical)
    }
}

/// The icons take a little longer to grow than to go back.
struct DockMagnificationAnimation: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        content.animation(.easeOut(duration: active ? 0.23 : 0.2), value: active)
    }
}

struct DockEntryView: View {
    let entry: DockEntry
    let scale: CGFloat
    let baseSize: CGFloat
    let edge: DockEdge
    /// This item's name should appear.
    let hovered: Bool
    let launching: Bool
    /// When dragged, the item becomes a gap: what follows the pointer is the `DragGhost`.
    let dragging: Bool
    let dropTarget: Bool
    let trashFull: Bool
    /// Not read here: it makes the item redraw when an icon or the pack changes.
    let iconRevision: Int
    let showIndicator: Bool
    let indicatorStyle: IndicatorStyle
    let indicatorColor: Color?
    let windowCount: Int
    let badge: String?
    var thumbnail: NSImage? = nil
    /// Hidden while the minimize effect animates the window into or out of the item.
    var concealed = false
    /// Edit mode, on an item that can be removed.
    var removing = false

    var body: some View {
        Group {
            if entry.kind == .separator {
                separator
            } else {
                icon
            }
        }
        .overlay(alignment: .topLeading) { if removing { EditBadgeView(size: baseSize) } }
        .opacity(dragging ? 0 : 1)
        .background(GeometryReader { geo in
            Color.clear.preference(key: DockFramesKey.self, value: [entry.id: geo.frame(in: .named("dock"))])
        })
    }

    private var separator: some View {
        let line = Rectangle().fill(Color.primary.opacity(0.25))
        return Group {
            if edge.isVertical {
                line.frame(width: baseSize * 0.7, height: 1)
                    .frame(width: baseSize, height: DockMetrics.separatorSlot)
            } else {
                line.frame(width: 1, height: baseSize * 0.7)
                    .frame(width: DockMetrics.separatorSlot, height: baseSize)
            }
        }
        // A fully transparent pixel lets the click through to the window below.
        .background(Color.black.opacity(0.02))
    }

    private var icon: some View {
        let big = baseSize * scale
        return TimelineView(.animation(paused: !launching)) { context in
            artwork(size: big)
                .frame(width: big, height: big)
                // The frame of the icon at rest, without the bounce: the name keeps its distance from it.
                .anchorPreference(key: DockNameKey.self, value: .bounds) { [hovered] bounds in
                    hovered ? DockName(id: entry.id, title: entry.title, icon: bounds, silent: entry.speaksTitle) : nil
                }
                .overlay {
                    if dropTarget {
                        RoundedRectangle(cornerRadius: big * 0.22).fill(Color.white.opacity(0.25))
                    }
                }
                .overlay(alignment: .topTrailing) { badgeView(size: big) }
                .offset(bounce(at: context.date))
        }
        .opacity(concealed ? 0 : 1)
        .frame(
            width: edge.isVertical ? baseSize : big,
            height: edge.isVertical ? big : baseSize,
            alignment: iconAlignment
        )
        .overlay(alignment: iconAlignment) { indicator }
    }

    @ViewBuilder private func artwork(size: CGFloat) -> some View {
        if case .window(let window) = entry.kind {
            MinimizedTile(thumbnail: thumbnail, appIcon: IconCache.shared.icon(for: window.appURL), size: size)
        } else if case .group(_, let group, _) = entry.kind {
            GroupTile(group: group, size: size)
        } else {
            image.resizable().interpolation(.high)
        }
    }

    private var image: Image {
        switch entry.kind {
        case .app(let item): return Image(nsImage: IconCache.shared.icon(for: item.url))
        case .folder(let url), .file(let url), .link(let url, _): return Image(nsImage: IconCache.shared.icon(for: url))
        case .trash: return Image(nsImage: IconCache.shared.trash(full: trashFull))
        case .window(let w): return Image(nsImage: IconCache.shared.icon(for: w.appURL))
        case .group, .separator, .widget: return Image(nsImage: NSImage())
        }
    }

    private var iconAlignment: Alignment {
        switch edge {
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }

    private var running: Bool {
        if case .group(_, _, let running) = entry.kind { return running }
        return entry.app?.isRunning ?? false
    }

    @ViewBuilder private var indicator: some View {
        if showIndicator, running {
            let dot = DockIndicator(style: indicatorStyle, color: indicatorColor, count: windowCount,
                                    dimmed: entry.app?.isHidden ?? false, vertical: edge.isVertical)
            switch edge {
            case .bottom: dot.offset(y: 6)
            case .left: dot.offset(x: -6)
            case .right: dot.offset(x: 6)
            }
        }
    }

    @ViewBuilder private func badgeView(size: CGFloat) -> some View {
        if let badge {
            let height = max(16, size * 0.34)
            Text(badge.count > 4 ? String(badge.prefix(3)) + "…" : badge)
                .font(.system(size: height * 0.62, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, height * 0.28)
                .frame(minWidth: height, minHeight: height)
                .background(Capsule().fill(Color(red: 1, green: 0.23, blue: 0.19)))
                .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                .fixedSize()
                .offset(x: height * 0.25, y: -height * 0.15)
        }
    }

    private func bounce(at date: Date) -> CGSize {
        guard launching else { return .zero }
        let height = abs(sin(date.timeIntervalSinceReferenceDate * .pi * 1.8)) * baseSize * 0.4
        switch edge {
        case .bottom: return CGSize(width: 0, height: -height)
        case .left: return CGSize(width: height, height: 0)
        case .right: return CGSize(width: -height, height: 0)
        }
    }
}

/// Widget in the dock: the face doesn't magnify (stays legible and still), but shows the name on hover.
struct DockWidgetEntryView: View {
    let entryID: String
    let widget: DockWidget
    let span: CGFloat
    let baseSize: CGFloat
    let edge: DockEdge
    let hovered: Bool
    let dragging: Bool
    var removing = false

    var body: some View {
        DockWidgetFace(widget: widget, size: baseSize, vertical: edge.isVertical)
            .id(span)
            .anchorPreference(key: DockNameKey.self, value: .bounds) { [hovered] bounds in
                hovered ? DockName(id: entryID, title: widget.title, icon: bounds) : nil
            }
            .overlay(alignment: .topLeading) { if removing { EditBadgeView(size: baseSize) } }
            .opacity(dragging ? 0 : 1)
            .background(GeometryReader { geo in
                Color.clear.preference(key: DockFramesKey.self, value: [entryID: geo.frame(in: .named("dock"))])
            })
    }
}

/// Minimized window in the dock: a thumbnail of the window with the app icon in the corner, as in Apple's
/// Dock.
/// Without a thumbnail (no Screen Recording), a card with the app icon.
struct MinimizedTile: View {
    let thumbnail: NSImage?
    let appIcon: NSImage
    let size: CGFloat

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: size * 0.06, style: .continuous))
                        .shadow(color: .black.opacity(0.3), radius: size * 0.04, y: size * 0.02)
                } else {
                    RoundedRectangle(cornerRadius: size * 0.12, style: .continuous)
                        .fill(Color.primary.opacity(0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: size * 0.12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                        )
                        .padding(size * 0.08)
                }
            }
            .frame(width: size, height: size)
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: size * 0.42, height: size * 0.42)
                .offset(x: size * 0.04, y: size * 0.04)
        }
        .frame(width: size, height: size)
    }
}

private extension DockEntry {
    /// The item itself already tells VoiceOver the title: the visible name doesn't repeat it.
    var speaksTitle: Bool {
        switch kind {
        case .app, .trash: return true
        default: return false
        }
    }
}

/// Only apps and the Trash, which have the merged menu: VoiceOver presses the item and opens the menu
/// (VO+Shift+M).
private struct DockEntryAccessibility: ViewModifier {
    let entry: DockEntry
    let layout: DockLayoutModel

    @ViewBuilder func body(content: Content) -> some View {
        if entry.speaksTitle {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(entry.title))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { layout.press?(entry.id) }
                .accessibilityAction(.showMenu) { layout.showMenu?(entry.id) }
        } else {
            content
        }
    }
}
