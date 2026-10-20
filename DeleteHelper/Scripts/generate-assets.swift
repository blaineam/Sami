#!/usr/bin/env swift
//
// generate-assets.swift — draws the Sami Delete Helper app icon and the DMG background.
//
//   swift generate-assets.swift <sami-shark.svg> <output-dir>
//
// Outputs:
//   AppIcon.icns          Sami's green squircle and white shark, with a "confirmed" badge
//   dmg-background.png    1320x800 at 144 dpi (a 660x400 window on Retina)
//   icon-preview.png      1024 px render, for review
//
import AppKit
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count == 3 else { fputs("usage: generate-assets.swift <shark.svg> <out-dir>\n", stderr); exit(64) }
let sharkURL = URL(fileURLWithPath: args[1])
let outDir = URL(fileURLWithPath: args[2])
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let green = NSColor(srgbRed: 0.00, green: 0.56, blue: 0.32, alpha: 1)
let greenLight = NSColor(srgbRed: 0.20, green: 0.74, blue: 0.48, alpha: 1)
let greenDark = NSColor(srgbRed: 0.00, green: 0.38, blue: 0.22, alpha: 1)

func bitmap(_ w: Int, _ h: Int, dpi: CGFloat = 72, _ draw: (CGRect) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: CGFloat(w) * 72 / dpi, height: CGFloat(h) * 72 / dpi)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(CGRect(origin: .zero, size: rep.size))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func png(_ rep: NSBitmapImageRep, to url: URL) {
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

// MARK: - Icon

/// Continuous-corner squircle close to the macOS icon grid (824 px body in a 1024 canvas).
func squircle(in rect: CGRect) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
}

func drawIcon(_ r: CGRect) {
    let s = r.width
    let body = r.insetBy(dx: s * 0.098, dy: s * 0.098)

    // Soft drop shadow under the body.
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = s * 0.02
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.set()
    NSColor.black.setFill()
    squircle(in: body).fill()
    NSGraphicsContext.restoreGraphicsState()

    // Green gradient body with a faint top highlight.
    NSGraphicsContext.saveGraphicsState()
    squircle(in: body).addClip()
    NSGradient(colors: [greenLight, green, greenDark], atLocations: [0, 0.55, 1], colorSpace: .sRGB)!
        .draw(in: body, angle: -90)
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), .clear], atLocations: [0, 1], colorSpace: .sRGB)!
        .draw(in: CGRect(x: body.minX, y: body.midY, width: body.width, height: body.height / 2), angle: -90)

    // White shark, from the app's own artwork.
    if let shark = NSImage(contentsOf: sharkURL) {
        let size = body.width * 0.62
        let sharkRect = CGRect(x: body.midX - size / 2 - s * 0.01, y: body.midY - size / 2 + s * 0.035, width: size, height: size)
        NSGraphicsContext.saveGraphicsState()
        let glow = NSShadow()
        glow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        glow.shadowBlurRadius = s * 0.012
        glow.shadowOffset = NSSize(width: 0, height: -s * 0.008)
        glow.set()
        tinted(shark, white: true).draw(in: sharkRect)
        NSGraphicsContext.restoreGraphicsState()
    }
    NSGraphicsContext.restoreGraphicsState()

    // Inner edge.
    NSColor.white.withAlphaComponent(0.18).setStroke()
    let edge = squircle(in: body.insetBy(dx: s * 0.002, dy: s * 0.002))
    edge.lineWidth = s * 0.004
    edge.stroke()

    // "Confirmed" badge: a white disc with a green check, bottom right.
    let d = s * 0.30
    let badge = CGRect(x: body.maxX - d * 0.92, y: body.minY - d * 0.06, width: d, height: d)
    NSGraphicsContext.saveGraphicsState()
    let bshadow = NSShadow()
    bshadow.shadowColor = NSColor.black.withAlphaComponent(0.4)
    bshadow.shadowBlurRadius = s * 0.016
    bshadow.shadowOffset = NSSize(width: 0, height: -s * 0.008)
    bshadow.set()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: badge).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [greenLight, greenDark], atLocations: [0, 1], colorSpace: .sRGB)!
        .draw(in: NSBezierPath(ovalIn: badge.insetBy(dx: d * 0.09, dy: d * 0.09)), angle: -90)
    let check = NSBezierPath()
    check.move(to: CGPoint(x: badge.minX + d * 0.28, y: badge.minY + d * 0.50))
    check.line(to: CGPoint(x: badge.minX + d * 0.44, y: badge.minY + d * 0.34))
    check.line(to: CGPoint(x: badge.minX + d * 0.73, y: badge.minY + d * 0.68))
    check.lineWidth = d * 0.115
    check.lineCapStyle = .round
    check.lineJoinStyle = .round
    NSColor.white.setStroke()
    check.stroke()
}

