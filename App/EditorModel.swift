import AVFoundation
import Observation
import StickerKit

enum AudioChoice: String, CaseIterable, Identifiable {
    case none = "Nessuno", video = "Dal video", file = "Da file"
    var id: Self { self }
}

/// Plays the exact Opus file that WhatsApp will receive.
@MainActor @Observable
final class SoundPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var isPlaying = false
    @ObservationIgnored private var player: AVAudioPlayer?
    var time: Double { player?.currentTime ?? 0 }

    func play(_ url: URL) throws {
        stop()
        try AVAudioSession.sharedInstance().setCategory(.playback)
        let player = try AVAudioPlayer(contentsOf: Self.decoded(url))
        player.delegate = self
        guard player.play() else { throw StickerError("Non riesco a riprodurre il suono.") }
        self.player = player
        isPlaying = true
    }

    /// AVAudioPlayer opens Ogg Opus but refuses to start it, so it gets the decoded samples.
    private static func decoded(_ url: URL) throws -> URL {
        let opus = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: opus.processingFormat, frameCapacity: AVAudioFrameCount(opus.length))
        else { throw StickerError("Non riesco a riprodurre il suono.") }
        try opus.read(into: buffer)
        let copy = URL.temporaryDirectory.appendingPathComponent("ascolto.caf")
        try AVAudioFile(forWriting: copy, settings: opus.processingFormat.settings).write(from: buffer)
        return copy
    }

    func stop() {
        player?.stop()
        player = nil
        isPlaying = false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(finished)
        Task { @MainActor in if let player, ObjectIdentifier(player) == id { stop() } }
    }
}

/// Loudness of a sound over time, filled in while the file is read.
struct Waveform {
    let perSecond: Double
    var peaks: [Float] = []
    var loudest: Float = 0.05
}

@MainActor @Observable
final class EditorModel {
    let source: SourceMedia
    var layout: StickerLayout
    var trim: ClipRange { didSet { soundBytes = nil } }
    var audio: AudioChoice = .none { didSet { soundBytes = nil; sound.stop() } }
    var audioFile: URL?
    private var audioFileDuration = 0.0
    private var filePick = ClipRange(start: 0, length: 0)
    /// nil: the sound comes from the same piece as the animation.
    private(set) var videoPick: ClipRange?
    var emojis = ""
    var accessibilityText = ""
    var soundBytes: Int?

    static let limits = 0.3...Limits.maxDuration

