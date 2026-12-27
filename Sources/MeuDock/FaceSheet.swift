import AppKit
import SwiftUI

// Debugging (F11.3): `MEUDOCK_DEBUG_SAMPLE=1 MeuDock --face-sheet <folder>` draws every face at the
// 32, 52 and 64 pt icons, horizontal and side, writes a PNG of each and exits. Doesn't touch Apple's Dock.
@MainActor
enum FaceSheet {
    static func run(into folder: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        AgentStore.shared.debugSample()
        let widgets = DockWidgetKind.builtIn.flatMap(WidgetGalleryView.faces)
        for size in [32, 52, 64] as [CGFloat] {
            for vertical in [false, true] {
                let view = NSHostingView(rootView: Sheet(widgets: widgets, size: size, vertical: vertical))
                view.frame = NSRect(origin: .zero, size: view.fittingSize)
                let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = view
                window.orderFrontRegardless()
                // The sample data arrives after `onAppear`.
                RunLoop.main.run(until: Date().addingTimeInterval(3))
                if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    let name = "faces-\(Int(size))\(vertical ? "-side" : "").png"
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
                }
                window.orderOut(nil)
            }
        }
        exit(0)
    }

    private struct Sheet: View {
        let widgets: [DockWidget]
        let size: CGFloat
        let vertical: Bool

        var body: some View {
            // Horizontal: rows of up to 900 pt; side: columns next to each other.
            var rows: [[DockWidget]] = [[]]
            var used: CGFloat = 0
            for widget in widgets {
                let width = (vertical ? size : size * widget.span) + 8
                if used + width > 900 { rows.append([]); used = 0 }
                rows[rows.count - 1].append(widget)
                used += width
            }
            return VStack(alignment: .leading, spacing: 8) {
                ForEach(rows.indices, id: \.self) { row in
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(rows[row]) { DockWidgetFace(widget: $0, size: size, vertical: vertical) }
                    }
                }
            }
            .padding(10)
            .background(Color(white: 0.92))
            .environment(\.colorScheme, .light)
        }
    }
}
