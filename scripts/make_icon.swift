// Draws AppIcon.icns: a cushion treemap on a macOS icon tile. Run: swift scripts/make_icon.swift
import AppKit

// x, y, w, h as fractions of the tile (y from the top), then colour.
let blocks: [(CGFloat, CGFloat, CGFloat, CGFloat, UInt32)] = [
    (0.00, 0.00, 0.56, 0.60, 0x4A78FF), (0.56, 0.00, 0.44, 0.36, 0xFF5A55),
    (0.00, 0.60, 0.34, 0.40, 0x42C966), (0.34, 0.60, 0.22, 0.40, 0xFFC93A),
    (0.56, 0.36, 0.25, 0.34, 0x35CBD8), (0.81, 0.36, 0.19, 0.34, 0xE868DC),
    (0.56, 0.70, 0.44, 0.30, 0xFF9238),
]

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)   // Apple's icon grid
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 24 * s
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
    shadow.set()
    NSColor(white: 0.10, alpha: 1).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    shape.addClip()
    let gap = max(0.5, 7 * s)
    for (x, y, w, h, hex) in blocks {
        let r = NSRect(x: tile.minX + x * tile.width, y: tile.maxY - (y + h) * tile.height,
                       width: w * tile.width, height: h * tile.height).insetBy(dx: gap, dy: gap)
        let c = NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                        blue: CGFloat(hex & 255) / 255, alpha: 1)
        let g = NSGradient(colors: [c.blended(withFraction: 0.35, of: .white)!, c, c.blended(withFraction: 0.45, of: .black)!],
                           atLocations: [0, 0.45, 1], colorSpace: .sRGB)!
        g.draw(in: NSBezierPath(roundedRect: r, xRadius: 14 * s, yRadius: 14 * s), relativeCenterPosition: NSPoint(x: -0.25, y: 0.3))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("MacDirStat-\(getpid()).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let p = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", "AppIcon.icns"])
p.waitUntilExit()
try FileManager.default.removeItem(at: set)
exit(p.terminationStatus)