    init(source: SourceMedia) {
        self.source = source
        layout = .fill(for: source.size)
        trim = ClipRange(start: 0, length: min(source.duration, 6))
        player = source.asset.map { AVPlayer(playerItem: AVPlayerItem(asset: $0)) }
        player?.isMuted = true
        // Fine enough that ten seconds of film show six different frames.
        let count = source.isStill ? 0 : min(600, max(1, Int((source.duration / min(source.duration, Limits.maxDuration) * 6).rounded(.up))))
        thumbnailStep = source.duration / Double(max(count, 1))
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, let item, item === self.player?.currentItem, self.scrubTime == nil else { return }
                self.seekToStartAndPlay()
            }
        }
        jobs.append(Task { [weak self] in await self?.loadThumbnails(count: count) })
        if source.isVideo { jobs.append(Task { [weak self] in await self?.loadProxy() }) }
        playLoop()
    }

    // MARK: Playback

    let player: AVPlayer?
    /// Set while a finger is choosing a frame.
    private(set) var scrubTime: Double?
    private var loopStart = Date.now
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var pendingTime: Double?
    @ObservationIgnored private var proxy: URL?
    @ObservationIgnored private var proxyInUse = false
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var jobs: [Task<Void, Never>] = []

    /// Plays the chosen piece again and again.
    func playLoop() {
        scrubTime = nil
        pendingTime = nil
        loopStart = .now
        guard let player else { return }
        if let proxy, !proxyInUse {
            proxyInUse = true
            player.replaceCurrentItem(with: AVPlayerItem(url: proxy))
        }
        player.currentItem?.forwardPlaybackEndTime = Self.time(trim.end)
        seekToStartAndPlay()
    }

    private func seekToStartAndPlay() {
        player?.seek(to: Self.time(trim.start), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
            Task { @MainActor in if done, let self, self.scrubTime == nil, !self.isPaused { self.player?.play() } }
        }
    }

    /// Shows the exact frame at `time`, for as long as the finger rests there.
    func scrub(to time: Double) {
        sound.stop()
        // The end of a piece is where the next frame starts: show the last one that is in it.
        let time = min(max(time, 0), max(0, source.duration - 1 / 30))
        scrubTime = time
        guard let player else { return }
        player.pause()
        player.currentItem?.forwardPlaybackEndTime = .invalid
        pendingTime = time
        if !seeking { chase() }
    }

    // A new seek cancels the one in flight, so only the latest time is sought, once the previous seek lands.
    private func chase() {
        guard let player, let time = pendingTime else { seeking = false; return }
        pendingTime = nil
        seeking = true
        player.seek(to: Self.time(time), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.chase() }
        }
    }

    /// Where the animation is now, for the timeline's playhead.
    var playhead: Double? {
        guard scrubTime == nil, !isPaused else { return nil }
        return player.map { $0.currentTime().seconds } ?? imageTime(at: .now)
    }

    /// Animated images: the moment to show at `date`.
    func imageTime(at date: Date) -> Double {
        scrubTime ?? trim.start + max(0, date.timeIntervalSince(loopStart)).truncatingRemainder(dividingBy: max(trim.length, 0.01))
    }

    @ObservationIgnored private var isPaused = false

    func pause() {
        isPaused = true
        player?.pause()
        sound.stop()
    }

    func resume() {
        isPaused = false
        playLoop()
    }

    func close() {
        pause()
        jobs.forEach { $0.cancel() }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player?.replaceCurrentItem(with: nil)
        if let proxy { try? FileManager.default.removeItem(at: proxy) }
    }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

    private func loadProxy() async {
        guard let url = await source.makeScrubProxy() else { return }
        guard !Task.isCancelled else { try? FileManager.default.removeItem(at: url); return }
        proxy = url
        // During a drag or behind the preview the swap waits for the next playLoop().
        if scrubTime == nil, !isPaused { playLoop() }
    }

    // MARK: Film

    private(set) var thumbnails: [Int: CGImage] = [:]
    let thumbnailStep: Double

    /// The frame for `time`, or the closest one read so far.
    func thumbnail(at time: Double) -> CGImage? {
        let index = Int(time / max(thumbnailStep, 0.001))
        if let image = thumbnails[index] { return image }
        return thumbnails.min { abs($0.key - index) < abs($1.key - index) }?.value
    }

    private func loadThumbnails(count: Int) async {
        // A few frames across the whole video first, so no part of the film is ever empty; then all the others.
        let stride = max(1, count / 12)
        let coarse = Array(Swift.stride(from: 0, to: count, by: stride))
        let rest = (0..<count).filter { !$0.isMultiple(of: stride) }
        for indices in [coarse, rest] where !indices.isEmpty {
            await source.thumbnails(at: indices.map { (Double($0) + 0.5) * thumbnailStep }, tolerance: thumbnailStep / 2, maxPixel: 240) { i, image in
                await MainActor.run { self.thumbnails[indices[i]] = image }
            }
        }
    }

    // MARK: Sound

    let sound = SoundPlayer()
    private var waveforms: [URL: Waveform] = [:]

    var audioURL: URL? {
        switch audio {
        case .none: nil
        case .video: source.url
        case .file: audioFile
        }
    }
    var audioDuration: Double { audio == .file ? audioFileDuration : source.duration }
    var audioPick: ClipRange {
        get { audio == .file ? filePick : videoPick ?? trim }
        set {
            if audio == .file { filePick = newValue } else { videoPick = newValue }
            soundBytes = nil
        }
    }
    var waveform: Waveform? { audioURL.flatMap { waveforms[$0] } }
    var soundPlayhead: Double? { sound.isPlaying ? audioPick.start + sound.time : nil }

    func matchSoundToTrim() {
        videoPick = nil
        soundBytes = nil
    }

    func chooseAudioFile(_ url: URL) async throws {
        let duration = try await StickerAudio.duration(of: url)
        audioFile = url
        audioFileDuration = duration
        filePick = ClipRange(start: 0, length: min(duration, Limits.maxDuration, source.isStill ? 5 : max(trim.length, 1)))
        soundBytes = nil
    }

    func loadWaveform() async {
        guard let url = audioURL, waveforms[url] == nil else { return }
        // About one bar every four points once ten seconds fill the timeline.
        let perSecond = 80 / min(max(audioDuration, 0.5), Limits.maxDuration)
        waveforms[url] = Waveform(perSecond: perSecond)
        do {
            try await StickerAudio.peaks(from: url, duration: audioDuration, perSecond: perSecond) { chunk in
                await MainActor.run {
                    guard var wave = self.waveforms[url] else { return }
                    wave.peaks += chunk
                    wave.loudest = max(wave.loudest, chunk.max() ?? 0)
                    self.waveforms[url] = wave
                }
            }
        } catch {
            waveforms[url] = nil  // cancelled or unreadable: try again next time it is shown
        }
    }

    func makeSound() async throws -> Data? {
        guard audio != .none else { return nil }
        guard let url = audioURL else { throw StickerError("Scegli un file audio o imposta l'audio su «Nessuno».") }
        return try await StickerAudio.makeSound(from: url, start: audioPick.start, duration: audioPick.length)
    }

    /// Plays the chosen sound, with the animation from its start.
    func listen() async throws {
        let pick = audioPick, url = audioURL
        guard let data = try await makeSound() else { return }
        // Something else was chosen while this one was being prepared.
        guard pick == audioPick, url == audioURL, scrubTime == nil, !isPaused else { return }
        soundBytes = data.count
        let file = URL.temporaryDirectory.appendingPathComponent("ascolto.opus")
        try data.write(to: file)
        try sound.play(file)
        playLoop()
    }

    // MARK: Result

    /// The files exactly as they will be saved and sent.
    func render(progress: @escaping @Sendable (Double) -> Void) async throws -> RenderedSticker {
        let output = try await WebPAnimator.makeSticker(source: source, layout: layout, start: trim.start, duration: trim.length, progress: progress)
        let sound = try await makeSound()
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = StickerFiles(webp: folder.appendingPathComponent("sticker.webp"), poster: folder.appendingPathComponent("sticker.png"),
                                 sound: sound == nil ? nil : folder.appendingPathComponent("sticker.opus"))
        try output.webp.write(to: files.webp)
        try PackPayload.png(output.poster)?.write(to: files.poster)
        if let sound, let url = files.sound { try sound.write(to: url) }
        return RenderedSticker(output: output, sound: sound, files: files)
    }
}

struct StickerFiles {
    let webp: URL
    let poster: URL
    let sound: URL?
}

struct RenderedSticker {
    let output: StickerOutput
    let sound: Data?
    let files: StickerFiles
}
