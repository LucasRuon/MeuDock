import SwiftUI

/// The ✕ of panels with their own header (water, note, sound, searches, system, terminal and clipboard).
struct PanelCloseButton: View {
    var body: some View {
        Button { WidgetPanelController.shared.close() } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Close")
        .accessibilityLabel("Close")
    }
}

/// Panel title: the name of the face that opened it, when it has one, or the given name.
struct PanelTitle: View {
    let fallback: String

    var body: some View {
        Text(WidgetPanelController.shared.widget?.style?.title ?? fallback)
            .dockFont(.headline)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
}
