import AppKit
import Testing
@testable import MeuDock

@Suite struct IconPackTests {
    /// The icon drawn at 64×64 (the origin of `colorAt` is the top corner).
    private func pixels(_ image: NSImage) -> NSBitmapImageRep {
        let side = 64
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    @Test func eachBuiltInPackDrawsItsOwnIconInsideThePlate() {
        let folder = URL(fileURLWithPath: "/tmp")
        var seen: [Data] = []
        for pack in BuiltInPack.allCases {
            #expect(BuiltInPack(id: pack.id) == pack)
            for image in [BuiltInIcons.image(pack, url: folder, key: ""), BuiltInIcons.trash(pack, full: true)] {
                let bitmap = pixels(image)
                #expect(bitmap.colorAt(x: 32, y: 48)!.alphaComponent > 0.3, "\(pack) has no plate")
                #expect(bitmap.colorAt(x: 0, y: 0)!.alphaComponent == 0, "\(pack) painted the corner")
                seen.append(bitmap.representation(using: .png, properties: [:])!)
            }
        }
        #expect(Set(seen).count == seen.count)
    }

    @Test func tintedDoesNotPaintOutsideTheLogo() {
        let app = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let bitmap = pixels(BuiltInIcons.image(.tinted, url: app, key: "com.apple.calculator"))
        #expect(bitmap.colorAt(x: 0, y: 0)!.alphaComponent == 0)
        // Between the logo and the tile edge is the dark background, without the color fill.
        let gap = bitmap.colorAt(x: 32, y: 8)!.usingColorSpace(.deviceRGB)!
        #expect(max(gap.redComponent, gap.greenComponent, gap.blueComponent) < 0.6)
    }
}
