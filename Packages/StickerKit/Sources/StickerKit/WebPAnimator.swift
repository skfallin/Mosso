import CoreGraphics
import Foundation
import libwebp

public struct StickerOutput: @unchecked Sendable {
    public let webp: Data
    /// First frame, used for the tray icon and as a still preview.
    public let poster: CGImage
}

/// How many frames a second fit in WhatsApp's 500 KB, by length.
public struct Smoothness: Sendable {
    /// Smoothest first: frames a second, bytes of the first frame, bytes a second after it.
    let paces: [(fps: Double, first: Int, perSecond: Double)]

    public func fps(for length: Double) -> Double {
        (paces.first { Double($0.first) + $0.perSecond * length <= Double(Limits.animatedBytes) } ?? paces[paces.count - 1]).fps
    }
}

/// Renders a clip into an animated WebP, or a photo into a static one, within WhatsApp's size limits.
public enum WebPAnimator {
    static let side = Limits.canvas
    /// How often a source frame is kept and the lowest quality worth it, smoothest first: below that, fewer and
    /// cleaner frames look better. From a 30 fps video: 30, 20, 15, 12, 10, 7.5 and 5 fps.
    static let paces: [(every: Double, minQuality: Int)] = [(1, 20), (1.5, 18), (2, 10), (2.5, 8), (3, 6), (4, 4), (6, 1)]
    static let maxQuality = 90

    public static func makeSticker(source: SourceMedia, layout: StickerLayout, start: Double, duration: Double,
                                   progress: (Double) -> Void = { _ in }) async throws -> StickerOutput {
        if let ready = finished(source, layout: layout, start: start, duration: duration) { return ready }
        if source.isStill, let image = source.frames.first {
            var pixels = Data(count: side * side * 4)
            pixels.withUnsafeMutableBytes { StickerRenderer.draw(image, size: source.size, layout: layout, into: $0.baseAddress!) }
            unpremultiply(&pixels)
            return StickerOutput(webp: try encodeStill(pixels), poster: StickerRenderer.render(image, size: source.size, layout: layout))
        }
        let length = min(duration, Limits.maxDuration, source.duration - start)
        guard length > 0.1 else { throw StickerError("Il tratto scelto è troppo corto.") }
        let rate = source.stickerRate
        let count = max(2, Int(length * rate + 0.01))
        // A little after each frame starts, so rounding never picks the one before.
        let times = (0..<count).map { start + (Double($0) + 0.25) / rate }
        let maxPixel = min(2048, max(512, 512 * layout.scale)).rounded()

        let encoder = FrameEncoder(clip: layout.rect(for: source.size))
        var read = 0
        var first = Data()
        var poster: CGImage?
        try await source.forEachImage(at: times, maxPixel: maxPixel) { image in
            var pixels = Data(count: side * side * 4)
            pixels.withUnsafeMutableBytes { StickerRenderer.draw(image, size: source.size, layout: layout, into: $0.baseAddress!) }
            if poster == nil { poster = StickerRenderer.render(image, size: source.size, layout: layout) }
            unpremultiply(&pixels)
            if read == 0 { first = pixels }
            try encoder.add(pixels)
            read += 1
            progress(0.5 * Double(read) / Double(count))
        }
        guard let poster else { throw StickerError("Non riesco a leggere i fotogrammi.") }

        let endMs = Int((length * 1000).rounded(.down))
        for (i, pace) in paces.enumerated() {
            let steps = encoder.plan(Array(Set(Swift.stride(from: 0, to: Double(count), by: pace.every).map { Int($0) })).sorted())
            // Nothing moves in this piece: it follows the static rules.
            if steps.count < 2 { return StickerOutput(webp: try encodeStill(first), poster: poster) }
            progress(0.5 + 0.05 * Double(i))
            var sizes: [Int: Int] = [:]
            func estimate(_ quality: Int) throws -> Int {
                if let size = sizes[quality] { return size }
                let size = try encoder.estimate(steps, quality: quality)
                sizes[quality] = size
                return size
            }
            guard try estimate(pace.minQuality) <= Limits.animatedBytes else { continue }
            var best: Data?
            var low = pace.minQuality, high = maxQuality
            var target = Double(Limits.animatedBytes) * 0.98
            for round in 0..<4 where low <= high {
                // The best quality in range whose estimate fits.
                var quality = low, top = high
                while quality < top {
                    let middle = (quality + top + 1) / 2
                    if Double(try estimate(middle)) <= target { quality = middle } else { top = middle - 1 }
                }
                let data = try encoder.encode(steps, interval: 1000 / rate, endMs: endMs, quality: quality)
                progress(0.85 + 0.03 * Double(round))
                if data.count <= Limits.animatedBytes {
                    best = data
                    if data.count > Limits.animatedBytes * 95 / 100 { break }
                    low = quality + 1
                } else {
                    high = quality - 1
                }
                // The estimate was off by this much: allow for it in the next round.
                target = Double(Limits.animatedBytes) * 0.98 * Double(try estimate(quality)) / Double(data.count)
            }
            if let best { return StickerOutput(webp: best, poster: poster) }
        }
        throw StickerError("Lo sticker supera 500 KB anche alla qualità minima. Accorcia il tratto o ingrandisci meno.")
    }

