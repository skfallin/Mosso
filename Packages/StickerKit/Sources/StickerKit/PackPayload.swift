import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct PayloadSticker {
    public var webp: Data
    public var emojis: [String]
    public var accessibilityText: String
    public var sound: Data?
    public init(webp: Data, emojis: [String], accessibilityText: String, sound: Data?) {
        self.webp = webp; self.emojis = emojis; self.accessibilityText = accessibilityText; self.sound = sound
    }
}

/// The JSON WhatsApp reads from the pasteboard (github.com/WhatsApp/stickers, iOS README).
public enum PackPayload {
    public static let pasteboardType = "net.whatsapp.third-party.sticker-pack"

    public static func json(identifier: String, name: String, publisher: String, tray: Data, stickers: [PayloadSticker]) throws -> Data {
        guard (Limits.minStickers...Limits.maxStickers).contains(stickers.count) else {
            throw StickerError("Un pacchetto deve avere da \(Limits.minStickers) a \(Limits.maxStickers) sticker.")
        }
        let animated = stickers.contains { WebPAnimator.isAnimated($0.webp) }
        let maxText = animated ? Limits.maxAccessibilityText : Limits.maxStaticAccessibilityText
        let list: [[String: Any]] = try stickers.map { s in
            let webp = animated && !WebPAnimator.isAnimated(s.webp) ? try WebPAnimator.animateStill(s.webp) : s.webp
            var d: [String: Any] = ["image_data": webp.base64EncodedString()]
            if !s.emojis.isEmpty { d["emojis"] = Array(s.emojis.prefix(Limits.maxEmojis)) }
            if !s.accessibilityText.isEmpty { d["accessibility_text"] = String(s.accessibilityText.prefix(maxText)) }
            if let sound = s.sound { d["sound_data"] = sound.base64EncodedString() }
            return d
        }
        let pack: [String: Any] = [
            "identifier": identifier,
            "name": String(name.prefix(Limits.maxNameLength)),
            "publisher": String(publisher.prefix(Limits.maxNameLength)),
            "tray_image": tray.base64EncodedString(),
            "animated_sticker_pack": animated,
            "stickers": list,
        ]
        return try JSONSerialization.data(withJSONObject: pack)
    }

    /// 96×96 PNG for the pack icon.
    public static func trayPNG(from image: CGImage) -> Data? {
        let side = Limits.traySize
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let small = ctx.makeImage() else { return nil }
        return png(small)
    }

    public static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
