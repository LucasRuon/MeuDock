import SwiftUI

/// The name an item asks to show, and where its icon is.
struct DockName {
    let id: String
    let title: String
    let icon: Anchor<CGRect>
    /// VoiceOver doesn't read the name: the item already says it.
    var silent = false
}

struct DockNameKey: PreferenceKey {
    static var defaultValue: DockName? { nil }
    static func reduce(value: inout DockName?, nextValue: () -> DockName?) {
        value = value ?? nextValue()
    }
}

/// What sits above the bar: the pet and, in front of everything, the item name. Drawn inside the item,
/// the name ended up behind the neighbors and the pet.
struct DockTopLayers<Mascot: View>: ViewModifier {
    let edge: DockEdge
    @ViewBuilder let mascot: Mascot

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) { mascot }
            .overlayPreferenceValue(DockNameKey.self) { name in
                GeometryReader { geo in
                    if let name { label(name, icon: geo[name.icon]) }
                }
                .allowsHitTesting(false)
            }
    }

    private func label(_ name: DockName, icon: CGRect) -> some View {
        DockNameLabel(title: name.title)
            .background(GeometryReader { geo in
                Color.clear.preference(key: DockFramesKey.self, value: [DockRootView.labelKey: geo.frame(in: .named("dock"))])
            })
            .fixedSize(horizontal: false, vertical: true)
            // The 240 pt box gives the maximum width; the zero-size frame puts it on the outer side of the icon.
            .frame(width: DockLabelLayout.maxWidth, alignment: boxAlignment)
            .frame(width: 0, height: 0, alignment: anchorAlignment)
            .position(DockLabelLayout.point(icon: icon, edge: edge))
            // Without this the name would slide from one item to another.
            .id(name.id)
            .accessibilityHidden(name.silent)
    }

    private var boxAlignment: Alignment {
        switch edge {
        case .bottom: return .center
        case .left: return .leading
        case .right: return .trailing
        }
    }

    private var anchorAlignment: Alignment {
        switch edge {
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }
}
