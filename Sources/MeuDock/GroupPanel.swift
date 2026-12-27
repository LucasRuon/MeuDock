import AppKit
import SwiftUI

/// Group tile on the dock: thumbnails of the apps; when empty, a "+".
struct GroupTile: View {
    let group: DockGroup
    let size: CGFloat

    var body: some View {
        let inner = size * 0.82
        let cell = inner * 0.27
        RoundedRectangle(cornerRadius: inner * 0.24, style: .continuous)
            .fill(Color.primary.opacity(0.14))
            .overlay(
                RoundedRectangle(cornerRadius: inner * 0.24, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )
            .overlay {
                if group.apps.isEmpty {
                    Image(systemName: "plus").font(.system(size: inner * 0.4, weight: .medium)).foregroundStyle(.secondary)
                } else {
                    // Three per row, starting from the top corner.
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(cell), spacing: inner * 0.03), count: 3), spacing: inner * 0.03) {
                        ForEach(Array(group.apps.prefix(9)), id: \.self) { path in
                            Image(nsImage: IconCache.shared.icon(for: URL(fileURLWithPath: path)))
                                .resizable()
                                .interpolation(.high)
                                .frame(width: cell, height: cell)
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, inner * 0.05)
                }
            }
            .frame(width: inner, height: inner)
            .frame(width: size, height: size)
    }
}

/// The icon that follows the pointer during the drag: inside the panel it would be clipped at the edge.
final class DragGhost {
    static let shared = DragGhost()
    private var window: NSPanel?

    /// The image holds until `hide()`: later calls in the same drag only move it.
    func show(_ image: NSImage, size: NSSize, center: NSPoint, alpha: CGFloat = 1) {
        let frame = NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        if window == nil {
            let panel = NSPanel(contentRect: frame,
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let view = NSImageView(image: image)
            view.imageScaling = .scaleProportionallyUpOrDown
            panel.contentView = view
            window = panel
        }
        window?.setFrame(frame, display: true)
        window?.alphaValue = alpha
        window?.orderFrontRegardless()
    }

    func hide() {
        window?.orderOut(nil)
        window = nil
    }
}

struct InstalledApp: Identifiable, Sendable {
    let path: String
    let name: String
    var id: String { path }

