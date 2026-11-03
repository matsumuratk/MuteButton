// Draws the MuteButton app icon (a round remote button with a muted mic) as a 1024px PNG.
// Usage: swift tools/make-icon.swift <output.png>
import AppKit

let size = 1024
let output = CommandLine.arguments.dropFirst().first ?? "AppIcon-1024.png"

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func linear(_ ctx: CGContext, _ top: CGColor, _ bottom: CGColor, from: CGFloat, to: CGFloat) {
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: from), end: CGPoint(x: 512, y: to), options: [])
}

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// Background tile on the macOS icon grid (824pt body, drop shadow).
let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 24, color: color(0, 0, 0, 0.35))
ctx.addPath(tile)
ctx.setFillColor(color(0.12, 0.16, 0.45))
ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(tile)
ctx.clip()
linear(ctx, color(0.30, 0.42, 0.95), color(0.10, 0.13, 0.42), from: 924, to: 100)
ctx.restoreGState()

// Round button: dark rim, then a softly lit face.
let center = CGPoint(x: 512, y: 512)
func circle(_ radius: CGFloat) -> CGRect {
    CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
}
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: color(0, 0, 0, 0.45))
ctx.addEllipse(in: circle(310))
ctx.setFillColor(color(0.07, 0.09, 0.25))
ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addEllipse(in: circle(310))
ctx.clip()
linear(ctx, color(0.20, 0.25, 0.55), color(0.05, 0.07, 0.20), from: 822, to: 202)
ctx.restoreGState()
ctx.saveGState()
ctx.addEllipse(in: circle(276))
ctx.clip()
linear(ctx, color(1, 1, 1), color(0.82, 0.85, 0.92), from: 788, to: 236)
ctx.restoreGState()

// Microphone glyph, with a gap cut around the slash.
let ink = color(0.12, 0.16, 0.38)
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
ctx.setFillColor(ink)
ctx.addPath(CGPath(roundedRect: CGRect(x: 452, y: 450, width: 120, height: 210), cornerWidth: 60, cornerHeight: 60, transform: nil))
ctx.fillPath()
ctx.setStrokeColor(ink)
ctx.setLineWidth(28)
ctx.setLineCap(.round)
ctx.addArc(center: CGPoint(x: 512, y: 555), radius: 100, startAngle: .pi, endAngle: 0, clockwise: false)
ctx.move(to: CGPoint(x: 512, y: 455))
ctx.addLine(to: CGPoint(x: 512, y: 372))
ctx.move(to: CGPoint(x: 452, y: 372))
ctx.addLine(to: CGPoint(x: 572, y: 372))
ctx.strokePath()
ctx.setBlendMode(.clear)
ctx.setLineWidth(72)
ctx.move(to: CGPoint(x: 392, y: 690))
ctx.addLine(to: CGPoint(x: 632, y: 330))
ctx.strokePath()
ctx.endTransparencyLayer()

ctx.setBlendMode(.normal)
ctx.setStrokeColor(color(0.95, 0.27, 0.27))
ctx.setLineWidth(34)
ctx.setLineCap(.round)
ctx.move(to: CGPoint(x: 392, y: 690))
ctx.addLine(to: CGPoint(x: 632, y: 330))
ctx.strokePath()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
print("wrote \(output)")
