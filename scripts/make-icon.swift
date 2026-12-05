// Renders the app icon (source of truth: this file) into an .iconset and compiles Resources/AppIcon.icns.
// Usage: swift scripts/make-icon.swift [--preview out.png]
//
// Design (flat, Big Sur/Tahoe style): Apple icon grid (824pt squircle on a 1024 canvas). Deep graphite→navy body,
// a bold two-tone blue folder, and on its front a white chevron with speed lines (fast, keyboard-first
// navigation) over a faint hint of the 1:4:3 three-column layout.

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
    let body = squircle(center: center, half: 412)

    // Body: soft shadow, deep graphite→navy, faint top light. Flat: no gloss, one gentle gradient.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: rgb(0x000000, 0.35))
    ctx.addPath(body)
    ctx.setFillColor(rgb(0x1B2440))
    ctx.fillPath()
    ctx.restoreGState()
    linear(ctx, body, [rgb(0x2C3A63), rgb(0x161D36)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
    ctx.saveGState()
    ctx.addPath(body)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.10))
    ctx.setLineWidth(4)
    ctx.strokePath()
    ctx.restoreGState()

    // Folder back with tab: flat mid blue.
    let back = CGMutablePath()
    back.addPath(rounded(CGRect(x: 196, y: 262, width: 632, height: 452), 52))
    back.addPath(rounded(CGRect(x: 196, y: 650, width: 262, height: 110), 44))
    ctx.addPath(back)
    ctx.setFillColor(rgb(0x2F6FEB))
    ctx.fillPath()

    // Folder front: brighter blue, a tiny vertical gradient for depth, crisp shadow edge on the back.
    let front = rounded(CGRect(x: 196, y: 214, width: 632, height: 432), 52)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 22, color: rgb(0x0A1230, 0.35))
    ctx.addPath(front)
    ctx.setFillColor(rgb(0x4B8DFF))
    ctx.fillPath()
    ctx.restoreGState()
    linear(ctx, front, [rgb(0x5C9BFF), rgb(0x3E7FF6)], from: CGPoint(x: 512, y: 646), to: CGPoint(x: 512, y: 214))
    // Top edge highlight of the front.
    ctx.saveGState()
    ctx.addPath(front)
    ctx.clip()
    ctx.setFillColor(rgb(0xFFFFFF, 0.22))
    ctx.fill(CGRect(x: 196, y: 640, width: 632, height: 6))
    ctx.restoreGState()

    let inner = CGRect(x: 236, y: 254, width: 552, height: 352)

    // Chevron (›) with a motion trail: keyboard-fast navigation. White, round caps.
    let cy = inner.midY
    let tip = CGPoint(x: 676, y: cy)
    let arm: CGFloat = 118
    let chev = CGMutablePath()
    chev.move(to: CGPoint(x: tip.x - arm, y: cy + arm))
    chev.addLine(to: tip)
    chev.addLine(to: CGPoint(x: tip.x - arm, y: cy - arm))
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: rgb(0x0A1A5A, 0.28))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.addPath(chev)
    ctx.setStrokeColor(rgb(0xFFFFFF))
    ctx.setLineWidth(66)
    ctx.strokePath()
    // Motion trail: three dashes, the middle one longest, fading leftwards.
    let trail: [(dy: CGFloat, start: CGFloat, alpha: CGFloat)] = [(78, 380, 0.55), (0, 300, 0.9), (-78, 380, 0.55)]
    for t in trail {
        ctx.setStrokeColor(t.dy == 0 ? rgb(0xFFC447) : rgb(0xFFFFFF, t.alpha))
        ctx.setLineWidth(30)
        ctx.move(to: CGPoint(x: t.start, y: cy + t.dy))
        ctx.addLine(to: CGPoint(x: 470, y: cy + t.dy))
        ctx.strokePath()
    }
    ctx.restoreGState()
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
