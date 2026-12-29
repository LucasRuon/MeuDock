import AppKit
import SwiftUI

enum DockWindowLevels {
    static let bar = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
    static let aboveBar = NSWindow.Level(rawValue: bar.rawValue + 1)
    // Keep covering the system animation at its existing absolute level.
    static let frozenBackground = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
}

final class DockPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Receives clicks and dragging directly in AppKit: the panel never becomes the active window,
/// and the first click already has to count.
final class DockHostingView: NSHostingView<DockRootView> {
    weak var controller: DockPanelController?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Over the pet SwiftUI has nothing clickable: without this the click doesn't arrive.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if controller?.isOverPet(convert(point, from: superview)) == true { return self }
        return super.hitTest(point)
    }
    override func mouseDown(with event: NSEvent) { controller?.mouseDown(event) }
    override func mouseDragged(with event: NSEvent) { controller?.mouseDragged(event) }
    override func mouseUp(with event: NSEvent) { controller?.mouseUp(event) }
    override func rightMouseDown(with event: NSEvent) { controller?.rightMouseDown(event) }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        controller?.dragUpdated(sender) ?? []
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        controller?.dragUpdated(sender) ?? []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { controller?.dragEnded() }
    override func draggingEnded(_ sender: NSDraggingInfo) { controller?.dragEnded() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        controller?.performDrop(sender) ?? false
    }
}

/// One dock panel on one screen.
final class DockPanelController: NSObject {
    let screen: NSScreen
    let panel: DockPanel
    private let host: DockHostingView
    private let layout = DockLayoutModel()
    private let settings = DockSettings.shared
    private let store = DockStore.shared
    /// This screen's position (the panels are recreated when it changes).
    private let edge: DockEdge
    /// Workspace this screen always shows, if it isn't the active one. With one, its dock is for use only:
    /// arranging the items would change the active workspace, which isn't the one on view.
    private var workspaceID: String? { settings.fixedWorkspaceID(for: screen) }
    private var entries: [DockEntry] { store.entries(of: workspaceID) }
    private var editable: Bool { workspaceID == nil }
    private func entry(_ id: String) -> DockEntry? { entries.first { $0.id == id } }

    private var hideWork: DispatchWorkItem?
    private var downPoint: CGPoint?
    private var downID: String?
    private var isDragging = false
    private var externalDrag = false
    /// From the center of the dragged item to the pointer, so the icon doesn't jump when picked up.
    private var grab = CGSize.zero
    private var ghost: (image: NSImage, size: NSSize)?
    /// The wait while someone holds an item before entering edit mode; `held` is the click that entered it.
    private var holdWork: DispatchWorkItem?
    private var held = false
    /// Clicks outside the dock, to end edit mode: those in other apps and those in our own windows.
    private var clickMonitors: [Any] = []
    private var menuOpen = false
    /// Separator being dragged: where the mouse was (on screen) and the icon size at that moment.
    private var resize: (start: NSPoint, chosen: Double, shown: Double)?
    private var resizeCursorShown = false
    /// While the separator is being dragged, maximized windows aren't moved at every step.
    private(set) static var isResizing = false
    private let previews = WindowPreviewController()
    private var spaceObservers: [NSObjectProtocol] = []
    /// This dock's screen is showing an app in full screen.
    private var isFullScreen = false
    /// The dock hides when the mouse leaves.
    private var hides: Bool { settings.autohide || (settings.hideInFullScreen && isFullScreen) }
    private var previewCandidate: String?
    private var candidateSince = Date()
    private var previewLeftAt: Date?
    private var debugPreviewUntil = Date.distantPast
    private var debugObserver: NSObjectProtocol?
    /// Fake pointer for debugging, in screen coordinates.
    private var debugHover: (point: NSPoint, until: Date)?
    private var debugHoverWork: DispatchWorkItem?
    private var debugHoverObserver: NSObjectProtocol?

    static func makePanel() -> DockPanel {
        let panel = DockPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = DockWindowLevels.bar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true
        return panel
    }

