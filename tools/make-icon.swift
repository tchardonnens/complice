// Renders the app icon: two overlapping hearts, white on black.
// Usage: swift tools/make-icon.swift Complice/Assets.xcassets/AppIcon.appiconset/icon.png
import CoreGraphics
import Foundation
import ImageIO

let size = 1024.0
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
// No alpha channel: App Store icons must be opaque.
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.translateBy(x: 0, y: size)
ctx.scaleBy(x: 1, y: -1) // top-left origin, so the coordinates below read top-down

func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(colorSpace: srgb, components: [r, g, b, a])!
}

ctx.setFillColor(color(0, 0, 0))
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

/// A heart of width `w` whose top-left corner of the bounding box is (x, y).
func heart(x: Double, y: Double, w: Double) -> CGPath {
    let p = CGMutablePath()
    let h = w * 0.9
    p.move(to: CGPoint(x: x + w / 2, y: y + h))
    p.addCurve(to: CGPoint(x: x, y: y + h * 0.3),
               control1: CGPoint(x: x + w * 0.2, y: y + h * 0.75), control2: CGPoint(x: x, y: y + h * 0.55))
    p.addArc(center: CGPoint(x: x + w * 0.25, y: y + h * 0.3), radius: w * 0.25, startAngle: .pi, endAngle: 0, clockwise: false)
    p.addArc(center: CGPoint(x: x + w * 0.75, y: y + h * 0.3), radius: w * 0.25, startAngle: .pi, endAngle: 0, clockwise: false)
    p.addCurve(to: CGPoint(x: x + w / 2, y: y + h),
               control1: CGPoint(x: x + w, y: y + h * 0.55), control2: CGPoint(x: x + w * 0.8, y: y + h * 0.75))
    p.closeSubpath()
    return p
}

// Back heart: white outline. Front heart: solid white, ringed in black so it cuts into the outline.
let front = heart(x: 400, y: 380, w: 430)
ctx.setStrokeColor(color(1, 1, 1))
ctx.setLineWidth(28)
ctx.setLineJoin(.round)
ctx.addPath(heart(x: 190, y: 250, w: 430))
ctx.strokePath()
ctx.setStrokeColor(color(0, 0, 0))
ctx.setLineWidth(56)
ctx.addPath(front)
ctx.strokePath()
ctx.setFillColor(color(1, 1, 1))
ctx.addPath(front)
ctx.fillPath()

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
precondition(CGImageDestinationFinalize(dest), "could not write \(url.path)")
