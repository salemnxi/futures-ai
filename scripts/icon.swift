import AppKit
// Draws the app icon: resting levels above and below one price line.
let out = CommandLine.arguments[1]; try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func c(_ h: Int) -> NSColor { NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
for s in [16, 32, 128, 256, 512] { for k in [1, 2] {
    let n = CGFloat(s * k), r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(n), pixelsHigh: Int(n), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let b = NSRect(x: n * 0.1, y: n * 0.1, width: n * 0.8, height: n * 0.8)
    c(0xF5F5F3).set(); let p = NSBezierPath(roundedRect: b, xRadius: n * 0.18, yRadius: n * 0.18); p.fill(); c(0xE8E8E4).set(); p.lineWidth = max(1, n * 0.008); p.stroke()
    func bar(_ y: CGFloat, _ w: CGFloat, _ col: Int, _ h: CGFloat) { c(col).set(); NSBezierPath(roundedRect: NSRect(x: n * 0.76 - n * w, y: n * y, width: n * w, height: n * h), xRadius: n * h / 2, yRadius: n * h / 2).fill() }
    bar(0.67, 0.30, 0xA74C49, 0.06); bar(0.57, 0.42, 0xA74C49, 0.06); bar(0.485, 0.52, 0x1D1D1F, 0.03); bar(0.37, 0.46, 0x287653, 0.06); bar(0.27, 0.34, 0x287653, 0.06)
    try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s)\(k == 2 ? "@2x" : "").png"))
} }