    init(screen: NSScreen) {
        self.screen = screen
        edge = DockSettings.shared.edge(for: screen)
        panel = Self.makePanel()
        host = DockHostingView(rootView: DockRootView(store: store, settings: settings, layout: layout, edge: edge, screen: screen, badges: BadgeStore.shared, minimized: MinimizedWindowStore.shared))
        super.init()
        layout.iconSize = DockFit.iconSize(entries: entries, screen: screen)
        host.controller = self
        layout.press = { [weak self] id in
            guard let self else { return }
            self.store.click(id, modifiers: [], in: self.workspaceID)
        }
        layout.showMenu = { [weak self] id in self?.openMenuPanel(id) }
        host.registerForDraggedTypes([.fileURL, .URL])
        panel.contentView = host
        isFullScreen = SpaceMap.showsFullScreen(screen)
        layout.revealed = !hides
        // Switching Spaces, or the full-screen app quitting (which doesn't always switch Spaces).
        spaceObservers = [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didTerminateApplicationNotification].map { name in
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.checkFullScreen()
                // The window of the one that quit may take a moment to disappear.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.checkFullScreen() }
            }
        }
        updateFrame()
        panel.orderFrontRegardless()
        // By event, not by polling in `tick`: a trackpad tap releases before the next frame.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        clickMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in self?.endEditingIfOutside() },
            NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                self?.endEditingIfOutside()
                return event
            },
        ].compactMap { $0 }
        if Self.debug {
            // Testing without touching the mouse: distributed notification "MeuDock.debugPreview" with the app path.
            debugObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("MeuDock.debugPreview"), object: nil, queue: .main
            ) { [weak self] note in
                guard let self, let path = note.object as? String else { return }
                self.debugPreviewUntil = Date().addingTimeInterval(6)
                self.showPreview(for: DockStore.appID(URL(fileURLWithPath: path)))
            }
            // "MeuDock.debugHover" with the item id (or the app path): for 20 s the dock acts as if the pointer
            // were at its center. An empty object ends it.
            debugHoverObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("MeuDock.debugHover"), object: nil, queue: .main
            ) { [weak self] note in
                self?.debugHover(note.object as? String ?? "")
            }
        }
    }

    func close() {
        holdWork?.cancel()
        clickMonitors.forEach(NSEvent.removeMonitor)
        endResize()
        if isDragging { DragGhost.shared.hide() }
        if resizeCursorShown { ResizeCursor.reset() }
        spaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        if let debugObserver { DistributedNotificationCenter.default().removeObserver(debugObserver) }
        if let debugHoverObserver { DistributedNotificationCenter.default().removeObserver(debugHoverObserver) }
        previews.hide()
        previews.panel.orderOut(nil)
        panel.orderOut(nil)
    }

    func updateFrame() {
        let f = screen.frame
        let thickness = DockLabelLayout.thickness(iconSize: settings.iconSize, maxIconSize: settings.maxIconSize, edge: edge)
        let rect: NSRect
        switch edge {
        case .bottom: rect = NSRect(x: f.minX, y: f.minY, width: f.width, height: thickness)
        case .left: rect = NSRect(x: f.minX, y: f.minY, width: thickness, height: f.height)
        case .right: rect = NSRect(x: f.maxX - thickness, y: f.minY, width: thickness, height: f.height)
        }
        panel.setFrame(rect, display: true)
    }

    // MARK: Geometry (local coordinates with the origin at the top left, as in SwiftUI)

    private func local(fromScreen point: NSPoint) -> CGPoint {
        CGPoint(x: point.x - panel.frame.minX, y: panel.frame.maxY - point.y)
    }

    private func local(fromWindow point: NSPoint) -> CGPoint {
        CGPoint(x: point.x, y: panel.frame.height - point.y)
    }

    private func activeRect(magnified: Bool = true) -> CGRect {
        DockLabelLayout.activeRect(bar: layout.barFrame, overflow: magnified ? magnificationOverflow : 0,
                                   panel: panel.frame.size, edge: edge)
    }

    private func debugHover(_ object: String) {
        debugHoverWork?.cancel()
        debugHover = nil
        let id = layout.frames[object] != nil ? object : DockStore.appID(URL(fileURLWithPath: object))
        // Only on the screen whose dock has the item.
        guard !object.isEmpty, layout.frames[id] != nil else { return }
        layout.revealed = true
        // After the dock appears, and only once: following the icon while it magnifies would make the point wobble.
        let work = DispatchWorkItem { [weak self] in
            guard let self, let frame = self.layout.frames[id] else { return }
            let rect = self.screenRect(fromLocal: frame)
            self.debugHover = (NSPoint(x: rect.midX, y: rect.midY), Date().addingTimeInterval(20))
        }
        debugHoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func endEditingIfOutside() {
        guard layout.editing else { return }
        let mouse = NSEvent.mouseLocation
        if !panel.frame.contains(mouse) || !activeRect().contains(local(fromScreen: mouse)) { layout.editing = false }
    }

    private func checkFullScreen() { isFullScreen = SpaceMap.showsFullScreen(screen) }

    /// How far the magnified icon extends past the bar, at this panel's size.
    private var magnificationOverflow: CGFloat {
        layout.iconSize * CGFloat(settings.maxIconSize / settings.iconSize - 1)
    }

    /// Follows items, screen and settings: the icons shrink so the bar fits.
    private func fit() {
        let size = DockFit.iconSize(entries: entries, screen: screen)
        guard size != layout.iconSize else { return }
        layout.iconSize = size
        // The window guard's reserved area changes along with it. While the separator is being dragged, on any
        // screen, it is only redone on release.
        if !Self.isResizing { WindowGuard.shared.refresh() }
    }

    private func itemID(at point: CGPoint) -> String? {
        guard activeRect().contains(point) else { return nil }
        let vertical = edge.isVertical
        return layout.frames.first { id, frame in
            guard !id.hasPrefix("separator") else { return false }
            return vertical ? (frame.minY...frame.maxY).contains(point.y) : (frame.minX...frame.maxX).contains(point.x)
        }?.key
    }

    /// Separator under the point, with slack on the sides (the line is 1 pt).
    private func separatorID(at point: CGPoint) -> String? {
        guard activeRect().contains(point) else { return nil }
        return layout.frames.first { id, frame in
            id.hasPrefix("separator") && abs(along(point) - middle(frame)) <= DockMetrics.separatorSlot / 2 + 2
        }?.key
    }

    // MARK: Mouse loop (called ~60x per second)

    /// At rest, one frame in this many does the work: enough to pick up what changed without the mouse.
    static let restingStride = 6
    private var restedFrames = 0
    private var lastMouse = NSPoint.zero
    private var wasAway = false

    /// A pointer that stays put, or that keeps moving away from the dock, with nothing in progress.
    static func isResting(still: Bool, away: Bool, busy: Bool) -> Bool { !busy && (still || away) }

    /// Read once: `ProcessInfo.environment` rebuilds the whole dictionary on every access.
    private static let debug = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil

    func tick() {
        let mouse = debugHover.flatMap { Date() < $0.until ? $0.point : nil } ?? NSEvent.mouseLocation
        let away = !panel.frame.contains(mouse) && !atRevealEdge(mouse)
        // Nothing in progress, and a pointer that cannot change what the last full step decided.
        let resting = Self.isResting(still: mouse == lastMouse, away: away && wasAway,
                                     busy: NSEvent.pressedMouseButtons != 0 || isDragging || externalDrag || resize != nil
                                         || previews.isVisible || previewCandidate != nil || debugHover != nil)
        if resting, restedFrames < Self.restingStride - 1 {
            restedFrames += 1
            return
        }
        restedFrames = 0
        lastMouse = mouse
        wasAway = away
        fit()
        let point = local(fromScreen: mouse)
        let overPreview = previews.isVisible && previews.frame.insetBy(dx: -4, dy: -4).contains(mouse)
        let widgetOpen = openWidgetHere
        // The overflow of magnified icons only counts after magnification has started: with the dock at rest, the
        // mouse has to touch the bar. With a panel open the icons are at rest.
        let magnified = layout.follow(openPanel: widgetOpen ? WidgetPanelController.shared.content?.entryID : nil,
                                      clickPending: downPoint != nil || menuOpen, overPreview: overPreview)
        let zone = activeRect(magnified: magnified)
        // Over the agents capsule, the mouse belongs to it: no magnifying and no holding the click.
        let over = panel.frame.contains(mouse) && zone.contains(point) && !MainActor.assumeIsolated { LiveActivityCenter.shared.covers(mouse) }
        // Over the pet: accepts the click, without magnifying the icons under it.
        let overPet = isOverPet(point)
        // A menu opened in the middle of a separator drag swallows the `mouseUp`.
        if resize != nil, NSEvent.pressedMouseButtons & 1 == 0 { endResize() }
        // While dragging (dock item, outside file or app from a group) the bar has no magnification.
        let arranging = isDragging || externalDrag || layout.gap != nil
        let busy = arranging || menuOpen || resize != nil
        // With a panel joined on top, the pet goes underneath it and the bar's edge opens there.
        if layout.barFrame != .zero {
            let bar = screenRect(fromLocal: layout.barFrame)
            layout.pet.cover(widgetOpen && edge == .bottom ? WidgetPanelController.shared.fusedContour : nil, bar: bar)
            let gap = widgetOpen ? WidgetPanelController.shared.fusedSeam(bar: bar) : nil
            if gap != layout.seam.gap { layout.seam.gap = gap }
        }

        if hides {
            if over || overPet || overPreview || busy || layout.editing || widgetOpen || atRevealEdge(mouse) {
                hideWork?.cancel(); hideWork = nil
                if !layout.revealed { layout.revealed = true }
            } else if layout.revealed && hideWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    self?.layout.revealed = false
                    self?.hideWork = nil
                }
                hideWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
            }
        } else if !layout.revealed {
            layout.revealed = true
        }

        let interactive = layout.revealed && (over || overPet || busy)
        if panel.ignoresMouseEvents == interactive { panel.ignoresMouseEvents = !interactive }

        let onSeparator = resize != nil || (interactive && !overPet && !busy && separatorID(at: point) != nil)
        if onSeparator {
            ResizeCursor.set(vertical: edge.isVertical)
        } else if resizeCursorShown {
            ResizeCursor.reset()
        }
        resizeCursorShown = onSeparator

        // With a menu open the pointer and the hovered item stay as they were, so no name shows. The icons are at
        // rest because of `openWidgetID`, not because of this.
        let frozen = menuOpen || openMenuID != nil
        let pointer: CGPoint? = interactive && !overPet && resize == nil && !layout.editing && !arranging ? point : nil
        layout.track(pointer, frozen: frozen)
        let hovered = interactive && !overPet && !busy && !frozen && !layout.editing ? itemID(at: point) : nil
        if layout.revealed, !busy, layout.barFrame != .zero, panel.frame.contains(mouse) {
            layout.pet.pointerMoved(CGPoint(x: point.x - layout.barFrame.minX,
                                            y: point.y - layout.barFrame.minY + PetStage.height))
        }
        if Self.debug, Int(Date().timeIntervalSince1970 * 60) % 60 == 0 {
            NSLog("MeuDock debug mouse=\(mouse) local=\(point) panel=\(panel.frame) bar=\(layout.barFrame) active=\(activeRect()) over=\(over) frames=\(layout.frames.count) hovered=\(hovered ?? "-") item=\(hovered.flatMap { layout.frames[$0] } ?? .zero) label=\(layout.labelFrame)")
        }
        if hovered != layout.hoveredID { layout.hoveredID = hovered }
        // The app with the open menu left the dock (quit without being pinned): the panel leaves too.
        if let menu = openMenuID, entry(menu) == nil { WidgetPanelController.shared.close() }
        updatePreview(hovered: hovered, overPreview: overPreview, mouse: mouse)
    }

    // MARK: Window previews

    private func updatePreview(hovered: String?, overPreview: Bool, mouse: NSPoint) {
        if Date() < debugPreviewUntil { return }
        // The preview also closes on its own (window chosen, app with no windows): without this the name would
        // stay hidden.
        if !previews.isVisible, layout.previewID != nil { layout.previewID = nil }
        guard settings.windowPreviews, layout.revealed, !isDragging, !externalDrag, layout.gap == nil, !menuOpen,
              openMenuID == nil else {
            hidePreview()
            return
        }
        if overPreview || (previews.isVisible && inGap(mouse)) {
            previewLeftAt = nil
            return
        }
        let target = hovered.flatMap { id in entry(id)?.app?.isRunning == true ? id : nil }
        if let target {
            previewLeftAt = nil
            if previews.entryID == target { return }
            if previewCandidate != target {
                previewCandidate = target
                candidateSince = Date()
            }
            // With a bubble already open, switching apps is immediate, as in Apple's Dock.
            let ready = previews.isVisible || Date().timeIntervalSince(candidateSince) >= settings.previewDelay
            if ready { showPreview(for: target) }
            return
        }
        previewCandidate = nil
        guard previews.isVisible else { return }
        if let left = previewLeftAt {
            if Date().timeIntervalSince(left) > 0.25 { hidePreview() }
        } else {
            previewLeftAt = Date()
        }
    }

    /// Strip between the icon and the bubble, so the mouse can cross without closing the preview.
    private func inGap(_ mouse: NSPoint) -> Bool {
        guard let id = previews.entryID, let frame = layout.frames[id] else { return false }
        let icon = screenRect(fromLocal: frame)
        let bubble = previews.frame
        let gap: NSRect
        switch edge {
        case .bottom: gap = NSRect(x: icon.minX, y: icon.maxY, width: icon.width, height: max(bubble.minY - icon.maxY, 0))
        case .left: gap = NSRect(x: icon.maxX, y: icon.minY, width: max(bubble.minX - icon.maxX, 0), height: icon.height)
        case .right: gap = NSRect(x: bubble.maxX, y: icon.minY, width: max(icon.minX - bubble.maxX, 0), height: icon.height)
        }
        return gap.insetBy(dx: -6, dy: -2).contains(mouse)
    }

    /// On-screen frame of a dock item, if the dock is showing.
    func screenFrame(ofEntry id: String) -> NSRect? {
        guard layout.revealed, let frame = layout.frames[id], frame.width > 1 else { return nil }
        return screenRect(fromLocal: frame)
    }

    /// On-screen frame of the bar, if the dock is showing.
    func barScreenFrame() -> NSRect? {
        guard layout.revealed, layout.barFrame.width > 1 else { return nil }
        return screenRect(fromLocal: layout.barFrame)
    }

    /// Where the bar sits when it appears, even with the dock hidden now.
    func revealedBarFrame() -> NSRect? {
        guard layout.barFrame.width > 1 else { return nil }
        let rect = screenRect(fromLocal: layout.barFrame)
        if layout.revealed { return rect }
        let distance = DockMetrics.hiddenDistance(iconSize: layout.iconSize)
        switch edge {
        case .bottom: return rect.offsetBy(dx: 0, dy: distance)
        case .left: return rect.offsetBy(dx: distance, dy: 0)
        case .right: return rect.offsetBy(dx: -distance, dy: 0)
        }
    }

    /// With the dock hidden, the destination is the middle of the edge.
    func edgeTarget() -> NSRect {
        let f = screen.frame
        let s = layout.iconSize
        switch edge {
        case .bottom: return NSRect(x: f.midX - s / 2, y: f.minY - s / 2, width: s, height: s)
        case .left: return NSRect(x: f.minX - s / 2, y: f.midY - s / 2, width: s, height: s)
        case .right: return NSRect(x: f.maxX - s / 2, y: f.midY - s / 2, width: s, height: s)
        }
    }

    private func screenRect(fromLocal rect: CGRect) -> NSRect {
        NSRect(x: panel.frame.minX + rect.minX, y: panel.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    private func showPreview(for id: String) {
        guard let app = entry(id)?.app, let frame = layout.frames[id] else { return }
        let icon = screenRect(fromLocal: frame)
        let bar = screenRect(fromLocal: layout.barFrame)
        let lift = magnificationOverflow + 8
        let point: CGPoint
        switch edge {
        case .bottom: point = CGPoint(x: icon.midX, y: bar.maxY + lift)
        case .left: point = CGPoint(x: bar.maxX + lift, y: icon.midY)
        case .right: point = CGPoint(x: bar.minX - lift, y: icon.midY)
        }
        if previews.show(entryID: id, app: app, at: point, edge: edge, screen: screen) {
            layout.previewID = id
        } else {
            layout.previewID = nil
            // No windows: try again shortly, without querying Accessibility at every frame.
            candidateSince = Date().addingTimeInterval(1)
        }
        previewCandidate = id
    }

    private func hidePreview() {
        previewLeftAt = nil
        if previews.isVisible || previews.entryID != nil { previews.hide() }
        if layout.previewID != nil { layout.previewID = nil }
    }

    private func atRevealEdge(_ mouse: NSPoint) -> Bool {
        let f = screen.frame
        let bar = activeRect()
        switch edge {
        case .bottom:
            let x = mouse.x - f.minX
            return mouse.y <= f.minY + 1 && x >= bar.minX - 20 && x <= bar.maxX + 20
        case .left:
            let y = f.maxY - mouse.y
            return mouse.x <= f.minX + 1 && y >= bar.minY - 20 && y <= bar.maxY + 20
        case .right:
            let y = f.maxY - mouse.y
            return mouse.x >= f.maxX - 1 && y >= bar.minY - 20 && y <= bar.maxY + 20
        }
    }

    // MARK: Clicks and dragging

    /// Above the bar, on top of the pet (local coordinates).
    func isOverPet(_ point: CGPoint) -> Bool {
        edge == .bottom && point.y < layout.barFrame.minY && layout.petRect.contains(point)
    }

    func mouseDown(_ event: NSEvent) {
        let point = local(fromWindow: event.locationInWindow)
        hidePreview()
        if isOverPet(point) {
            downPoint = nil
            downID = nil
            closeWidget(unless: nil)
            layout.pet.strike()
            return
        }
        if separatorID(at: point) != nil {
            downPoint = nil
            downID = nil
            layout.heldAtRest = closeWidget(unless: nil)
            if event.modifierFlags.contains(.control) {
                pop(DockMenus.separatorMenu(screen: screen), event: event)
            } else {
                resize = (NSEvent.mouseLocation, settings.iconSize, Double(layout.iconSize))
                Self.isResizing = true
            }
            return
        }
        previewCandidate = itemID(at: point)
        candidateSince = .distantFuture
        downPoint = point
        downID = itemID(at: point)
        isDragging = false
        held = false
        // The fused menu closes on a click even on its own item; with ⌃, `showMenu` on `mouseUp` decides.
        let kept = openMenuID != nil && !event.modifierFlags.contains(.control) ? nil : downID
        layout.heldAtRest = closeWidget(unless: kept)
        holdWork?.cancel()
        guard editable, !layout.editing, !event.modifierFlags.contains(.control),
              let id = downID, entry(id)?.isRemovable == true else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isDragging, self.downID == id, NSEvent.pressedMouseButtons & 1 != 0 else { return }
            self.held = true
            self.hidePreview()
            self.layout.editing = true
        }
        holdWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// A click elsewhere on the dock closes the open panel. True if it closed one of this dock's.
    @discardableResult
    private func closeWidget(unless id: String?) -> Bool {
        guard let open = WidgetPanelController.shared.content, id != open.entryID else { return false }
        let here = openWidgetHere
        WidgetPanelController.shared.close()
        return here
    }

    /// Dragging the separator away from the edge makes the icons bigger; toward it, smaller.
    private func dragSeparator(from start: (start: NSPoint, chosen: Double, shown: Double)) {
        let mouse = NSEvent.mouseLocation
        let delta: CGFloat
        switch edge {
        case .bottom: delta = mouse.y - start.start.y
        case .left: delta = mouse.x - start.start.x
        case .right: delta = start.start.x - mouse.x
        }
        // Starts from the size on view: with shrunken icons, making them smaller counts from the first point.
        // Without making them smaller, the chosen size never drops to the shrunken one.
        let dragged = start.shown + Double(delta)
        let target = delta < 0 ? dragged : max(start.chosen, dragged)
        let range = DockSettings.iconSizes
        let size = min(max((target / 2).rounded() * 2, range.lowerBound), range.upperBound)
        if size != settings.iconSize { settings.iconSize = size }
    }

    private func endResize() {
        guard resize != nil else { return }
        resize = nil
        Self.isResizing = false
        WindowGuard.shared.refresh()
    }

    func mouseDragged(_ event: NSEvent) {
        if let resize { dragSeparator(from: resize); return }
        guard editable, let id = downID, let start = downPoint, let entry = self.entry(id) else { return }
        let point = local(fromWindow: event.locationInWindow)
        guard entry.widget != nil || (entry.itemURL != nil && entry.itemURL?.standardizedFileURL.path != finderURL.path) else { return }
        if !isDragging {
            guard hypot(point.x - start.x, point.y - start.y) > 5 else { return }
            holdWork?.cancel()
            // Before the item becomes the gap: it is what will follow the pointer.
            if let frame = layout.frames[id] {
                let rect = screenRect(fromLocal: frame), from = screenPoint(fromLocal: start)
                grab = CGSize(width: rect.midX - from.x, height: rect.midY - from.y)
                ghost = ghostImage(entry, frame: frame)
            }
            // Dragging the item (or another one) closes the panel: its anchor moves.
            WidgetPanelController.shared.close()
            isDragging = true
            layout.draggingID = id
        }
        // Closing the panel may have deleted the item (empty group): without this it would come back unregistered.
        guard self.entry(id) != nil else { return }
        let outside = !activeRect().insetBy(dx: -12, dy: -12).contains(point)
        layout.dragOutside = outside
        if let ghost {
            let mouse = NSEvent.mouseLocation
            // Half faded where releasing removes the item from the dock.
            DragGhost.shared.show(ghost.image, size: ghost.size,
                                  center: NSPoint(x: mouse.x + grab.width, y: mouse.y + grab.height),
                                  alpha: outside && entry.isRemovable ? 0.5 : 1)
        }
        guard !outside else { layout.dropTargetID = nil; return }
        reorder(entry, toward: point)
    }

    /// The image that follows the pointer: the icon, the group's thumbnails or a snapshot of the widget's face.
    private func ghostImage(_ entry: DockEntry, frame: CGRect) -> (image: NSImage, size: NSSize)? {
        let side = layout.iconSize
        let square = NSSize(width: side, height: side)
        switch entry.kind {
        case .app(let item): return (IconCache.shared.icon(for: item.url), square)
        case .folder(let url), .file(let url), .link(let url, _): return (IconCache.shared.icon(for: url), square)
        case .group(_, let group, _):
            let scale = screen.backingScaleFactor
            let image = MainActor.assumeIsolated {
                let renderer = ImageRenderer(content: GroupTile(group: group, size: side))
                renderer.scale = scale
                return renderer.nsImage
            }
            return image.map { ($0, square) }
        case .widget:
            // Snapshot of what is on screen: some faces have AppKit parts, which `ImageRenderer` doesn't draw.
            let rect = frame.integral
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
            host.cacheDisplay(in: rect, to: bitmap)
            let image = NSImage(size: rect.size)
            image.addRepresentation(bitmap)
            return (image, rect.size)
        case .trash, .separator, .window: return nil
        }
    }

    private func screenPoint(fromLocal point: CGPoint) -> NSPoint {
        NSPoint(x: panel.frame.minX + point.x, y: panel.frame.maxY - point.y)
    }

    /// Position along the bar.
    private func along(_ point: CGPoint) -> CGFloat { edge.isVertical ? point.y : point.x }
    private func middle(_ frame: CGRect) -> CGFloat { edge.isVertical ? frame.midY : frame.midX }
    private func length(_ frame: CGRect) -> CGFloat { edge.isVertical ? frame.height : frame.width }
    /// Whether position `a` comes before `b` in list order, which on the right may be reversed on screen.
    private func precedes(_ a: CGFloat, _ b: CGFloat) -> Bool {
        edge == .right && settings.reverseOnRight ? a > b : a < b
    }

    private func reorder(_ entry: DockEntry, toward point: CGPoint) {
        let along = along(point)
        let section = entries.filter { other in
            if entry.widget != nil { return other.widget != nil }
            // Folders, files and links move on both sides; apps and groups, only among the apps.
            if entry.canSitByTrash { return other.itemURL != nil || other.kind == .trash }
            guard let url = other.itemURL else { return false }
            return !DockStore.contains(store.folders, url)
        }
        var nearest: (entry: DockEntry, frame: CGRect)?
        var best = CGFloat.greatestFiniteMagnitude
        for other in section {
            guard let frame = layout.frames[other.id] else { continue }
            let distance = abs(along - middle(frame))
            if distance < best { best = distance; nearest = (other, frame) }
        }
        guard let (target, frame) = nearest, target.id != entry.id else { layout.dropTargetID = nil; return }
        if let widget = entry.widget {
            if let index = section.firstIndex(where: { $0.id == target.id }) { DockWidgetStore.shared.move(widget, to: index) }
            return
        }
        // Over the content of another app or group, the dragged app will join it; only after getting past
        // the content do the two swap places.
        var joins = false
        if case .group = target.kind { joins = true }
        if entry.canJoinGroups, joins || target.canJoinGroups, let own = layout.frames[entry.id] {
            if abs(along - middle(frame)) < length(frame) * 0.3 {
                layout.dropTargetID = target.id
                return
            }
            layout.dropTargetID = nil
            if (middle(frame) - middle(own)) * (along - middle(frame)) < 0 { return }
        } else {
            layout.dropTargetID = nil
        }
        guard let url = entry.itemURL else { return }
        // Past the open-apps divider, moving one over another doesn't pin them.
        if WorkspaceStore.shared.active.separatesOpenApps == true, entry.app?.pinned == false, target.app?.pinned == false { return }
        if target.kind == .trash {
            if store.folders.last?.standardizedFileURL.path != url.standardizedFileURL.path {
                store.place(url, side: .trash, at: store.folders.count)
            }
            return
        }
        guard let other = target.itemURL?.standardizedFileURL.path else { return }
        if let index = store.folders.firstIndex(where: { $0.standardizedFileURL.path == other }) {
            store.place(url, side: .trash, at: index)
        } else {
            let index = store.pinned.firstIndex { $0.standardizedFileURL.path == other }
            store.place(url, side: .apps, at: index ?? store.pinned.count)
        }
    }

    func mouseUp(_ event: NSEvent) {
        holdWork?.cancel()
        if resize != nil { endResize(); return }
        defer {
            if isDragging { DragGhost.shared.hide() }
            ghost = nil
            downID = nil; downPoint = nil; isDragging = false
            layout.draggingID = nil; layout.dragOutside = false; layout.dropTargetID = nil
        }
        let point = local(fromWindow: event.locationInWindow)
        if isDragging {
            guard let id = downID, let entry = self.entry(id) else { return }
            if layout.dragOutside {
                // Pulling an app that is only open away from the edge shows its menu.
                if let app = entry.app, !app.pinned, app.isRunning, pulledAway(point) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.openMenuPanel(id) }
                } else if let widget = entry.widget { DockWidgetStore.shared.remove(widget) }
                else if let url = entry.itemURL, entry.app?.pinned != false { store.remove(url) }
            } else if let targetID = layout.dropTargetID, let target = self.entry(targetID), let app = entry.app {
                if let group = store.merge(app.url, into: target) { openGroupSoon(group) }
            }
            return
        }
        if layout.editing {
            // Releasing the click that entered the mode does nothing. After that: ⊖ removes; anything else ends it,
            // without opening anything.
            if !held { editClick(at: point) }
            return
        }
        if downID == nil, downPoint != nil, layout.barFrame.contains(point), !event.modifierFlags.contains(.control) {
            SceneActivity.shared.barClicked()
            return
        }
        guard let id = downID, id == itemID(at: point), let entry = self.entry(id) else { return }
        if event.modifierFlags.contains(.control) {
            showMenu(for: id, event: event)
        } else if case .folder(let url) = entry.kind {
            if store.opensAsMenu(url) { showMenu(for: id, event: event) } else { togglePanel(.folder(url)) }
        } else if case .group(let token, _, _) = entry.kind {
            togglePanel(.group(token))
        } else if let widget = entry.widget {
            // Button drawn on the face (add a glass, trigger a shortcut): doesn't open the panel.
            if layout.revealed, let region = layout.faceRegions.first(where: { $0.action.isButton && $0.frame.contains(point) }) {
                closeWidget(unless: nil)
                if !region.action.run() { togglePanel(.widget(widget)) }
            } else {
                togglePanel(.widget(widget))
            }
        } else {
            store.click(id, modifiers: event.modifierFlags, in: workspaceID)
        }
    }

    private func editClick(at point: CGPoint) {
        let size = layout.iconSize
        let hit = entries.first { entry in
            guard entry.isRemovable, let frame = layout.frames[entry.id] else { return false }
            let center = EditBadge.center(in: frame, size: size)
            return hypot(point.x - center.x, point.y - center.y) <= EditBadge.diameter(size) / 2 + 2
        }
        guard let hit else { layout.editing = false; return }
        if let widget = hit.widget { DockWidgetStore.shared.remove(widget) }
        else if let url = hit.itemURL { store.remove(url) }
        // The widget list is only rebuilt on the next pass: what has just left doesn't count.
        if !entries.contains(where: { $0.isRemovable && $0.id != hit.id }) { layout.editing = false }
    }

    /// Opens the group's panel after the bar finishes arranging itself.
    private func openGroupSoon(_ token: URL) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.entry(DockStore.groupID(token)) != nil else { return }
            self.togglePanel(.group(token))
        }
    }

    func rightMouseDown(_ event: NSEvent) {
        // A menu in the middle of a drag would swallow the `mouseUp`, and the icon would be left loose on screen.
        guard !isDragging else { return }
        let point = local(fromWindow: event.locationInWindow)
        layout.editing = false
        let id = isOverPet(point) ? nil : separatorID(at: point) ?? itemID(at: point)
        // Another click on the item with the open menu closes the panel.
        if let id, id == openMenuID { WidgetPanelController.shared.close(); return }
        layout.heldAtRest = closeWidget(unless: nil)
        // Over the pet there is no icon in view: the menu is the bar's (which has "Pet").
        if let id {
            showMenu(for: id, event: event)
        } else {
            pop(DockMenus.barMenu(screen: screen), event: event)
        }
    }

    // MARK: Widget and folder panels

    /// The open panel has left this dock.
    private var openWidgetHere: Bool {
        WidgetPanelController.shared.isVisible && WidgetPanelController.shared.screen === screen
    }

    /// The first item in this dock with that widget, on any face.
    func widget(of kind: DockWidgetKind) -> DockWidget? { entries.lazy.compactMap(\.widget).first { $0.kind == kind } }

    /// The first item in this dock on that face.
    func widget(style: WidgetStyle) -> DockWidget? { entries.lazy.compactMap(\.widget).first { $0.style == style } }

    func togglePanel(_ content: DockPanelContent) {
        hidePreview()
        // The icons shrink as the panel opens, so it anchors where the item will be, not where it is magnified.
        guard let bar = barScreenFrame(),
              let item = layout.restingFrame(of: content.entryID, in: entries, setting: settings.magnify,
                                             vertical: edge.isVertical), item.width > 1 else { return }
        WidgetPanelController.shared.toggle(content, at: screenRect(fromLocal: item), bar: restingBar(bar), edge: edge,
                                            screen: screen)
    }

    /// The bar without the stretch from magnification: the joined panel stays open after the mouse leaves
    /// the dock, and its feet can't extend beyond the bar that shrank.
    private func restingBar(_ bar: NSRect) -> NSRect {
        let extra = layout.stretch(of: entries, vertical: edge.isVertical)
        return edge.isVertical ? bar.insetBy(dx: 0, dy: extra / 2) : bar.insetBy(dx: extra / 2, dy: 0)
    }

    private func showMenu(for id: String, event: NSEvent) {
        if id.hasPrefix("separator") { pop(DockMenus.separatorMenu(screen: screen), event: event); return }
        if usesMenuPanel(id) { openMenuPanel(id); return }
        guard let menu = store.menu(for: id, in: workspaceID) else { return }
        pop(menu, event: event)
    }

    /// Apps and the Trash have their menu in a fused panel; other items, in the system menu.
    private func usesMenuPanel(_ id: String) -> Bool {
        switch entry(id)?.kind {
        case .app, .trash: return true
        default: return false
        }
    }

    /// Item in this dock with the open menu.
    private var openMenuID: String? {
        guard openWidgetHere, case .menu(let model) = WidgetPanelController.shared.content else { return nil }
        return model.entryID
    }

    /// Opens (or closes) the app's or the Trash's menu.
    func openMenuPanel(_ id: String) {
        guard let entry = entry(id), usesMenuPanel(id) else { return }
        // When hidden (VoiceOver), the dock appears first: the panel anchors to the bar on view.
        if !layout.revealed {
            layout.revealed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.openMenuPanel(id) }
            return
        }
        guard let menu = store.menu(for: id, in: workspaceID) else { return }
        let title: String, subtitle: String, icon: NSImage
        var items = menu.items
        if let app = entry.app {
            title = entry.title
            subtitle = app.isRunning ? String(localized: "Running (app)", defaultValue: "Running") : String(localized: "Closed")
            icon = IconCache.shared.icon(for: app.url)
            items += [.separator(), ClosureMenuItem(String(localized: "MeuDock Settings"), symbol: "gearshape") {
                AppDelegate.shared?.showSettings()
            }]
        } else {
            title = String(localized: "Trash")
            subtitle = store.trashUnknown ? String(localized: "No access to tell if it has items")
                : store.trashFull ? String(localized: "The Trash has items") : String(localized: "The Trash is empty")
            icon = IconCache.shared.trash(full: store.trashFull)
        }
        togglePanel(.menu(DockMenuModel(entryID: id, title: title, subtitle: subtitle, icon: icon,
                                        items: DockMenuModel.visible(items),
                                        maxHeight: max(screen.visibleFrame.height - 240, 200))))
    }

    /// Released toward the inside of the screen (above the bottom dock, beside the side ones).
    private func pulledAway(_ point: CGPoint) -> Bool {
        switch edge {
        case .bottom: return point.y < layout.barFrame.minY
        case .left: return point.x > layout.barFrame.maxX
        case .right: return point.x < layout.barFrame.minX
        }
    }

    private func pop(_ menu: NSMenu, event: NSEvent) {
        layout.hoveredID = nil
        hidePreview()
        menuOpen = true
        defer { menuOpen = false }
        menu.popUp(positioning: nil, at: host.convert(event.locationInWindow, from: nil), in: host)
    }

    // MARK: Dropping files (Finder) and links (browser)

    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    /// Web address dragged from a browser, with the title if it comes.
    private func webLink(_ info: NSDraggingInfo) -> DockLink? {
        let pasteboard = info.draggingPasteboard
        guard let url = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first,
              url.scheme == "http" || url.scheme == "https",
              let address = DockItems.address(from: url.absoluteString) else { return nil }
        let title = pasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name")) ?? ""
        return DockLink(name: title.isEmpty ? DockItems.name(forAddress: address) : title, address: address)
    }

    private enum DropAction {
        case openWith(URL), intoFolder(URL), trash, intoGroup(DockEntry)
        case insert(DockSide, Int), insertLink(DockLink, DockSide, Int), none
        case sendToContact(ContactPerson, [URL])
        case shelve([URL]), airDrop([URL]), addWidgetLink(DockLink)
    }

    private func dropAction(_ info: NSDraggingInfo) -> DropAction {
        let urls = fileURLs(info)
        let link = urls.isEmpty ? webLink(info) : nil
        guard !urls.isEmpty || link != nil else { return .none }
        let point = local(fromWindow: info.draggingLocation)
        guard acceptsDrop(at: point) else { return .none }
        // Over a face that accepts what comes in the drag, the face keeps the item. The rest goes into the dock.
        if layout.revealed, let region = layout.faceRegions.first(where: { !$0.action.isButton && $0.frame.contains(point) }) {
            switch region.action {
            case .sendTo(let id):
                // Folders and apps aren't sent through Messages.
                let files = urls.filter { !$0.hasDirectoryPath }
                if !files.isEmpty, let person = ContactsStore.shared.person(id: id) { return .sendToContact(person, files) }
            case .shelfDrop where !urls.isEmpty: return .shelve(urls)
            case .airDropDrop:
                let items = urls.isEmpty ? link.flatMap { URL(string: $0.address) }.map { [$0] } ?? [] : urls
                if !items.isEmpty { return .airDrop(items) }
            case .linkDrop:
                if let link { return .addWidgetLink(link) }
            default: break
            }
        }
        let allApps = !urls.isEmpty && urls.allSatisfy { $0.pathExtension == "app" }
        // On an item's content the file acts on it; on the edges, it goes into the dock there.
        if !urls.isEmpty, let id = itemID(at: point), let entry = self.entry(id), let frame = layout.frames[id],
           abs(along(point) - middle(frame)) < length(frame) * 0.3 {
            switch entry.kind {
            case .app(let item) where !allApps: return .openWith(item.url)
            case .folder(let url): return .intoFolder(url)
            case .group where allApps && editable: return .intoGroup(entry)
            case .trash: return .trash
            default: break
            }
        }
        // Fixed workspace: you can drop onto an app, folder or the Trash, not arrange the dock.
        guard editable else { return .none }
        // After the last separator is the Trash side; apps always stay on the apps side.
        let separator = layout.frames["separator"]
        let side: DockSide = !allApps && separator.map { precedes(middle($0), along(point)) } == true ? .trash : .apps
        let index = insertion(side, at: point).index
        if let link { return .insertLink(link, side, index) }
        return .insert(side, index)
    }

    /// Where an item dropped at the point goes: the position in that side's list and the gap that opens for it.
    private func insertion(_ side: DockSide, at point: CGPoint) -> (index: Int, gap: DockGap?) {
        let list = side == .apps ? store.pinned : store.folders
        let shown = entries.filter { entry in entry.itemURL.map { DockStore.contains(list, $0) } == true }
        // Nothing goes before Finder.
        let next = shown.first { entry in
            guard let frame = layout.frames[entry.id], entry.itemURL?.standardizedFileURL.path != finderURL.path else { return false }
            return precedes(along(point), middle(frame))
        }
        // The position in the list, not among the icons on view: Finder may be out of the dock.
        let path = next?.itemURL?.standardizedFileURL.path
        let index = path.flatMap { path in list.firstIndex { $0.standardizedFileURL.path == path } } ?? list.count
        let gap = next.map { DockGap(id: $0.id, after: false) }
            ?? shown.last.map { DockGap(id: $0.id, after: true) }
            // Side still empty: against the Trash, or at the start of the bar for apps (Finder out of the dock).
            ?? entries.first { side == .apps || $0.kind == .trash }.map { DockGap(id: $0.id, after: false) }
        return (index, gap)
    }

    /// App dragged from a group panel: over this dock, opens the gap and returns the position it would take.
    func incomingDrag(at mouse: NSPoint?) -> Int? {
        guard editable, layout.revealed, let mouse, panel.frame.contains(mouse),
              // There is no magnification while dragging, and its overflow would cover the foot of the group panel:
              // releasing there doesn't remove the app.
              case let point = local(fromScreen: mouse), activeRect(magnified: false).contains(point) else {
            if !externalDrag { layout.gap = nil }
            return nil
        }
        let (index, gap) = insertion(.apps, at: point)
        layout.gap = gap
        return index
    }

    private func acceptsDrop(at point: CGPoint) -> Bool {
        DockLabelLayout.acceptsDrop(at: point, panel: panel.frame.size, iconSize: settings.iconSize,
                                    maxIconSize: settings.maxIconSize, edge: edge)
    }

    func dragUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        let point = local(fromWindow: info.draggingLocation)
        // Beside the dock: the panel goes back to ignoring the mouse and the window below receives the drag.
        guard acceptsDrop(at: point) else {
            dragEnded()
            return []
        }
        externalDrag = true
        let action = dropAction(info)
        let target: String?
        switch action {
        case .openWith, .intoFolder, .trash, .intoGroup, .sendToContact, .shelve, .airDrop, .addWidgetLink: target = itemID(at: point)
        default: target = nil
        }
        if target != layout.dropTargetID { layout.dropTargetID = target }
        switch action {
        case .insert(let side, _), .insertLink(_, let side, _): layout.gap = insertion(side, at: point).gap
        case .none: layout.gap = nil
        // Over an item the gap stays where it is: closing it would move the item out from under the pointer.
        default: break
        }
        // The browser may offer only "link" as the operation for an address.
        let allowed = info.draggingSourceOperationMask
        switch action {
        case .openWith, .insert, .insertLink, .intoGroup, .sendToContact, .shelve, .airDrop, .addWidgetLink:
            return allowed.contains(.copy) ? .copy : allowed.contains(.link) ? .link : .generic
        case .intoFolder, .trash: return .move
        case .none: return []
        }
    }

    func dragEnded() {
        externalDrag = false
        layout.dropTargetID = nil
        layout.gap = nil
    }

    func performDrop(_ info: NSDraggingInfo) -> Bool {
        let urls = fileURLs(info)
        defer { dragEnded() }
        switch dropAction(info) {
        case .openWith(let app): store.open(files: urls, with: app)
        case .intoFolder(let folder): store.move(urls, into: folder)
        case .trash: store.moveToTrash(urls)
        case .intoGroup(let entry): urls.forEach { store.merge($0, into: entry) }
        case .insert(let side, let index):
            // Whatever was already before the position leaves and shortens it.
            var next = index
            for url in urls {
                // Apps stay on the apps side, even when dropped along with files next to the Trash.
                if side == .trash, url.pathExtension == "app" { store.pin(url); continue }
                let list = side == .apps ? store.pinned : store.folders
                if let old = list.firstIndex(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }), old < next {
                    next -= 1
                }
                store.place(url, side: side, at: next)
                next += 1
            }
        case .sendToContact(let person, let files): ContactsStore.shared.send(files, to: person)
        case .shelve(let files): ShelfStore.shared.add(files)
        case .airDrop(let items): AirDrop.send(items)
        case .addWidgetLink(let link): WidgetLinkStore.shared.add(link)
        case .insertLink(let link, let side, let index): store.add(link, side: side, at: index)
        case .none: return false
        }
        return true
    }
}

