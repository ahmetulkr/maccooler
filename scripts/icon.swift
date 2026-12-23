// Draws the app icon: swift scripts/icon.swift <output.iconset>
import AppKit

let output = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let side = points * scale
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let s = CGFloat(side)
        let tile = NSRect(x: s * 0.098, y: s * 0.098, width: s * 0.804, height: s * 0.804)
        let shape = NSBezierPath(roundedRect: tile, xRadius: s * 0.18, yRadius: s * 0.18)
        NSGradient(starting: NSColor(srgbRed: 0.05, green: 0.24, blue: 0.49, alpha: 1),
                   ending: NSColor(srgbRed: 0.20, green: 0.62, blue: 0.93, alpha: 1))!.draw(in: shape, angle: 90)
        // Four curved blades around a hub, drawn on a unit circle.
        NSColor.white.setFill()
        for quarter in 0..<4 {
            let blade = NSBezierPath()
            blade.move(to: NSPoint(x: 0.10, y: 0.12))
            blade.curve(to: NSPoint(x: 0.30, y: 0.95), controlPoint1: NSPoint(x: -0.22, y: 0.42),
                        controlPoint2: NSPoint(x: -0.12, y: 0.98))
            blade.curve(to: NSPoint(x: 0.16, y: 0.02), controlPoint1: NSPoint(x: 0.86, y: 0.88),
                        controlPoint2: NSPoint(x: 0.62, y: 0.26))
            blade.close()
            let place = NSAffineTransform()
            place.translateX(by: s / 2, yBy: s / 2)
            place.scale(by: s * 0.29)
            place.rotate(byDegrees: CGFloat(quarter) * 90)
            place.transform(blade).fill()
        }
        let hub = s * 0.045
        NSBezierPath(ovalIn: NSRect(x: s / 2 - hub, y: s / 2 - hub, width: hub * 2, height: hub * 2)).fill()
        NSGraphicsContext.current?.flushGraphics()
        let suffix = scale == 2 ? "@2x" : ""
        try bitmap.representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: "\(output)/icon_\(points)x\(points)\(suffix).png"))
    }
}
