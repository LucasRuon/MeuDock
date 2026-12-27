#!/usr/bin/env swift
// Draws the MeuDock icon and writes Resources/AppIcon.icns.
// Usage: swift scripts/make-icon.swift [preview.png]
import AppKit

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func gradient(_ c: CGContext, _ shape: CGPath, _ top: CGColor, _ bottom: CGColor) {
    c.saveGState()
    c.addPath(shape)
    c.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: nil)!
    let r = shape.boundingBox
    c.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY), options: [])
    c.restoreGState()
}

/// Drawing on a 1024 × 1024 canvas, with the origin at the bottom left.
func draw(_ c: CGContext) {
    let background = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 186)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    c.addPath(background)
    c.setFillColor(color(0x1B1D3A))
    c.fillPath()
    c.restoreGState()
    gradient(c, background, color(0x3D3A8C), color(0x12132B))

    // Dock bar, in glass.
    let bar = rounded(CGRect(x: 164, y: 322, width: 696, height: 232), 72)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -18), blur: 40, color: color(0x000000, 0.40))
    c.addPath(bar)
    c.setFillColor(color(0xFFFFFF, 0.13))
    c.fillPath()
    c.restoreGState()
    c.addPath(bar)
    c.setStrokeColor(color(0xFFFFFF, 0.28))
    c.setLineWidth(4)
    c.strokePath()

    // Three items; the middle one magnified, as when the pointer passes over.
    let items: [(CGRect, Int, Int)] = [
        (CGRect(x: 202, y: 380, width: 156, height: 156), 0x5FE0C8, 0x1C9C9E),
        (CGRect(x: 386, y: 380, width: 252, height: 252), 0xFFC15E, 0xF2547D),
        (CGRect(x: 666, y: 380, width: 156, height: 156), 0x8FB4FF, 0x5A5FE0),
    ]
    for (r, top, bottom) in items {
        let shape = rounded(r, r.width * 0.26)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: color(0x000000, 0.35))
        c.addPath(shape)
        c.setFillColor(color(bottom))
        c.fillPath()
        c.restoreGState()
        gradient(c, shape, color(top), color(bottom))
    }

    // Open app dot.
    c.setFillColor(color(0xFFFFFF, 0.9))
    c.fillEllipse(in: CGRect(x: 497, y: 341, width: 30, height: 30))
}

func png(_ side: Int) -> Data {
    let bmp = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let c = NSGraphicsContext(bitmapImageRep: bmp)!.cgContext
    c.scaleBy(x: CGFloat(side) / 1024, y: CGFloat(side) / 1024)
    draw(c)
    return bmp.representation(using: .png, properties: [:])!
}

if CommandLine.arguments.count > 1 {
    try png(1024).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    exit(0)
}
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try png(base).write(to: folder.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(base * 2).write(to: folder.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", folder.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
try FileManager.default.removeItem(at: folder)
exit(iconutil.terminationStatus)
