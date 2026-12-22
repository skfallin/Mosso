import AVFoundation
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import StickerKit

func fixture(_ name: String) -> URL {
    Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
}

func sine(seconds: Double, freq: Float = 440) -> [Float] {
    (0..<Int(seconds * 48000)).map { 0.5 * sin(2 * .pi * freq * Float($0) / 48000) }
}

/// Same checks WhatsApp runs (iOS/WAStickersThirdParty/SoundData.swift).
func whatsAppOpusDurationMs(_ d: Data) -> Double? {
    let b = [UInt8](d)
    guard b.count > 47, Array(b[0..<4]) == Array("OggS".utf8), Array(b[28..<36]) == Array("OpusHead".utf8) else { return nil }
    let preSkip = UInt64(b[38]) | UInt64(b[39]) << 8
    guard let last = (0...(b.count - 14)).last(where: { Array(b[$0..<$0 + 4]) == Array("OggS".utf8) }) else { return nil }
    let granule = (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[last + 6 + $1]) << (8 * $1) }
    guard granule != .max, granule > preSkip else { return nil }
    return Double(granule - preSkip) * 1000 / 48000
}

struct OggPage { var flags: UInt8; var granule: UInt64; var packets: Int; var crcOK: Bool }

func pages(_ d: Data) -> [OggPage] {
    var out: [OggPage] = []
    var i = 0
    let b = [UInt8](d)
    while i + 27 <= b.count {
        let n = Int(b[i + 26])
        let lacing = b[(i + 27)..<(i + 27 + n)]
        let size = 27 + n + lacing.reduce(0) { $0 + Int($1) }
        var page = Data(b[i..<i + size])
        let crc = page[22..<26].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * $1.offset) }
        page.replaceSubrange(22..<26, with: [0, 0, 0, 0])
        let granule = (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[i + 6 + $1]) << (8 * $1) }
        out.append(OggPage(flags: b[i + 5], granule: granule, packets: lacing.filter { $0 < 255 }.count, crcOK: OggOpus.crc32(page) == crc))
        i += size
    }
    return out
}

@Suite struct OggOpusTests {
    @Test func durationAndGranulesMatchWhatsAppRules() throws {
        let samples = sine(seconds: 1.5)
        let data = try OggOpus.encode(samples)
        #expect(whatsAppOpusDurationMs(data) == 1500)

        let p = pages(data)
        #expect(p.allSatisfy { $0.crcOK })
        #expect(p.first?.flags == 0x02)
        #expect(p.last?.flags == 0x04)
        // No gaps: every page before the last ends exactly after its packets.
        var packets = 0
        for page in p.dropFirst(2).dropLast() {
            packets += page.packets
            #expect(page.granule == UInt64(packets * 960))
        }
        #expect(data.count < Limits.soundBytes)
    }

    @Test func coreAudioDecodesOutput() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("t-\(UUID()).opus")
        try OggOpus.encode(sine(seconds: 1)).write(to: url)
        let file = try AVAudioFile(forReading: url)
        #expect(abs(Double(file.length) / file.processingFormat.sampleRate - 1) < 0.05)
    }
}

@Suite struct AudioTests {
    @Test(arguments: ["tone.mp3", "tone.ogg", "clip.mp4"])
    func makesSoundFromAnySource(_ name: String) async throws {
        let sound = try await StickerAudio.makeSound(from: fixture(name), start: 0.5, duration: 1)
        let ms = try #require(whatsAppOpusDurationMs(sound))
        #expect(abs(ms - 1000) < 30)
    }

    @Test func normalisesWithoutClipping() {
        let out = StickerAudio.process(sine(seconds: 0.5).map { $0 * 0.05 })
        let peak = out.map(abs).max()!
        #expect(peak <= 0.95 && peak > 0.1)
        #expect(out.first == 0)
    }
}

@Suite struct StickerTests {
    @Test func layoutFitAndFill() {
        let wide = CGSize(width: 1920, height: 1080)
        let fit = StickerLayout().rect(for: wide)
        #expect(fit.width == 512 && abs(fit.height - 288) < 0.001 && abs(fit.minY - 112) < 0.001)
        let fill = StickerLayout.fill(for: wide).rect(for: wide)
        #expect(abs(fill.height - 512) < 0.001 && fill.minY.magnitude < 0.001)
        #expect(StickerLayout(offsetX: 64).rect(for: wide, side: 256).minX == 32)
    }

    @Test func videoBecomesAnimatedWebP() async throws {
        let source = try await SourceMedia.load(fixture("clip.mp4"))
        #expect(source.hasAudio && source.size == CGSize(width: 320, height: 240))
        let out = try await WebPAnimator.makeSticker(source: source, layout: StickerLayout(), start: 0, duration: 2)
        #expect(out.webp.count <= Limits.animatedBytes)
        #expect(WebPAnimator.isAnimated(out.webp))
        let image = try #require(CGImageSourceCreateWithData(out.webp as CFData, nil))
        #expect(CGImageSourceGetCount(image) > 10)
        let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as! [CFString: Any]
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 512)
        #expect(out.poster.width == 512)
    }

    @Test func gifLoadsWithDelays() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("t-\(UUID()).gif")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 3, nil)!
        for i in 0..<3 {
            let ctx = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 160,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(red: Double(i) / 2, green: 0, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
            CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(dest))
        let source = try await SourceMedia.load(url)
        #expect(source.frames.count == 3)
        #expect(abs(source.duration - 0.6) < 0.01)
        let out = try await WebPAnimator.makeSticker(source: source, layout: .fill(for: source.size), start: 0, duration: source.duration)
        #expect(WebPAnimator.isAnimated(out.webp))
    }

    @Test func payloadHasWhatsAppKeys() throws {
        let s = PayloadSticker(webp: Data([1]), emojis: ["😀"], accessibilityText: "", sound: Data([2]))
        let json = try PackPayload.json(identifier: "id", name: "Gatti", publisher: "Io", tray: Data([3]), stickers: [s, s, s])
        let obj = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        #expect(obj["animated_sticker_pack"] as? Bool == true)
        let first = (obj["stickers"] as! [[String: Any]])[0]
        #expect(first["sound_data"] as? String == Data([2]).base64EncodedString())
        #expect(first["accessibility_text"] == nil)
        #expect(throws: StickerError.self) { try PackPayload.json(identifier: "id", name: "x", publisher: "y", tray: Data(), stickers: [s]) }
    }
}