enum DockMenus {
    static func barMenu(screen: NSScreen? = nil) -> NSMenu {
        let settings = DockSettings.shared
        let menu = NSMenu()
        let themes = NSMenuItem(title: String(localized: "Theme"), action: nil, keyEquivalent: "")
        let themeMenu = NSMenu()
        for theme in DockTheme.allCases {
            let item = ClosureMenuItem(theme.title) { settings.theme = theme }
            item.state = settings.theme == theme ? .on : .off
            themeMenu.addItem(item)
        }
        themes.submenu = themeMenu
        menu.addItem(themes)
        let icons = IconStore.shared
        let packs = NSMenuItem(title: String(localized: "Icon pack"), action: nil, keyEquivalent: "")
        let packMenu = NSMenu()
        let choices = [("", String(localized: "None"))] + BuiltInPack.allCases.map { ($0.id, $0.title) }
            + icons.packs.map { ($0, $0) }
        for (id, title) in choices {
            let item = ClosureMenuItem(title) { icons.use(id) }
            item.state = icons.activePack == id ? .on : .off
            packMenu.addItem(item)
        }
        packs.submenu = packMenu
        menu.addItem(packs)
        if settings.theme.hasScene {
            let scene = ClosureMenuItem(String(localized: "Animated scene")) { settings.themeScenes.toggle() }
            scene.state = settings.themeScenes ? .on : .off
            menu.addItem(scene)
        }
        if settings.theme == .christmas, settings.themeScenes, !settings.edge.isVertical, SceneActivity.shared.snow > 0 {
            menu.addItem(ClosureMenuItem(String(localized: "Clear the snow")) { SceneActivity.shared.clearSnow() })
        }
        let pets = NSMenuItem(title: String(localized: "Pet"), action: nil, keyEquivalent: "")
        let petMenu = NSMenu()
        for kind in PetKind.allCases {
            let item = ClosureMenuItem(kind.title) { settings.pet = kind }
            item.state = settings.pet == kind ? .on : .off
            petMenu.addItem(item)
        }
        pets.submenu = petMenu
        menu.addItem(pets)
        let autohide = ClosureMenuItem(String(localized: "Automatically hide")) { settings.autohide.toggle() }
        autohide.state = settings.autohide ? .on : .off
        menu.addItem(autohide)
        let magnify = ClosureMenuItem(String(localized: "Magnification")) { settings.magnify.toggle() }
        magnify.state = settings.magnify ? .on : .off
        menu.addItem(magnify)
        menu.addItem(positionItem(screen: screen))
        menu.addItem(minimizeItem())
        menu.addItem(.separator())
        let add = NSMenuItem(title: String(localized: "Add to Dock"), action: nil, keyEquivalent: "")
        let addMenu = NSMenu()
        addMenu.addItem(ClosureMenuItem(String(localized: "Folder or file…")) { DockItemDialogs.addFiles() })
        addMenu.addItem(ClosureMenuItem(String(localized: "Link…")) { DockItemDialogs.link() })
        addMenu.addItem(ClosureMenuItem(String(localized: "New group")) { DockStore.shared.addGroup() })
        add.submenu = addMenu
        menu.addItem(add)
        menu.addItem(WorkspaceStore.shared.menuItem())
        menu.addItem(ClosureMenuItem(String(localized: "Widgets…")) { AppDelegate.shared?.showSettings(.widgets) })
        addResetOrder(to: menu)
        menu.addItem(ClosureMenuItem(String(localized: "MeuDock Settings…")) { AppDelegate.shared?.showSettings() })
        return menu
    }

