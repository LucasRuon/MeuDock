import SwiftUI

// Text on widget faces (F11.3): follows the icon size, but never goes below 9 pt. What doesn't fit that
// way is abbreviated (`FaceFit`) or left out.

enum FaceText {
    static let minimum: CGFloat = 9
    /// Below this (icons of 32 to 42 pt) the faces drop the secondary information.
    static func isCompact(_ size: CGFloat) -> Bool { size < 44 }
    /// How many lines of the smallest text fit in a given height.
    static func lines(_ height: CGFloat) -> Int { max(1, Int((height - 2) / 11)) }
}

private struct FaceTextFloorKey: EnvironmentKey { static let defaultValue = FaceText.minimum }

extension EnvironmentValues {
    /// Zero in miniatures (the Settings preview), which only show the dock layout.
    var faceTextFloor: CGFloat {
        get { self[FaceTextFloorKey.self] }
        set { self[FaceTextFloorKey.self] = newValue }
    }
}

private struct FaceFont: ViewModifier {
    @Environment(\.faceTextFloor) private var floor
    @Environment(\.dockTheme) private var theme
    let points: CGFloat
    let weight: Font.Weight
    let design: Font.Design?

    func body(content: Content) -> some View {
        let real = max(points, floor)
        content
            .font(theme.faceFont(size: real, weight: weight, design: design))
            // May shrink to fit, only down to the floor.
            .minimumScaleFactor(floor > 0 ? floor / real : 0.5)
    }
}

extension View {
    func faceFont(_ points: CGFloat, weight: Font.Weight = .regular, design: Font.Design? = nil) -> some View {
        modifier(FaceFont(points: points, weight: weight, design: design))
    }
}

/// The first form of the text that fits the width; none, if not even the last one fits. The font comes
/// from the caller (`faceFont`).
struct FaceFit: View {
    let options: [String]

    init(_ options: String...) { self.options = options }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(options.indices, id: \.self) { Text(options[$0]).lineLimit(1) }
            Color.clear.frame(width: 0, height: 0)
        }
    }
}
