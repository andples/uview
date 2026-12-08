// Draws the app icon. Run: swift scripts/make-icon.swift Resources/AppIcon.icns
import AppKit

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: s, y: s)

    // Tile on Apple's 1024 grid: 824 square, inset 100.
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSColor(srgbRed: 0x1e/255, green: 0x1e/255, blue: 0x1e/255, alpha: 1).setFill()
    tile.fill()

    // Four dots of different sizes.
    NSColor(srgbRed: 0xe8/255, green: 0xe8/255, blue: 0xe8/255, alpha: 1).setFill()
    for (x, y, d): (CGFloat, CGFloat, CGFloat) in [(420, 600, 220), (655, 665, 140), (625, 425, 115), (420, 360, 75)] {
        NSBezierPath(ovalIn: NSRect(x: x - d / 2, y: y - d / 2, width: d, height: d)).fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for p in [16, 32, 128, 256, 512] {
    try! render(p).write(to: set.appendingPathComponent("icon_\(p)x\(p).png"))
    try! render(p * 2).write(to: set.appendingPathComponent("icon_\(p)x\(p)@2x.png"))
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", set.path, "-o", out.path]
try! task.run(); task.waitUntilExit()
exit(task.terminationStatus)