    /// Right-click menu on a bar separator.
    static func separatorMenu(screen: NSScreen? = nil) -> NSMenu {
        let settings = DockSettings.shared
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(settings.autohide ? String(localized: "Turn Hiding Off") : String(localized: "Turn Hiding On")) {
            settings.autohide.toggle()
        })
        menu.addItem(ClosureMenuItem(settings.magnify ? String(localized: "Turn Magnification Off") : String(localized: "Turn Magnification On")) {
            settings.magnify.toggle()
        })
        menu.addItem(positionItem(screen: screen))
        menu.addItem(minimizeItem())
        menu.addItem(.separator())
        WorkspaceStore.shared.addWorkspaces(to: menu)
        menu.addItem(.separator())
        let screens = NSMenuItem(title: String(localized: "Show the Dock On"), action: nil, keyEquivalent: "")
        let screenMenu = NSMenu()
        for mode in DockDisplayMode.allCases {
            let item = ClosureMenuItem(mode.title) { settings.displayMode = mode }
            item.state = settings.displayMode == mode ? .on : .off
            screenMenu.addItem(item)
        }
        screenMenu.addItem(.separator())
        screenMenu.autoenablesItems = false
        for other in NSScreen.arranged {
            let shows = settings.showsDock(on: other)
            let item = ClosureMenuItem(other.localizedName) { settings.setShowsDock(!shows, on: other) }
            item.state = shows ? .on : .off
            item.isEnabled = !shows || settings.dockScreens.count > 1
            screenMenu.addItem(item)
        }
        screenMenu.addItem(.separator())
        screenMenu.addItem(ClosureMenuItem(String(localized: "Display Settings…")) { AppDelegate.shared?.showSettings(.screens) })
        screens.submenu = screenMenu
        menu.addItem(screens)
        menu.addItem(ClosureMenuItem(String(localized: "Widgets…")) { AppDelegate.shared?.showSettings(.widgets) })
        addResetOrder(to: menu)
        menu.addItem(ClosureMenuItem(String(localized: "MeuDock Settings…")) { AppDelegate.shared?.showSettings() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(String(localized: "Quit and return to Apple's Dock")) { NSApp.terminate(nil) })
        return menu
    }

