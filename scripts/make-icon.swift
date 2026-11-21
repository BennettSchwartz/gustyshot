// Draws GustyShot's original app icon with CoreGraphics and writes a macOS .iconset folder.
// Usage: swift scripts/make-icon.swift <output.iconset>
//
// Design: a warm orange squircle with a soft top light, white viewfinder corners, and three
// "gust" strokes sweeping through the frame. Entirely original artwork drawn in code.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: a
    )
}

func render(size: Int) -> CGImage {
    let s = CGFloat(size)
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s / 1024, y: s / 1024)

    // Squircle body on the standard macOS icon grid (824pt body inside a 1024 canvas).
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Drop shadow.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(shape); ctx.setFillColor(color(0xEA580C)); ctx.fillPath()
    ctx.restoreGState()

    // Gradient fill.
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let grad = CGGradient(colorsSpace: space, colors: [color(0xFB923C), color(0xEA580C), color(0xC2410C)] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // Glassy top light.
    let light = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.35), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(light, startCenter: CGPoint(x: 512, y: 980), startRadius: 0, endCenter: CGPoint(x: 512, y: 980), endRadius: 620, options: [])
    ctx.restoreGState()

    // Inner rim highlight.
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 3, dy: 3), cornerWidth: 183, cornerHeight: 183, transform: nil))
    ctx.setStrokeColor(color(0xFFFFFF, 0.28)); ctx.setLineWidth(6); ctx.strokePath()
    ctx.restoreGState()

    // Viewfinder corners.
    ctx.setStrokeColor(color(0xFFFFFF)); ctx.setLineWidth(46); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    let f = CGRect(x: 250, y: 250, width: 524, height: 524), arm: CGFloat = 120
    let corners: [(CGPoint, CGFloat, CGFloat)] = [
        (CGPoint(x: f.minX, y: f.maxY), 1, -1), (CGPoint(x: f.maxX, y: f.maxY), -1, -1),
        (CGPoint(x: f.minX, y: f.minY), 1, 1), (CGPoint(x: f.maxX, y: f.minY), -1, 1),
    ]
    for (p, dx, dy) in corners {
        ctx.move(to: CGPoint(x: p.x, y: p.y + dy * arm))
        ctx.addLine(to: p)
        ctx.addLine(to: CGPoint(x: p.x + dx * arm, y: p.y))
    }
    ctx.strokePath()

    // Three gust strokes with curled ends.
    ctx.setLineWidth(38)
    func gust(y: CGFloat, from x0: CGFloat, to x1: CGFloat, curl: CGFloat) {
        ctx.move(to: CGPoint(x: x0, y: y))
        ctx.addLine(to: CGPoint(x: x1, y: y))
        ctx.addArc(center: CGPoint(x: x1, y: y + curl), radius: abs(curl), startAngle: -.pi / 2, endAngle: .pi * 0.9, clockwise: false)
        ctx.strokePath()
    }
    gust(y: 590, from: 330, to: 600, curl: 52)
    gust(y: 500, from: 380, to: 690, curl: 0.001)
    ctx.move(to: CGPoint(x: 330, y: 410)); ctx.addLine(to: CGPoint(x: 560, y: 410))
    ctx.addArc(center: CGPoint(x: 560, y: 358), radius: 52, startAngle: .pi / 2, endAngle: -.pi * 0.9, clockwise: true)
    ctx.strokePath()

    return ctx.makeImage()!
}

let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes {
    let url = URL(fileURLWithPath: out).appendingPathComponent("\(name).png")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, render(size: px), nil)
    CGImageDestinationFinalize(dest)
}
print("Wrote \(out)")
