// Draws the app icon into an .iconset folder. Usage: swift make_icon.swift <out.iconset>
import Cocoa

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let inset = s * 0.1
    let body = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bg = NSBezierPath(roundedRect: body, xRadius: body.width * 0.22, yRadius: body.width * 0.22)
    NSGradient(starting: NSColor(calibratedRed: 0.17, green: 0.18, blue: 0.24, alpha: 1),
               ending: NSColor(calibratedRed: 0.07, green: 0.07, blue: 0.10, alpha: 1))!.draw(in: bg, angle: -90)

    // Record dot
    let r = body.width * 0.17
    let dot = NSRect(x: body.minX + body.width * 0.30 - r, y: body.midY - r, width: 2 * r, height: 2 * r)
    NSColor(calibratedRed: 1, green: 0.27, blue: 0.27, alpha: 1).setFill()
    NSBezierPath(ovalIn: dot).fill()

    // Play triangle
    let tri = NSBezierPath()
    let cx = body.minX + body.width * 0.66, h = body.width * 0.36
    tri.move(to: NSPoint(x: cx - h * 0.4, y: body.midY + h / 2))
    tri.line(to: NSPoint(x: cx - h * 0.4, y: body.midY - h / 2))
    tri.line(to: NSPoint(x: cx + h * 0.5, y: body.midY))
    tri.close()
    NSColor(calibratedRed: 0.35, green: 0.9, blue: 0.55, alpha: 1).setFill()
    tri.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! draw(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