    /// System and user app folders, one level of subfolder.
    nonisolated static func all() -> [InstalledApp] {
        let manager = FileManager.default
        var roots = ["/Applications", "/System/Applications", manager.homeDirectoryForCurrentUser.path + "/Applications"]
        var found: [String: InstalledApp] = [:]
        var depth = 0
        while !roots.isEmpty && depth < 2 {
            var next: [String] = []
            for root in roots {
                for file in (try? manager.contentsOfDirectory(atPath: root)) ?? [] where !file.hasPrefix(".") {
                    let path = root + "/" + file
                    if file.hasSuffix(".app") {
                        let name = manager.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
                        found[path] = InstalledApp(path: path, name: name)
                    } else {
                        next.append(path)
                    }
                }
            }
            roots = next
            depth += 1
        }
        return found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Group panel: editable name, the apps in a grid and, under "+", the choice among the installed apps.
struct GroupPanel: View {
    let token: URL
    @ObservedObject private var store = DockStore.shared
    @State private var name = ""
    @State private var picking = false
    @State private var query = ""
    @State private var installed: [InstalledApp] = []
    /// App being dragged out of the panel.
    @State private var dragged: String?
    @FocusState private var searching: Bool

    private static let cell = CGSize(width: 82, height: 88)

    private var group: DockGroup { DockItems.group(token) ?? DockGroup(name: "") }
    /// Group of a fixed workspace (not the active one): for use only, like the dock it is in.
    private var editable: Bool { store.isPinned(token) }

    var body: some View {
        // Reads the dock's list so it redraws when the group changes.
        _ = store.entries
        return VStack(alignment: .leading, spacing: 12) {
            header
            if picking { picker } else { grid }
        }
        .frame(width: width)
        .onAppear {
            name = group.name
            picking = editable && group.apps.isEmpty
            // A group closed with no apps disappears.
            WidgetPanelController.shared.onClose = { [token, editable] in
                DragGhost.shared.hide()
                _ = AppDelegate.shared?.incomingDrag(at: nil)
                if editable, DockItems.group(token)?.apps.isEmpty == true, !WorkspaceStore.shared.isAddButton(token) {
                    DockStore.shared.remove(token)
                }
            }
        }
        .task(id: picking) {
            guard picking else { return }
            if installed.isEmpty { installed = await Task.detached { InstalledApp.all() }.value }
            searching = true
        }
    }

    private var columns: Int { picking ? 5 : min(max(group.apps.count, 3), 5) }
    private var width: CGFloat { CGFloat(columns) * Self.cell.width + CGFloat(columns - 1) * 6 }

    private var header: some View {
        HStack(spacing: 10) {
            if editable {
                TextField("Group name", text: $name)
                    .textFieldStyle(.plain)
                    .dockFont(.headline)
                    .onChange(of: name) { _, value in store.rename(token, value) }
            } else {
                Text(verbatim: group.name)
                    .dockFont(.headline)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !editable {
                EmptyView()
            } else if picking {
                Button(String(localized: "Done (close panel)", defaultValue: "Done")) {
                    if group.apps.isEmpty { WidgetPanelController.shared.close() } else { picking = false; query = "" }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Button { picking = true } label: { Image(systemName: "plus").font(.title3) }
                    .buttonStyle(.plain)
                    .help("Add apps")
                Button {
                    WidgetPanelController.shared.close()
                    store.ungroup(token)
                } label: { Image(systemName: "square.stack.3d.up.slash").font(.title3) }
                    .buttonStyle(.plain)
                    .help("Ungroup")
            }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell.width), spacing: 6), count: columns), spacing: 6) {
            ForEach(group.apps, id: \.self) { path in
                let url = URL(fileURLWithPath: path)
                cell(path: path, name: FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: ""))
                    .onTapGesture {
                        let reveal = NSEvent.modifierFlags.contains(.command)
                        WidgetPanelController.shared.close()
                        if reveal { NSWorkspace.shared.activateFileViewerSelecting([url]) } else { store.openApp(url) }
                    }
                    .opacity(dragged == path ? 0.35 : 1)
                    .gesture(takeOutDrag(path), including: editable ? .all : .subviews)
                    .contextMenu {
                        Button("Open") { WidgetPanelController.shared.close(); store.openApp(url) }
                        Button("Show in Finder") {
                            WidgetPanelController.shared.close()
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                        if editable {
                            Divider()
                            Button("Take out of group") { store.takeOut(path, from: token) }
                            Button("Remove from Dock") { store.toggle(path, in: token) }
                        }
                    }
            }
        }
    }

    /// Dragging an app out of the panel returns it to the dock; over the bar, at the gap's position.
    private func takeOutDrag(_ path: String) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { _ in
                // Panel closed in the middle of a drag (Esc): `onEnded` may not come, and the icon would stay on screen.
                guard WidgetPanelController.shared.panelFrame != nil else { return }
                dragged = path
                let mouse = NSEvent.mouseLocation
                DragGhost.shared.show(IconCache.shared.icon(for: URL(fileURLWithPath: path)),
                                      size: NSSize(width: 52, height: 52), center: mouse)
                _ = AppDelegate.shared?.incomingDrag(at: mouse)
            }
            .onEnded { _ in
                dragged = nil
                DragGhost.shared.hide()
                // Panel closed in the middle of a drag (Esc): the gesture was canceled.
                guard let panel = WidgetPanelController.shared.panelFrame else { return }
                // The bar takes precedence over the panel, which is joined to it.
                let index = AppDelegate.shared?.incomingDrag(at: NSEvent.mouseLocation)
                _ = AppDelegate.shared?.incomingDrag(at: nil)
                if index != nil || !panel.contains(NSEvent.mouseLocation) {
                    store.takeOut(path, from: token, at: index)
                }
            }
    }

    private var picker: some View {
        let shown = query.isEmpty ? installed : installed.filter { $0.name.localizedStandardContains(query) }
        let members = Set(group.apps)
        return VStack(spacing: 10) {
            TextField("Search apps", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searching)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell.width), spacing: 6), count: columns), spacing: 6) {
                    ForEach(shown) { app in
                        cell(path: app.path, name: app.name)
                            .overlay(alignment: .topTrailing) {
                                if members.contains(app.path) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.white, Color.accentColor)
                                        .padding(.trailing, 10)
                                }
                            }
                            .onTapGesture { store.toggle(app.path, in: token) }
                    }
                }
            }
            .frame(height: Self.cell.height * 3 + 30)
        }
    }

    private func cell(path: String, name: String) -> some View {
        VStack(spacing: 6) {
            Image(nsImage: IconCache.shared.icon(for: URL(fileURLWithPath: path)))
                .resizable()
                .interpolation(.high)
                .frame(width: 52, height: 52)
            Text(name)
                .dockFont(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(width: Self.cell.width, height: Self.cell.height)
        .contentShape(Rectangle())
        .help(name)
    }
}
