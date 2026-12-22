import CoreGraphics
import ImageIO
import Foundation
import UniformTypeIdentifiers

let S = 1024
let out = CommandLine.arguments[1]
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r/255, green: g/255, blue: b/255, alpha: a) }
// y-down coordinates
ctx.translateBy(x: 0, y: CGFloat(S)); ctx.scaleBy(x: 1, y: -1)

// Background: app accent, faint light from top-left
let bg = CGGradient(colorsSpace: cs, colors: [c(226, 84, 46), c(204, 59, 23), c(178, 46, 16)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 1024, y: 1024), options: [])

ctx.translateBy(x: 590, y: 512); ctx.rotate(by: -7 * .pi / 180)

// Speed lines (the "mosso" part)
ctx.setLineCap(.round); ctx.setLineWidth(40)
for (y, x0, len, a) in [(-130.0, -420.0, 150.0, 0.55), (0.0, -480.0, 175.0, 0.9), (130.0, -400.0, 130.0, 0.55)] {
    ctx.setStrokeColor(c(255, 240, 230, a))
    ctx.move(to: CGPoint(x: x0, y: y)); ctx.addLine(to: CGPoint(x: x0 + len, y: y)); ctx.strokePath()
}

// Sticker: rounded square with bottom-right corner peeled
let h: CGFloat = 250, r: CGFloat = 90, k: CGFloat = 180
let body = CGMutablePath()
body.move(to: CGPoint(x: -h + r, y: -h))
body.addArc(tangent1End: CGPoint(x: h, y: -h), tangent2End: CGPoint(x: h, y: h), radius: r)
body.addLine(to: CGPoint(x: h, y: h - k))
body.addLine(to: CGPoint(x: h - k, y: h))
body.addArc(tangent1End: CGPoint(x: -h, y: h), tangent2End: CGPoint(x: -h, y: -h), radius: r)
body.addArc(tangent1End: CGPoint(x: -h, y: -h), tangent2End: CGPoint(x: h, y: -h), radius: r)
body.closeSubpath()

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 10, height: -24), blur: 40, color: c(90, 20, 5, 0.45))
ctx.addPath(body); ctx.setFillColor(c(255, 255, 255)); ctx.fillPath()
ctx.restoreGState()

// Folded flap, reflected over the cut line
let flap = CGMutablePath()
flap.move(to: CGPoint(x: h, y: h - k))
flap.addLine(to: CGPoint(x: h - k, y: h))
flap.addQuadCurve(to: CGPoint(x: h, y: h - k), control: CGPoint(x: h - k * 0.92, y: h - k * 0.92))
flap.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: -6, height: 10), blur: 22, color: c(120, 40, 15, 0.35))
ctx.addPath(flap); ctx.setFillColor(c(247, 222, 208)); ctx.fillPath()
ctx.restoreGState()

let img = ctx.makeImage()!
let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dst, img, nil); precondition(CGImageDestinationFinalize(dst))
