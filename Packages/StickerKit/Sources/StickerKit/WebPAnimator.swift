import CoreGraphics
import Foundation
import libwebp

public struct StickerOutput: @unchecked Sendable {
    public let webp: Data
    /// First frame, used for the tray icon and as a still preview.
    public let poster: CGImage
}

/// Renders a clip into an animated WebP, or a photo into a static one, within WhatsApp's size limits.
public enum WebPAnimator {
    static let side = Limits.canvas
    /// Tried in order until the file fits: (keep every Nth frame, lossy quality).
    static let attempts: [(stride: Int, quality: Float)] = [(1, 75), (1, 60), (1, 45), (2, 50), (2, 35), (3, 30), (4, 20)]
    /// 120 frames ≈ 120 MB of RGBA at most, then the frame rate drops.
    static let maxFrames = 120.0

    public static func makeSticker(source: SourceMedia, layout: StickerLayout, start: Double, duration: Double,
                                   progress: (Double) -> Void = { _ in }) async throws -> StickerOutput {
        if source.isStill, let image = source.frames.first {
            var pixels = Data(count: side * side * 4)
            pixels.withUnsafeMutableBytes { StickerRenderer.draw(image, size: source.size, layout: layout, into: $0.baseAddress!) }
            unpremultiply(&pixels)
            return StickerOutput(webp: try encodeStill(pixels), poster: StickerRenderer.render(image, size: source.size, layout: layout))
        }
        let length = min(duration, Limits.maxDuration, source.duration - start)
        guard length > 0.1 else { throw StickerError("Il tratto scelto è troppo corto.") }
        let count = max(2, Int(length * min(15, maxFrames / length)))
        let interval = length / Double(count)
        let times = (0..<count).map { start + Double($0) * interval }
        let maxPixel = min(2048, max(512, 512 * layout.scale)).rounded()

        var frames: [Data] = []
        var poster: CGImage?
        try await source.forEachImage(at: times, maxPixel: maxPixel) { image in
            var pixels = Data(count: side * side * 4)
            pixels.withUnsafeMutableBytes { StickerRenderer.draw(image, size: source.size, layout: layout, into: $0.baseAddress!) }
            if poster == nil { poster = StickerRenderer.render(image, size: source.size, layout: layout) }
            unpremultiply(&pixels)
            frames.append(pixels)
            progress(0.4 * Double(frames.count) / Double(count))
        }
        guard let poster else { throw StickerError("Non riesco a leggere i fotogrammi.") }

        let endMs = Int((length * 1000).rounded(.down))
        // Sizes fall along `attempts`: try the best first (short clips fit there), then binary-search the rest.
        var steps = 0.0
        func attempt(_ i: Int) throws -> Data? {
            let a = attempts[i]
            let picked = Swift.stride(from: 0, to: frames.count, by: a.stride).map { frames[$0] }
            guard picked.count >= 2 else { return nil }
            let data = try encode(picked, frameMs: interval * 1000 * Double(a.stride), endMs: endMs, quality: a.quality) { f in
                progress(0.4 + 0.6 * min(0.99, (steps + f) / 4))
            }
            steps += 1
            return data
        }
        let first = try attempt(0)
        // Nothing moves in this piece: libwebp merged every frame into one, so it follows the static rules.
        if let first, !isAnimated(first) { return StickerOutput(webp: try encodeStill(frames[0]), poster: poster) }
        if let first, first.count <= Limits.animatedBytes { return StickerOutput(webp: first, poster: poster) }
        var lo = 1, hi = attempts.count - 1
        var best: Data?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if let data = try attempt(mid), data.count <= Limits.animatedBytes { best = data; hi = mid - 1 } else { lo = mid + 1 }
        }
        if let best { return StickerOutput(webp: best, poster: poster) }
        throw StickerError("Lo sticker supera 500 KB anche alla qualità minima. Accorcia il tratto o ingrandisci meno.")
    }

    static func encode(_ frames: [Data], frameMs: Double, endMs: Int, quality: Float,
                       progress: (Double) -> Void = { _ in }) throws -> Data {
        let failure = StickerError("Codifica WebP non riuscita.")
        var options = WebPAnimEncoderOptions()
        guard WebPAnimEncoderOptionsInit(&options) != 0 else { throw failure }
        options.anim_params.loop_count = 0
        guard let encoder = WebPAnimEncoderNew(Int32(side), Int32(side), &options) else { throw failure }
        defer { WebPAnimEncoderDelete(encoder) }
        var config = WebPConfig()
        guard WebPConfigInit(&config) != 0 else { throw failure }
        config.quality = quality
        config.method = 2

        for (i, frame) in frames.enumerated() {
            var picture = WebPPicture()
            guard WebPPictureInit(&picture) != 0 else { throw failure }
            picture.width = Int32(side)
            picture.height = Int32(side)
            picture.use_argb = 1
            defer { WebPPictureFree(&picture) }
            let imported = frame.withUnsafeBytes {
                WebPPictureImportRGBA(&picture, $0.bindMemory(to: UInt8.self).baseAddress, Int32(side * 4))
            }
            let timestamp = Int32((Double(i) * frameMs).rounded())
            guard imported != 0, WebPAnimEncoderAdd(encoder, &picture, timestamp, &config) != 0 else { throw failure }
            progress(Double(i + 1) / Double(frames.count))
        }
        // WhatsApp caps the whole animation at 10 s; the closing timestamp sets the last frame's duration.
        let end = min(Int((Double(frames.count) * frameMs).rounded()), endMs)
        guard WebPAnimEncoderAdd(encoder, nil, Int32(end), nil) != 0 else { throw failure }
        var webp = WebPData()
        WebPDataInit(&webp)
        defer { WebPDataClear(&webp) }
        guard WebPAnimEncoderAssemble(encoder, &webp) != 0, let bytes = webp.bytes else { throw failure }
        return Data(bytes: bytes, count: webp.size)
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
