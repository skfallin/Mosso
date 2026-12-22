import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// A video or an animated image (GIF, WebP, APNG, HEICS) that a sticker is cut from.
public final class SourceMedia: @unchecked Sendable {
    public let url: URL
    /// Display size, rotation already applied.
    public let size: CGSize
    public let duration: Double
    public let hasAudio: Bool
    public let asset: AVURLAsset?
    /// Animated images only: decoded frames and the time each one starts.
    public let frames: [CGImage]
    let starts: [Double]

    public var isVideo: Bool { asset != nil }

    init(url: URL, size: CGSize, duration: Double, hasAudio: Bool, asset: AVURLAsset?, frames: [CGImage] = [], starts: [Double] = []) {
        self.url = url; self.size = size; self.duration = duration; self.hasAudio = hasAudio
        self.asset = asset; self.frames = frames; self.starts = starts
    }

    public static func load(_ url: URL) async throws -> SourceMedia {
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
            return try loadImage(url)
        }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw StickerError("Questo file non contiene un video.")
        }
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        let rect = CGRect(origin: .zero, size: natural).applying(transform)
        let duration = try await asset.load(.duration).seconds
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        guard duration > 0, rect.width > 0, rect.height > 0 else { throw StickerError("Il video sembra vuoto.") }
        return SourceMedia(url: url, size: CGSize(width: abs(rect.width), height: abs(rect.height)),
                           duration: duration, hasAudio: hasAudio, asset: asset)
    }

    static func loadImage(_ url: URL) throws -> SourceMedia {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw StickerError("Immagine non leggibile.") }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { throw StickerError("Questa immagine non è animata. Scegli un video o una GIF.") }
        var frames: [CGImage] = []
        var starts: [Double] = []
        var time = 0.0
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 1024,
                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        for i in 0..<count {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, i, options) else { continue }
            frames.append(image)
            starts.append(time)
            time += delay(source, i)
        }
        guard let first = frames.first, frames.count > 1 else { throw StickerError("Immagine non leggibile.") }
        return SourceMedia(url: url, size: CGSize(width: first.width, height: first.height),
                           duration: time, hasAudio: false, asset: nil, frames: frames, starts: starts)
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

    /// Calls `body` with the frame at each time, in order, at most `maxPixel` on the long side.
    /// Streams so a long clip never holds every decoded frame in memory.
    public func forEachImage(at times: [Double], maxPixel: CGFloat = 1024, _ body: (CGImage) throws -> Void) async throws {
        guard let asset else {
            for t in times { if let image = frame(at: t) { try body(image) } }
            return
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        let cmTimes = times.map { CMTime(seconds: $0, preferredTimescale: 600) }
        let order = Dictionary(cmTimes.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var pending: [Int: CGImage?] = [:]
        var next = 0
        var last: CGImage?
        for await result in generator.images(for: cmTimes) {
            guard let index = order[result.requestedTime] else { continue }
            pending[index] = .some(try? result.image)
            while let ready = pending.removeValue(forKey: next) {
                // A frame that fails to decode repeats the previous one.
                guard let image = ready ?? last else { throw StickerError("Non riesco a leggere i fotogrammi del video.") }
                try body(image)
                last = image
                next += 1
            }
        }
        guard next == times.count else { throw StickerError("Non riesco a leggere i fotogrammi del video.") }
    }
}
