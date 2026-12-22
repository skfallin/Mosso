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

    /// WhatsApp rejects the whole pack when a sound, encoder delay included, goes over ten seconds.
    @Test func tenSecondsStayUnderWhatsAppLimit() throws {
        let p = pages(try OggOpus.encode(sine(seconds: 10)))
        let last = try #require(p.last).granule
        #expect(last < 480_000)
        // Only the packets needed: the final trim is shorter than one packet.
        #expect(p.dropFirst(2).reduce(0) { $0 + $1.packets } == Int(last + 959) / 960)
    }

    @Test func repairsSoundsSavedByOlderVersions() throws {
        let packets = (0..<502).map { Data(repeating: UInt8($0 % 251), count: 200 + $0 % 100) }
        // What older versions wrote for a ten-second sound: too long, with one packet too many.
        let old = OggOpus.mux(packets: packets, total: 480_312, preSkip: 312, serial: 7)
        #expect(pages(old).last?.granule == 480_312)
        let fixed = OggOpus.repaired(old)
        #expect(fixed == OggOpus.mux(packets: Array(packets.prefix(496)), total: 475_512, preSkip: 312, serial: 7))
        #expect(OggOpus.repaired(fixed) == fixed)

        let good = try OggOpus.encode(sine(seconds: 1.5))
        #expect(OggOpus.repaired(good) == good)
        #expect(OggOpus.repaired(Data("no".utf8)) == Data("no".utf8))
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
        #expect(CGImageSourceGetCount(image) >= 40) // at least 20 fps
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

    @Test func movingShapeLeavesNoTrail() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("t-\(UUID()).gif")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 4, nil)!
        for i in 0..<4 {
            let ctx = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 512,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: i * 32, y: 48, width: 32, height: 32))
            CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(dest))
        let source = try await SourceMedia.load(url)
        let out = try await WebPAnimator.makeSticker(source: source, layout: StickerLayout(), start: 0, duration: source.duration)
        let image = try #require(CGImageSourceCreateWithData(out.webp as CFData, nil))
        let last = try #require(CGImageSourceCreateImageAtIndex(image, CGImageSourceGetCount(image) - 1, nil))
        var pixels = [UInt8](repeating: 0, count: 4 * 4 * 4)
        let ctx = CGContext(data: &pixels, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(last, in: CGRect(x: 0, y: 0, width: 4, height: 4))
        let opaque = (0..<4).map { x in (0..<4).map { y in Int(pixels[(y * 4 + x) * 4 + 3]) }.reduce(0, +) }
        #expect(opaque[0] < 20 && opaque[1] < 20 && opaque[3] > 150)
    }

    @Test func payloadHasWhatsAppKeys() throws {
        let s = PayloadSticker(webp: Data([1]), emojis: ["😀"], accessibilityText: "", sound: Data([2]))
        let json = try PackPayload.json(identifier: "id", name: "Gatti", publisher: "Io", tray: Data([3]), stickers: [s, s, s])
        let obj = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        #expect(obj["animated_sticker_pack"] as? Bool == false)
        let first = (obj["stickers"] as! [[String: Any]])[0]
        #expect(first["sound_data"] as? String == Data([2]).base64EncodedString())
        #expect(first["accessibility_text"] == nil)
        #expect(throws: StickerError.self) { try PackPayload.json(identifier: "id", name: "x", publisher: "y", tray: Data(), stickers: [s]) }
    }

    @Test func photoBecomesStaticAndCanJoinAnAnimatedPack() async throws {
        // Noise: the worst case for the 100 KB limit.
        let side = 900
        var pixels = (0..<side * side * 4).map { $0 % 4 == 3 ? 255 : UInt8.random(in: 0...255) }
        let ctx = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("t-\(UUID()).png")
        try PackPayload.png(ctx.makeImage()!)!.write(to: url)
        let source = try await SourceMedia.load(url)
        #expect(source.isStill)
        let still = try await WebPAnimator.makeSticker(source: source, layout: .fill(for: source.size), start: 0, duration: 0).webp
        #expect(still.count <= Limits.staticBytes && !WebPAnimator.isAnimated(still))

        let clip = try await SourceMedia.load(fixture("clip.mp4"))
        let moving = try await WebPAnimator.makeSticker(source: clip, layout: StickerLayout(), start: 0, duration: 1).webp
        let text = String(repeating: "a", count: 200)
        let list = [still, moving, still].map { PayloadSticker(webp: $0, emojis: [], accessibilityText: text, sound: nil) }
        func pack(_ s: [PayloadSticker]) throws -> (animated: Bool, stickers: [[String: Any]]) {
            let obj = try JSONSerialization.jsonObject(with: PackPayload.json(identifier: "id", name: "x", publisher: "y", tray: Data(), stickers: s)) as! [String: Any]
            return (obj["animated_sticker_pack"] as! Bool, obj["stickers"] as! [[String: Any]])
        }
        let mixed = try pack(list)
        #expect(mixed.animated)
        for s in mixed.stickers {
            let data = try #require(Data(base64Encoded: s["image_data"] as! String))
            #expect(data.count <= Limits.animatedBytes)
            #expect(CGImageSourceGetCount(try #require(CGImageSourceCreateWithData(data as CFData, nil))) >= 2)
        }
        let photos = try pack([list[0], list[2], list[0]])
        #expect(!photos.animated)
        #expect((photos.stickers[0]["accessibility_text"] as! String).count == 125)
    }

    @Test func rangeStaysInsideTheMedia() {
        let limits = 0.5...10.0
        let r = ClipRange(start: 5, length: 4)
        #expect(r.moved(to: 99, duration: 20) == ClipRange(start: 16, length: 4))
        #expect(r.moved(to: -3, duration: 20).start == 0)
        #expect(r.withStart(-3, limits: limits) == ClipRange(start: 0, length: 9))
        #expect(r.withStart(20, limits: limits) == ClipRange(start: 8.5, length: 0.5))
        #expect(ClipRange(start: 12, length: 4).withStart(0, limits: limits) == ClipRange(start: 6, length: 10))
        #expect(r.withEnd(99, duration: 12, limits: limits).end == 12)
        #expect(r.withEnd(0, duration: 12, limits: limits).length == 0.5)
    }

    @Test func soundNeverOutlastsTheVideo() {
        let pick = ClipRange(start: 8, length: 10)
        #expect(pick.capped(to: 3.5, duration: 60) == ClipRange(start: 8, length: 3.5))
        #expect(pick.capped(to: 6, duration: 12).length == 4)
        #expect(pick.capped(to: 6, duration: 5).length == 0)
    }

    @Test func oneDragReachesTheLongestPiece() {
        // Handle at the edge: what was travelled plus what slid covers everything needed.
        #expect(100 + ClipRange.filmShift(travel: 100, room: 100, needed: 300) == 300)
        #expect(ClipRange.filmShift(travel: 45, room: 100, needed: 300) == 0)
        #expect(ClipRange.filmShift(travel: 90, room: 100, needed: 60) == 0)
        #expect(ClipRange.filmShift(travel: -50, room: 100, needed: 300) == 0)
        let steps = (0...20).map { Double($0) * 5 + ClipRange.filmShift(travel: Double($0) * 5, room: 100, needed: 300) }
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func finishedStickerIsKeptUnlessItChanges() async throws {
        let video = try await SourceMedia.load(fixture("clip.mp4"))
        let made = try await WebPAnimator.makeSticker(source: video, layout: StickerLayout(), start: 0, duration: 2)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("t-\(UUID()).webp")
        try made.webp.write(to: url)
        let source = try await SourceMedia.load(url)
        let same = try await WebPAnimator.makeSticker(source: source, layout: .fill(for: source.size), start: 0, duration: source.duration)
        #expect(same.webp == made.webp)
        let shorter = try await WebPAnimator.makeSticker(source: source, layout: StickerLayout(), start: 0, duration: 1)
        #expect(shorter.webp != made.webp && WebPAnimator.isAnimated(shorter.webp))
    }

    @Test func shorterPiecesAreAtLeastAsSmooth() async throws {
        let source = try await SourceMedia.load(fixture("clip.mp4"))
        let smoothness = try await WebPAnimator.smoothness(source: source, layout: StickerLayout(), start: 0, duration: 2)
        #expect(smoothness.fps(for: 1) <= source.stickerRate)
        #expect(smoothness.fps(for: 1) >= smoothness.fps(for: 10))
        #expect(smoothness.fps(for: 2) >= 20)
    }

    @Test func proxyHasSameLengthAndOnlyKeyframes() async throws {
        let source = try await SourceMedia.load(fixture("clip.mp4"))
        let url = try #require(await source.makeScrubProxy())
        let proxy = try await SourceMedia.load(url)
        #expect(abs(proxy.duration - source.duration) < 0.05 && proxy.size == source.size)
        let track = try #require(try await proxy.asset!.loadTracks(withMediaType: .video).first)
        let cursor = try #require(track.makeSampleCursorAtFirstSampleInDecodeOrder())
        var frames = 0
        repeat { frames += 1; #expect(cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue) } while cursor.stepInDecodeOrder(byCount: 1) == 1
        #expect(frames > 10)
    }

    /// The fixture's video track written again, with another transform or starting later. The caller deletes it.
    private func rewrittenClip(delay: Double = 0, transform: (CGSize) -> CGAffineTransform = { _ in .identity }) async throws -> URL {
        let original = AVURLAsset(url: fixture("clip.mp4"))
        let track = try #require(try await original.loadTracks(withMediaType: .video).first)
        let url = URL.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        let reader = try AVAssetReader(asset: original)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: try await track.load(.formatDescriptions).first)
        input.transform = transform(try await track.load(.naturalSize))
        writer.add(input)
        #expect(reader.startReading() && writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let shift = CMTime(seconds: delay, preferredTimescale: 600)
        while let sample = output.copyNextSampleBuffer() {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            let shift = shift + sample.outputPresentationTimeStamp - sample.presentationTimeStamp
            let timings = try sample.sampleTimingInfos().map {
                CMSampleTimingInfo(duration: $0.duration, presentationTimeStamp: $0.presentationTimeStamp + shift,
                                   decodeTimeStamp: $0.decodeTimeStamp + shift)
            }
            #expect(input.append(try CMSampleBuffer(copying: sample, withNewTiming: timings)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    /// Cut or downloaded videos often have their first frame a moment after zero.
    @Test func videoStartingLateHasNoGap() async throws {
        let url = try await rewrittenClip(delay: 0.1)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try await SourceMedia.load(url)
        let track = try #require(try await source.asset!.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.segments).first?.isEmpty == true)
        var frames = 0
        try await source.forEachImage(at: [0, 0.03, 0.06, 0.5]) { _ in frames += 1 }
        #expect(frames == 4)
        #expect(WebPAnimator.isAnimated(try await WebPAnimator.makeSticker(source: source, layout: StickerLayout(), start: 0, duration: 1).webp))

        let proxyURL = try #require(await source.makeScrubProxy())
        defer { try? FileManager.default.removeItem(at: proxyURL) }
        let proxy = try await SourceMedia.load(proxyURL)
        #expect(abs(proxy.duration - source.duration) < 0.05)
        let (a, b) = (try await grays(AVURLAsset(url: fixture("clip.mp4"))), try await grays(proxy.asset!))
        let difference = zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } / a.count
        #expect(difference < 12, "mean difference \(difference)")
    }

    /// A rotated video whose offset doesn't match its size, as resized downloads often have.
    @Test func proxyIgnoresAWrongRotationOffset() async throws {
        let natural = CGSize(width: 320, height: 240)
        let url = try await rewrittenClip { CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: $0.height * 2, ty: 0) }
        defer { try? FileManager.default.removeItem(at: url) }

        let source = try await SourceMedia.load(url)
        let proxyURL = try #require(await source.makeScrubProxy())
        defer { try? FileManager.default.removeItem(at: proxyURL) }
        let proxy = try await SourceMedia.load(proxyURL)
        #expect(source.size == CGSize(width: natural.height, height: natural.width) && proxy.size == source.size)
        let (a, b) = (try await grays(source.asset!), try await grays(proxy.asset!))
        let difference = zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } / a.count
        #expect(difference < 12, "mean difference \(difference)")
    }

    /// The first frame as 32x32 gray values.
    private func grays(_ asset: AVAsset) async throws -> [UInt8] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let image = try await generator.image(at: .zero).image
        var out = [UInt8](repeating: 0, count: 32 * 32)
        let context = try #require(CGContext(data: &out, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        return out
    }

    @Test func waveformCoversTheFile() async throws {
        let duration = try await StickerAudio.duration(of: fixture("tone.mp3"))
        var peaks: [Float] = []
        try await StickerAudio.peaks(from: fixture("tone.mp3"), duration: duration, perSecond: 8) { peaks += $0 }
        #expect(peaks.count == Int((duration * 8).rounded(.up)))
        #expect(peaks[1] > 0.01)
    }
}
