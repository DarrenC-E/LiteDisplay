// Draws the LiteDisplay icon (a sun over a brightness slider) and writes an .iconset.
// Usage: swift Tools/make-icon.swift Resources/LiteDisplay.iconset && iconutil -c icns Resources/LiteDisplay.iconset -o Resources/LiteDisplay.icns
import AppKit

func color(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scaleX(by: CGFloat(px) / 1024, yBy: CGFloat(px) / 1024); t.concat()

    // body: macOS icon grid (824 squircle on 1024) with a soft shadow, same as Slate
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowBlurRadius = 26; sh.shadowOffset = NSSize(width: 0, height: -12); sh.shadowColor = color(0, 0.40); sh.set()
    color(0x14161C).setFill(); body.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0x434958), ending: color(0x14161C))!.draw(in: body, angle: -90)

    // glow, sun disc and eight rounded rays
    let c = NSPoint(x: 512, y: 594)
    NSGraphicsContext.saveGraphicsState(); body.addClip()
    NSGradient(starting: color(0xF5A623, 0.30), ending: color(0xF5A623, 0))!
        .draw(fromCenter: c, radius: 0, toCenter: c, radius: 380, options: [])
    NSGraphicsContext.restoreGraphicsState()
    let disc = NSBezierPath(ovalIn: NSRect(x: c.x - 118, y: c.y - 118, width: 236, height: 236))
    NSGradient(starting: color(0xFFD27A), ending: color(0xF5A623))!.draw(in: disc, angle: -90)
    color(0xF5A623).setFill()
    for i in 0..<8 {
        NSGraphicsContext.saveGraphicsState()
        let r = NSAffineTransform(); r.translateX(by: c.x, yBy: c.y); r.rotate(byDegrees: CGFloat(i) * 45); r.concat()
        NSBezierPath(roundedRect: NSRect(x: -23, y: 160, width: 46, height: 82), xRadius: 23, yRadius: 23).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    // brightness slider
    let track = NSRect(x: 252, y: 236, width: 520, height: 52)
    color(0xF4F1EA, 0.22).setFill(); NSBezierPath(roundedRect: track, xRadius: 26, yRadius: 26).fill()
    color(0xF4F1EA).setFill()
    NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: 348, height: 52), xRadius: 26, yRadius: 26).fill()
    NSBezierPath(ovalIn: NSRect(x: track.minX + 348 - 46, y: track.midY - 46, width: 92, height: 92)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "LiteDisplay.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
print("wrote \(out)")
