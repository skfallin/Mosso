import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// A video, an animated image (GIF, WebP, APNG, HEICS) or a still image that a sticker is cut from.
public final class SourceMedia: @unchecked Sendable {
    public let url: URL
    /// Display size, rotation already applied.
    public let size: CGSize
    public let duration: Double
    public let hasAudio: Bool
    public let asset: AVURLAsset?
    /// Images only: decoded frames and the time each one starts.
    public let frames: [CGImage]
    let starts: [Double]
    /// Videos only: the track's frames per second, 0 when unknown.
    let frameRate: Double

    /// Frames per second a sticker can use: the video's own, halved (or more) above 30. Slow sources and animated
    /// images are read at 30, because repeated frames cost nothing.
    var stickerRate: Double {
        guard frameRate >= 10 else { return 30 }
        return frameRate / (frameRate / 31).rounded(.up)
    }

    public var isVideo: Bool { asset != nil }
    /// A photo: no timeline, the sticker doesn't move.
    public var isStill: Bool { asset == nil && frames.count == 1 }

    init(url: URL, size: CGSize, duration: Double, hasAudio: Bool, asset: AVURLAsset?, frames: [CGImage] = [], starts: [Double] = [],
         frameRate: Double = 0) {
        self.url = url; self.size = size; self.duration = duration; self.hasAudio = hasAudio
        self.asset = asset; self.frames = frames; self.starts = starts; self.frameRate = frameRate
    }

    public static func load(_ url: URL) async throws -> SourceMedia {
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
            return try loadImage(url)
        }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw StickerError("Questo file non contiene un video.")
        }
        let (natural, transform, frameRate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let rect = CGRect(origin: .zero, size: natural).applying(transform)
        let duration = try await asset.load(.duration).seconds
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        guard duration > 0, rect.width > 0, rect.height > 0 else { throw StickerError("Il video sembra vuoto.") }
        return SourceMedia(url: url, size: CGSize(width: abs(rect.width), height: abs(rect.height)),
                           duration: duration, hasAudio: hasAudio, asset: asset, frameRate: Double(frameRate))
    }

    static func loadImage(_ url: URL) throws -> SourceMedia {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw StickerError("Immagine non leggibile.") }
        let count = CGImageSourceGetCount(source)
        let type = CGImageSourceGetType(source) as String?
        // Other formats can hold several images too (a TIFF's pages, a HEIC burst), but not an animation.
        let isAnimated = count > 1 && [UTType.gif.identifier, UTType.webP.identifier, UTType.png.identifier, "public.heics"].contains(type)
        var frames: [CGImage] = []
        var starts: [Double] = []
        var time = 0.0
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: isAnimated ? 1024 : 2048,
                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        for i in isAnimated ? Array(0..<count) : [CGImageSourceGetPrimaryImageIndex(source)] {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, i, options) else { continue }
            frames.append(image)
            starts.append(time)
            time += delay(source, i)
        }
        guard let first = frames.first else { throw StickerError("Immagine non leggibile.") }
        return SourceMedia(url: url, size: CGSize(width: first.width, height: first.height),
                           duration: frames.count > 1 ? time : 0, hasAudio: false, asset: nil, frames: frames, starts: starts)
    }

    /// How long an animated image lasts, read without decoding it. 0 for a still one.
    public static func imageDuration(of url: URL) -> Double {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return 0 }
        let count = CGImageSourceGetCount(source)
        return count > 1 ? (0..<count).reduce(0) { $0 + delay(source, $1) } : 0
    }

    static func delay(_ source: CGImageSource, _ index: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let keys: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
        ]
        for (dict, unclamped, clamped) in keys {
            guard let d = props[dict] as? [CFString: Any] else { continue }
            let value = (d[unclamped] as? Double) ?? (d[clamped] as? Double) ?? 0
            return value < 0.02 ? 0.1 : value  // browsers treat tiny delays as 100 ms
        }
        return 0.1
    }

    /// Animated images: the frame visible at `time`.
    public func frame(at time: Double) -> CGImage? {
        guard !frames.isEmpty else { return nil }
        let index = starts.lastIndex { $0 <= time } ?? 0
        return frames[index]
    }

    private func generator(_ asset: AVAsset, maxPixel: CGFloat, tolerance: Double) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: tolerance, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: tolerance, preferredTimescale: 600)
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        return generator
    }

    /// Small frames for a timeline, each one as soon as it is ready. A frame that can't be read is skipped.
    public func thumbnails(at times: [Double], tolerance: Double, maxPixel: CGFloat, _ body: (Int, CGImage) async -> Void) async {
        guard let asset else {
            for (i, t) in times.enumerated() { if let image = frame(at: t) { await body(i, image) } }
            return
        }
        let cmTimes = times.map { CMTime(seconds: $0, preferredTimescale: 600) }
        let order = Dictionary(cmTimes.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        for await result in generator(asset, maxPixel: maxPixel, tolerance: tolerance).images(for: cmTimes) {
            if let index = order[result.requestedTime], let image = try? result.image { await body(index, image) }
        }
    }

    /// Calls `body` with the frame at each time, in order, at most `maxPixel` on the long side.
    /// Streams so a long clip never holds every decoded frame in memory.
    public func forEachImage(at times: [Double], maxPixel: CGFloat = 1024, _ body: (CGImage) throws -> Void) async throws {
        guard let asset else {
            for t in times { if let image = frame(at: t) { try body(image) } }
            return
        }
        let cmTimes = times.map { CMTime(seconds: $0, preferredTimescale: 600) }
        let order = Dictionary(cmTimes.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var pending: [Int: CGImage?] = [:]
        var next = 0
        var missing = 0
        var last: CGImage?
        for await result in generator(asset, maxPixel: maxPixel, tolerance: 0).images(for: cmTimes) {
            guard let index = order[result.requestedTime] else { continue }
            pending[index] = .some(try? result.image)
            while let ready = pending.removeValue(forKey: next) {
                next += 1
                // A frame that fails to decode repeats the previous one. Before the first one, as in videos that start
                // a moment after zero, it waits and takes the next.
                guard let image = ready ?? last else { missing += 1; continue }
                for _ in 0...missing { try body(image) }
                missing = 0
                last = image
            }
        }
        guard next == times.count, missing == 0 else { throw StickerError("Non riesco a leggere i fotogrammi del video.") }
    }
}