/// The SVG drawn in a flat colour.
func tinted(_ image: NSImage, white: Bool) -> NSImage {
    let out = NSImage(size: NSSize(width: 1024, height: 1024))
    out.lockFocus()
    image.draw(in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    (white ? NSColor.white : NSColor.black).set()
    CGRect(x: 0, y: 0, width: 1024, height: 1024).fill(using: .sourceAtop)
    out.unlockFocus()
    return out
}

let master = bitmap(1024, 1024, drawIcon)
png(master, to: outDir.appendingPathComponent("icon-preview.png"))

let iconset = outDir.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    png(bitmap(px, px, drawIcon), to: iconset.appendingPathComponent("icon_\(name).png"))
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", outDir.appendingPathComponent("AppIcon.icns").path]
try! task.run(); task.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
guard task.terminationStatus == 0 else { fputs("iconutil failed\n", stderr); exit(1) }

// MARK: - DMG background (660x400 pt, drawn in points; icons sit at (145,185) and (515,185))

let bg = bitmap(1320, 800, dpi: 144) { r in
    let k: CGFloat = 1
    NSGradient(colors: [NSColor(srgbRed: 0.97, green: 0.99, blue: 0.98, alpha: 1),
                        NSColor(srgbRed: 0.88, green: 0.95, blue: 0.91, alpha: 1)], atLocations: [0, 1], colorSpace: .sRGB)!
        .draw(in: r, angle: -90)

    // Soft green glow behind the app slot (radial, fades to nothing: no visible edge).
    NSGradient(colors: [greenLight.withAlphaComponent(0.28), greenLight.withAlphaComponent(0)], atLocations: [0, 1], colorSpace: .sRGB)!
        .draw(fromCenter: CGPoint(x: 145 * k, y: 215 * k), radius: 0, toCenter: CGPoint(x: 145 * k, y: 215 * k), radius: 210 * k, options: [])

    func text(_ s: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, at p: CGPoint, centered: Bool = true) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size * k, weight: weight), .foregroundColor: color]
        let str = NSAttributedString(string: s, attributes: attrs)
        let w = str.size().width
        str.draw(at: CGPoint(x: centered ? p.x * k - w / 2 : p.x * k, y: p.y * k))
    }
    text("Install Sami Delete Helper", size: 24, weight: .bold, color: greenDark, at: CGPoint(x: 330, y: 340))
    text("Drag it to Applications, then open it once.", size: 13, weight: .regular,
         color: NSColor(white: 0.30, alpha: 1), at: CGPoint(x: 330, y: 316))

    // Arrow between the two slots (icons are 100 pt; centres at x=145 and x=515, y=215 from top -> 185 from bottom).
    let arrow = NSBezierPath()
    arrow.move(to: CGPoint(x: 235 * k, y: 215 * k))
    arrow.line(to: CGPoint(x: 425 * k, y: 215 * k))
    arrow.lineWidth = 4 * k
    arrow.lineCapStyle = .round
    arrow.setLineDash([2 * k, 9 * k], count: 2, phase: 0)
    greenDark.withAlphaComponent(0.55).setStroke()
    arrow.stroke()
    let head = NSBezierPath()
    head.move(to: CGPoint(x: 412 * k, y: 230 * k))
    head.line(to: CGPoint(x: 432 * k, y: 215 * k))
    head.line(to: CGPoint(x: 412 * k, y: 200 * k))
    head.lineWidth = 4 * k
    head.lineCapStyle = .round
    head.lineJoinStyle = .round
    greenDark.withAlphaComponent(0.75).setStroke()
    head.stroke()

    text("It only ever confirms the “Allow Sami to delete…” prompt for a deletion you just started in Sami.",
         size: 11, weight: .regular, color: NSColor(white: 0.40, alpha: 1), at: CGPoint(x: 330, y: 46))
    text("Turn it on in Sami → Settings. Accessibility access is required.",
         size: 11, weight: .regular, color: NSColor(white: 0.40, alpha: 1), at: CGPoint(x: 330, y: 28))
}
png(bg, to: outDir.appendingPathComponent("dmg-background.png"))
print("assets written to \(outDir.path)")
