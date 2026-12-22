import AVFoundation

/// Turns any audio or video file into a WhatsApp sticker sound: 48 kHz mono Ogg Opus, ≤ 10 s.
public enum StickerAudio {
    public static func duration(of url: URL) async throws -> Double {
        if let file = try? AVAudioFile(forReading: url) {
            return Double(file.length) / file.processingFormat.sampleRate
        }
        let asset = AVURLAsset(url: url)
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw noAudio }
        return try await asset.load(.duration).seconds
    }

    /// Ready-to-send sound data for the given range of `url`.
    public static func makeSound(from url: URL, start: Double, duration: Double) async throws -> Data {
        let raw = try await samples(from: url, start: start, duration: min(duration, Limits.maxSoundDuration))
        guard raw.count > Int(OggOpus.sampleRate / 10) else { throw StickerError("Il tratto audio scelto è troppo corto.") }
        let data = try OggOpus.encode(process(raw))
        guard data.count <= Limits.soundBytes else { throw StickerError("Il suono supera 256 KB.") }
        return data
    }

    static let noAudio = StickerError("Questo file non contiene audio.")

    /// 48 kHz mono float samples.
    public static func samples(from url: URL, start: Double, duration: Double) async throws -> [Float] {
        let wanted = Int(duration * OggOpus.sampleRate)
        if let file = try? AVAudioFile(forReading: url) {
            return Array(try readFile(file, start: start, duration: duration).prefix(wanted))
        }
        return Array(try await readAsset(url, start: start, duration: duration).prefix(wanted))
    }

    /// Loudness over the whole file for a waveform, `perSecond` values a second, handed over ten seconds at a time.
    public static func peaks(from url: URL, duration: Double, perSecond: Double, _ body: ([Float]) async -> Void) async throws {
        let bin = max(1, Int(OggOpus.sampleRate / perSecond))
        let binsPerChunk = max(1, Int(10 * perSecond))
        var left = Int((duration * OggOpus.sampleRate / Double(bin)).rounded(.up))
        var start = 0.0
        while left > 0 {
            try Task.checkCancellation()
            let seconds = Double(bin * binsPerChunk) / OggOpus.sampleRate
            let chunk = try await samples(from: url, start: start, duration: seconds)
            // Missing samples (an audio track shorter than its video) count as silence.
            await body((0..<min(left, binsPerChunk)).map { i in
                chunk.dropFirst(i * bin).prefix(bin).reduce(0) { max($0, abs($1)) }
            })
            left -= binsPerChunk
            start += seconds
        }
    }

    static func readFile(_ file: AVAudioFile, start: Double, duration: Double) throws -> [Float] {
        let format = file.processingFormat
        let first = AVAudioFramePosition(max(0, start) * format.sampleRate)
        guard first < file.length else { return [] }
        file.framePosition = first
        let count = AVAudioFrameCount(min(Double(file.length - first), duration * format.sampleRate))
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return [] }
        try file.read(into: buffer, frameCount: count)
        return try resample(buffer)
    }

    static func resample(_ buffer: AVAudioPCMBuffer) throws -> [Float] {
        let target = AVAudioFormat(standardFormatWithSampleRate: OggOpus.sampleRate, channels: 1)!
        guard let converter = AVAudioConverter(from: buffer.format, to: target) else { throw StickerError("Formato audio non supportato.") }
        converter.downmix = true
        var result: [Float] = []
        var fed = false
        while true {
            let chunk = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 8192)!
            var error: NSError?
            let status = converter.convert(to: chunk, error: &error) { _, inputStatus in
                if fed { inputStatus.pointee = .endOfStream; return nil }
                fed = true
                inputStatus.pointee = .haveData
                return buffer
            }
            if status == .error { throw error ?? StickerError("Conversione audio non riuscita.") }
            result += UnsafeBufferPointer(start: chunk.floatChannelData![0], count: Int(chunk.frameLength))
            if status == .endOfStream || chunk.frameLength == 0 { return result }
        }
    }

    static func readAsset(_ url: URL, start: Double, duration: Double) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw noAudio }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: OggOpus.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, start), preferredTimescale: 48000),
                                       duration: CMTime(seconds: duration, preferredTimescale: 48000))
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? noAudio }
        var result: [Float] = []
        while let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            var chunk = [Float](repeating: 0, count: count)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: &chunk)
            result += chunk
        }
        if reader.status == .failed { throw reader.error ?? noAudio }
        return result
    }

    /// 10 ms fades against clicks, then loudness normalisation without clipping.
    public static func process(_ input: [Float]) -> [Float] {
        var s = input
        let fade = min(480, s.count / 2)
        for i in 0..<fade {
            let g = Float(i) / Float(fade)
            s[i] *= g
            s[s.count - 1 - i] *= g
        }
        let peak = s.reduce(0) { max($0, abs($1)) }
        let rms = (s.reduce(0) { $0 + $1 * $1 } / Float(max(s.count, 1))).squareRoot()
        guard rms > 1e-4 else { return s }
        let gain = min(0.12 / rms, 0.95 / peak)
        return s.map { $0 * gain }
    }
}
