// Draws the app icon: the panel's fluid drop on a dark rounded square. Run: swift scripts/make-icon.swift
import AppKit

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px), inset = s * 0.1, tile = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
    NSGradient(starting: NSColor(red: 0.13, green: 0.15, blue: 0.17, alpha: 1), ending: NSColor(red: 0.06, green: 0.07, blue: 0.08, alpha: 1))!
        .draw(in: shape, angle: -90)
    // The same shape as the panel's mark, at rest.
    let drop = NSBezierPath(), r = tile.width * 0.3, c = NSPoint(x: tile.midX, y: tile.midY)
    for i in 0..<180 {
        let a = Double(i) / 180 * 2 * .pi
        let k = 0.93 + 0.07 * (0.6 * sin(3 * a) + 0.4 * sin(2 * a + 1))
        let p = NSPoint(x: c.x + cos(a) * r * k, y: c.y - sin(a) * r * k)
        if i == 0 { drop.move(to: p) } else { drop.line(to: p) }
    }
    drop.close()
    NSGradient(starting: NSColor(red: 0.45, green: 0.88, blue: 0.83, alpha: 1), ending: NSColor(red: 0.16, green: 0.58, blue: 0.56, alpha: 1))!
        .draw(in: drop, angle: -45)
    NSGraphicsContext.current = nil
    return rep.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try! draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try! draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try! p.run(); p.waitUntilExit()
try! draw(512).write(to: URL(fileURLWithPath: "docs/images/icon.png"))
print(p.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
