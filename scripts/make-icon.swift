// Renders the app icon (source of truth: this file) into an .iconset and compiles Resources/AppIcon.icns.
// Usage: swift scripts/make-icon.swift [--preview out.png]
//
// Design (flat, borderless, Claude-app style): Apple icon grid (824pt squircle on a 1024 canvas), one solid warm
// terracotta fill, and a single cream glyph: a folder silhouette with a chevron (fast, keyboard-first navigation)
// cut out of its front. No stroke, shadow, gloss or gradient.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let canvas: CGFloat = 1024

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

/// Apple-style continuous-corner squircle: superellipse |x|^n + |y|^n = 1.
func squircle(center: CGPoint, half: CGFloat, n: CGFloat = 5) -> CGPath {
    let p = CGMutablePath()
    let steps = 720
    for k in 0..<steps {
        let t = CGFloat(k) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = center.x + half * copysign(pow(abs(c), 2 / n), c)
        let y = center.y + half * copysign(pow(abs(s), 2 / n), s)
        k == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
    }
    p.closeSubpath()
    return p
}

func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func linear(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func draw(_ ctx: CGContext) {
    let center = CGPoint(x: canvas / 2, y: canvas / 2)

    // Body: one flat terracotta fill, edge to edge of the squircle.
    ctx.addPath(squircle(center: center, half: 412))
    ctx.setFillColor(rgb(0xD97757))
    ctx.fillPath()

    let cream = rgb(0xF5F0E6)

    // Folder silhouette: tab + body as one cream shape.
    let folder = CGMutablePath()
    folder.addPath(rounded(CGRect(x: 232, y: 250, width: 560, height: 430), 56))
    folder.addPath(rounded(CGRect(x: 232, y: 610, width: 236, height: 130), 48))
    folder.addRect(CGRect(x: 232, y: 600, width: 120, height: 90))  // square joint on the left edge
    ctx.addPath(folder)
    ctx.setFillColor(cream)
    ctx.fillPath()

    // Chevron cut out of the front panel, in the body colour.
    let cy: CGFloat = 430
    let tip = CGPoint(x: 600, y: cy)
    let arm: CGFloat = 96
    let chev = CGMutablePath()
    chev.move(to: CGPoint(x: tip.x - arm, y: cy + arm))
    chev.addLine(to: tip)
    chev.addLine(to: CGPoint(x: tip.x - arm, y: cy - arm))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.addPath(chev)
    ctx.setStrokeColor(rgb(0xD97757))
    ctx.setLineWidth(60)
    ctx.strokePath()
    // Motion line behind the chevron.
    ctx.setLineWidth(44)
    ctx.move(to: CGPoint(x: 352, y: cy))
    ctx.addLine(to: CGPoint(x: 442, y: cy))
    ctx.strokePath()
}

func render(size: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    ctx.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    draw(ctx)
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, _ url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--preview"), i + 1 < args.count {
    writePNG(render(size: 1024), URL(fileURLWithPath: args[i + 1]))
    exit(0)
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(getpid()).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    writePNG(render(size: base), iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(render(size: base * 2), iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let out = root.appendingPathComponent("Resources/AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try p.run()
p.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(p.terminationStatus == 0 ? "wrote \(out.path)" : "iconutil failed")