    /// A WebP that already follows the rules and is used whole stays as it is: compressing it again would only blur it.
    private static func finished(_ source: SourceMedia, layout: StickerLayout, start: Double, duration: Double) -> StickerOutput? {
        guard source.url.pathExtension.lowercased() == "webp", layout == StickerLayout(), start == 0,
              source.size == CGSize(width: side, height: side), source.duration <= Limits.maxDuration,
              source.isStill || duration >= source.duration - 0.001,
              let first = source.frames.first, let data = try? Data(contentsOf: source.url),
              data.count <= (source.isStill ? Limits.staticBytes : Limits.animatedBytes) else { return nil }
        return StickerOutput(webp: data, poster: StickerRenderer.render(first, size: source.size, layout: layout))
    }

    /// Reads a few short bursts of the piece to tell how smooth its sticker can be, at this or another length.
    public static func smoothness(source: SourceMedia, layout: StickerLayout, start: Double, duration: Double) async throws -> Smoothness {
        let rate = source.stickerRate
        let count = max(2, Int(duration * rate + 0.01))
        // Twelve source frames hold two steps even of the slowest pace.
        let burst = min(12, count - 1)
        let bursts = count > 3 * (burst + 1) ? 3 : 1
        let encoder = FrameEncoder(clip: layout.rect(for: source.size))
        let times = (0..<bursts).flatMap { b in
            let first = bursts == 1 ? 0 : (count - 1 - burst) * b / (bursts - 1)
            return (0...burst).map { start + (Double(first + $0) + 0.25) / rate }
        }
        try await source.forEachImage(at: times, maxPixel: min(2048, max(512, 512 * layout.scale)).rounded()) { image in
            try Task.checkCancellation()
            var pixels = Data(count: side * side * 4)
            pixels.withUnsafeMutableBytes { StickerRenderer.draw(image, size: source.size, layout: layout, into: $0.baseAddress!) }
            unpremultiply(&pixels)
            try encoder.add(pixels)
        }
        // Reading a slow source more often adds no frames.
        let own = source.isVideo ? source.frameRate : Double(source.frames.count) / source.duration
        var measured: [(fps: Double, first: Int, perSecond: Double)] = []
        for pace in paces {
            try Task.checkCancellation()
            var first = 0, later = 0
            for b in 0..<bursts {
                let base = b * (burst + 1)
                let picked = Swift.stride(from: 0, through: Double(burst), by: pace.every).map { base + Int($0) }
                let sizes = try encoder.sizes(encoder.plan(picked), quality: pace.minQuality)
                first = max(first, sizes[0])
                later += sizes.dropFirst().reduce(0, +)
            }
            measured.append((min(rate / pace.every, own > 0 ? own : rate),
                             first, Double(later) * rate / Double(bursts * burst)))
            // Slower paces are for longer pieces than any allowed.
            if Double(first) + measured[measured.count - 1].perSecond * Limits.maxDuration <= Double(Limits.animatedBytes) { break }
        }
        return Smoothness(paces: measured)
    }

    static func encodeStill(_ pixels: Data) throws -> Data {
        for quality: Float in [92, 82, 70, 55, 40, 25, 10] {
            var bytes: UnsafeMutablePointer<UInt8>?
            let count = pixels.withUnsafeBytes {
                WebPEncodeRGBA($0.bindMemory(to: UInt8.self).baseAddress, Int32(side), Int32(side), Int32(side * 4), quality, &bytes)
            }
            defer { WebPFree(bytes) }
            guard count > 0, let bytes else { throw StickerError("Codifica WebP non riuscita.") }
            if count <= Limits.staticBytes { return Data(bytes: bytes, count: count) }
        }
        throw StickerError("L'immagine supera 100 KB anche alla qualità minima. Prova a ingrandirla meno.")
    }

    /// The same still image as a two-frame animation: WhatsApp wants packs all static or all animated,
    /// so this is how a photo joins a pack that has moving stickers.
    static func animateStill(_ webp: Data) throws -> Data {
        let failure = StickerError("Codifica WebP non riuscita.")
        guard let mux = WebPMuxNew() else { throw failure }
        defer { WebPMuxDelete(mux) }
        var out = WebPData()
        defer { WebPDataClear(&out) }
        try webp.withUnsafeBytes { raw in
            var frame = WebPMuxFrameInfo()
            frame.bitstream = WebPData(bytes: raw.bindMemory(to: UInt8.self).baseAddress, size: raw.count)
            frame.duration = 1000
            frame.id = WEBP_CHUNK_ANMF
            frame.dispose_method = WEBP_MUX_DISPOSE_NONE
            frame.blend_method = WEBP_MUX_NO_BLEND
            var params = WebPMuxAnimParams(bgcolor: 0, loop_count: 0)
            guard WebPMuxPushFrame(mux, &frame, 1) == WEBP_MUX_OK, WebPMuxPushFrame(mux, &frame, 1) == WEBP_MUX_OK,
                  WebPMuxSetAnimationParams(mux, &params) == WEBP_MUX_OK, WebPMuxAssemble(mux, &out) == WEBP_MUX_OK
            else { throw failure }
        }
        guard let bytes = out.bytes else { throw failure }
        return Data(bytes: bytes, count: out.size)
    }

    public static func isAnimated(_ data: Data) -> Bool {
        data.prefix(64).range(of: Data("ANIM".utf8)) != nil
    }

    static func unpremultiply(_ pixels: inout Data) {
        pixels.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in Swift.stride(from: 0, to: p.count, by: 4) {
                let a = UInt32(p[i + 3])
                if a == 255 { continue }
                if a == 0 { p[i] = 0; p[i + 1] = 0; p[i + 2] = 0; continue }
                for c in 0..<3 { p[i + c] = UInt8(min(255, UInt32(p[i + c]) * 255 / a)) }
            }
        }
    }
}