    private static func positionItem(screen: NSScreen?) -> NSMenuItem {
        let settings = DockSettings.shared
        let position = NSMenuItem(title: String(localized: "Position on screen"), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for edge in [DockEdge.left, .bottom, .right] {
            let item = ClosureMenuItem(edge.title) { settings.setEdge(edge, on: screen) }
            item.state = (screen.map { settings.edge(for: $0) } ?? settings.edge) == edge ? .on : .off
            submenu.addItem(item)
        }
        position.submenu = submenu
        return position
    }

    private static func minimizeItem() -> NSMenuItem {
        let settings = DockSettings.shared
        let effect = NSMenuItem(title: String(localized: "Minimize effect"), action: nil, keyEquivalent: "")
        let effects = NSMenu()
        for option in MinimizeEffect.allCases {
            let item = ClosureMenuItem(option.title) { settings.minimizeEffect = option }
            item.state = settings.minimizeEffect == option ? .on : .off
            effects.addItem(item)
        }
        effect.submenu = effects
        return effect
    }

    /// Only appears when something is off the default side.
    private static func addResetOrder(to menu: NSMenu) {
        guard DockStore.shared.hasCustomSides else { return }
        menu.addItem(ClosureMenuItem(String(localized: "Reset Dock Order")) { DockStore.shared.resetOrder() })
    }
}
