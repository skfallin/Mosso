import CoreGraphics

/// Where the source sits inside the 512×512 sticker. Scale 1 means aspect-fit.
public struct StickerLayout: Codable, Equatable, Sendable {
    public var scale: Double
    /// Offset of the centre, in sticker pixels.
    public var offsetX: Double
    public var offsetY: Double

    public init(scale: Double = 1, offsetX: Double = 0, offsetY: Double = 0) {
        self.scale = scale; self.offsetX = offsetX; self.offsetY = offsetY
    }

    public static let scaleRange = 0.25...6.0

    /// Scale that covers the whole canvas.
    public static func fill(for size: CGSize) -> StickerLayout {
        StickerLayout(scale: max(size.width, size.height) / max(min(size.width, size.height), 1))
    }

    /// Frame of the source in a square of side `side`, top-left origin.
    public func rect(for size: CGSize, side: Double = Double(Limits.canvas)) -> CGRect {
        let base = side / max(size.width, size.height, 1)
        let w = size.width * base * scale, h = size.height * base * scale
        let k = side / Double(Limits.canvas)
        return CGRect(x: (side - w) / 2 + offsetX * k, y: (side - h) / 2 + offsetY * k, width: w, height: h)
    }
}

public enum StickerRenderer {
    static let side = Limits.canvas

    /// Draws `image` into premultiplied RGBA `pixels` (side×side×4), transparent elsewhere.
    static func draw(_ image: CGImage, size: CGSize, layout: StickerLayout, into pixels: UnsafeMutableRawPointer) {
        let ctx = CGContext(data: pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.clear(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.interpolationQuality = .high
        let r = layout.rect(for: size)
        // CoreGraphics is bottom-left origin.
        ctx.draw(image, in: CGRect(x: r.minX, y: Double(side) - r.maxY, width: r.width, height: r.height))
    }

    public static func render(_ image: CGImage, size: CGSize, layout: StickerLayout) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(image, size: size, layout: layout, into: ctx.data!)
        return ctx.makeImage()!
    }
}
