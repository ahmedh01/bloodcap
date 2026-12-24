// Draws the app icon: swift scripts/icon.swift OUT.iconset
import AppKit
let dir = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    func rgb(_ h: Int) -> NSColor { NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: rgb(0x3a0a12), ending: rgb(0x0d0506))!.draw(in: tile, angle: -90)
    let drop = NSBezierPath()
    drop.move(to: NSPoint(x: 512, y: 830))
    drop.curve(to: NSPoint(x: 740, y: 430), controlPoint1: NSPoint(x: 575, y: 700), controlPoint2: NSPoint(x: 740, y: 580))
    drop.curve(to: NSPoint(x: 512, y: 205), controlPoint1: NSPoint(x: 740, y: 300), controlPoint2: NSPoint(x: 640, y: 205))
    drop.curve(to: NSPoint(x: 284, y: 430), controlPoint1: NSPoint(x: 384, y: 205), controlPoint2: NSPoint(x: 284, y: 300))
    drop.curve(to: NSPoint(x: 512, y: 830), controlPoint1: NSPoint(x: 284, y: 580), controlPoint2: NSPoint(x: 449, y: 700))
    NSGradient(starting: rgb(0xff4a5c), ending: rgb(0xc20c23))!.draw(in: drop, angle: -90)
    // Pause bars: the feature the app exists for.
    rgb(0xf4e9e6).setFill()
    for x in [424, 540] { NSBezierPath(roundedRect: NSRect(x: x, y: 330, width: 60, height: 200), xRadius: 22, yRadius: 22).fill() }
    return rep.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try! draw(s).write(to: URL(fileURLWithPath: "\(dir)/icon_\(s)x\(s).png"))
    try! draw(s * 2).write(to: URL(fileURLWithPath: "\(dir)/icon_\(s)x\(s)@2x.png"))
}
