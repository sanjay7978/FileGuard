// Generates FileGuard/Resources/AppIcon.icns reproducibly (no design tools, no third-party assets).
// Usage: swift scripts/make-icon.swift   (writes an .iconset in a temp folder, then runs iconutil)
// Motif: a shield (protection) holding a document whose history line ends in a dot (a "black box" record).
import AppKit
import Foundation

func draw(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = size / 1024

    // macOS icon grid: rounded-rect "squircle" background with a deep blue → teal gradient.
    let inset = 100 * s
    let bg = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let bgPath = CGPath(roundedRect: bg, cornerWidth: 185 * s, cornerHeight: 185 * s, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 28 * s, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(bgPath); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(bgPath); ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [NSColor(srgbRed: 0.07, green: 0.18, blue: 0.42, alpha: 1).cgColor,
                                   NSColor(srgbRed: 0.05, green: 0.47, blue: 0.62, alpha: 1).cgColor] as CFArray,
                          locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: bg.minX, y: bg.maxY), end: CGPoint(x: bg.maxX, y: bg.minY), options: [])
    ctx.restoreGState()

    // Shield.
    let cx = size / 2
    let top = 790 * s, bottom = 225 * s, half = 245 * s
    let shield = CGMutablePath()
    shield.move(to: CGPoint(x: cx, y: top))
    shield.addCurve(to: CGPoint(x: cx + half, y: top - 70 * s), control1: CGPoint(x: cx + 90 * s, y: top - 40 * s),
                    control2: CGPoint(x: cx + 180 * s, y: top - 55 * s))
    shield.addLine(to: CGPoint(x: cx + half, y: 520 * s))
    shield.addCurve(to: CGPoint(x: cx, y: bottom), control1: CGPoint(x: cx + half, y: 380 * s),
                    control2: CGPoint(x: cx + 140 * s, y: 280 * s))
    shield.addCurve(to: CGPoint(x: cx - half, y: 520 * s), control1: CGPoint(x: cx - 140 * s, y: 280 * s),
                    control2: CGPoint(x: cx - half, y: 380 * s))
    shield.addLine(to: CGPoint(x: cx - half, y: top - 70 * s))
    shield.addCurve(to: CGPoint(x: cx, y: top), control1: CGPoint(x: cx - 180 * s, y: top - 55 * s),
                    control2: CGPoint(x: cx - 90 * s, y: top - 40 * s))
    shield.closeSubpath()
    ctx.addPath(shield); ctx.setFillColor(NSColor.white.withAlphaComponent(0.95).cgColor); ctx.fillPath()

    // Document inside the shield.
    let doc = CGRect(x: cx - 115 * s, y: 380 * s, width: 230 * s, height: 290 * s)
    let fold = 60 * s
    let d = CGMutablePath()
    d.move(to: CGPoint(x: doc.minX, y: doc.minY))
    d.addLine(to: CGPoint(x: doc.maxX, y: doc.minY))
    d.addLine(to: CGPoint(x: doc.maxX, y: doc.maxY - fold))
    d.addLine(to: CGPoint(x: doc.maxX - fold, y: doc.maxY))
    d.addLine(to: CGPoint(x: doc.minX, y: doc.maxY))
    d.closeSubpath()
    ctx.addPath(d); ctx.setFillColor(NSColor(srgbRed: 0.07, green: 0.24, blue: 0.50, alpha: 1).cgColor); ctx.fillPath()

    // History line: three steps ending in a highlighted dot ("recorded").
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(18 * s); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: doc.minX + 45 * s, y: 450 * s))
    ctx.addLine(to: CGPoint(x: cx - 25 * s, y: 520 * s))
    ctx.addLine(to: CGPoint(x: cx + 15 * s, y: 480 * s))
    ctx.addLine(to: CGPoint(x: doc.maxX - 55 * s, y: 575 * s))
    ctx.strokePath()
    let dot = CGRect(x: doc.maxX - 55 * s - 26 * s, y: 575 * s - 26 * s, width: 52 * s, height: 52 * s)
    ctx.setFillColor(NSColor(srgbRed: 0.33, green: 0.86, blue: 0.78, alpha: 1).cgColor)
    ctx.fillEllipse(in: dot)

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(getpid()).iconset", isDirectory: true)
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try draw(size: px).representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
try draw(size: 1024).representation(using: .png, properties: [:])!
    .write(to: root.appendingPathComponent("docs/screenshots/app-icon.png"))
let out = root.appendingPathComponent("FileGuard/Resources/AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try p.run(); p.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(p.terminationStatus == 0 ? "Wrote \(out.path)" : "iconutil failed (\(p.terminationStatus))")
