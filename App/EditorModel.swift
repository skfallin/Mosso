import AVFoundation
import Observation
import StickerKit

enum AudioChoice: String, Codable, CaseIterable, Identifiable {
    case none, video, file
    var id: Self { self }
    var title: String {
        switch self {
        case .none: "Nessuno"
        case .video: "Dal video"
        case .file: "Da file"
        }
    }
}

/// Plays the exact Opus file that WhatsApp will receive, or loose samples while a finger looks for the right moment.
@MainActor @Observable
final class SoundPlayer {
    private(set) var isPlaying = false
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let node = AVAudioPlayerNode()
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!

    init() {
        engine.attach(node)
        // Headphones unplugged or a phone call: the engine has already stopped by itself.
        for name in [Notification.Name.AVAudioEngineConfigurationChange, AVAudioSession.interruptionNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            })
        }
    }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    var time: Double {
        guard isPlaying, let now = node.lastRenderTime, let own = node.playerTime(forNodeTime: now) else { return 0 }
        return max(0, Double(own.sampleTime) / own.sampleRate)
    }

    func play(_ url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat == Self.format,
              let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(file.length))
        else { throw StickerError("Non riesco a riprodurre il suono.") }
        try file.read(into: buffer)
        try play(buffer)
    }

    /// 48 kHz mono.
    func play(_ samples: [Float]) throws {
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return stop() }
        buffer.floatChannelData![0].update(from: samples, count: samples.count)
        buffer.frameLength = AVAudioFrameCount(samples.count)
        try play(buffer)
    }

    private func play(_ buffer: AVAudioPCMBuffer) throws {
        turn += 1
        node.stop()
        if !engine.isRunning {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            engine.connect(node, to: engine.mainMixerNode, format: Self.format)
            do { try engine.start() } catch { isPlaying = false; throw error }
        }
        let mine = turn
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in if let self, self.turn == mine { self.stop() } }
        }
        node.play()
        isPlaying = true
    }

    func stop() {
        turn += 1
        guard isPlaying else { return }
        node.stop()
        engine.pause()
        isPlaying = false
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
    var audio: AudioChoice = .none { didSet { soundBytes = nil; stopSound() } }
    var audioFile: URL?
    private var audioFileDuration = 0.0
    private var filePick = ClipRange(start: 0, length: 0)
    /// nil: the sound comes from the same piece as the animation.
    private(set) var videoPick: ClipRange?
    var emojis = ""
    var accessibilityText = ""
    var soundBytes: Int?

    static let limits = 0.3...Limits.maxDuration

    /// The sticker being changed was saved before its original was kept: the finished one is all there is.
    let lacksOriginal: Bool

    init(_ opened: EditorSource) {
        let source = opened.media
        self.source = source
        lacksOriginal = opened.sticker != nil && opened.edit == nil
        layout = lacksOriginal ? StickerLayout() : .fill(for: source.size)
        trim = ClipRange(start: 0, length: min(source.duration, lacksOriginal ? Limits.maxDuration : 6))
        audioFile = opened.audioFile
        audioFileDuration = opened.audioDuration
        filePick = ClipRange(start: 0, length: min(opened.audioDuration, Limits.maxDuration))
        player = source.asset.map { AVPlayer(playerItem: AVPlayerItem(asset: $0)) }
        // Fine enough that ten seconds of film show six different frames.
        let count = source.isStill ? 0 : min(600, max(1, Int((source.duration / min(source.duration, Limits.maxDuration) * 6).rounded(.up))))
        thumbnailStep = source.duration / Double(max(count, 1))
        if let edit = opened.edit {
            layout = edit.layout
            trim = edit.trim
            audio = edit.audio
            filePick = edit.filePick ?? filePick
            videoPick = edit.videoPick
        } else if opened.audioFile != nil {
            audio = .file
        }
        emojis = opened.sticker?.emojis.joined() ?? ""
        accessibilityText = opened.sticker?.accessibilityText ?? ""
        player?.isMuted = true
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
        stopSound()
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
        stopSound()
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

    // MARK: Smoothness

    /// nil until the first measure is ready.
    private(set) var smoothness: Smoothness?

    struct SmoothnessKey: Equatable { let trim: ClipRange, layout: StickerLayout, isScrubbing: Bool }
    var smoothnessKey: SmoothnessKey { SmoothnessKey(trim: trim, layout: layout, isScrubbing: scrubTime != nil) }

    /// During a drag the last measure still answers for the new length.
    func measureSmoothness() async {
        guard scrubTime == nil, !source.isStill else { return }
        do {
            try await Task.sleep(for: .seconds(0.3))
            let measured = try await WebPAnimator.smoothness(source: source, layout: layout, start: trim.start, duration: trim.length)
            try Task.checkCancellation()
            smoothness = measured
        } catch {}  // cancelled by a newer choice; a file that can't be read says so in the preview
    }

    /// Same start, unless the media ends first.
    func setLength(_ length: Double) {
        stopSound()
        trim = ClipRange(start: trim.start, length: length).moved(to: trim.start, duration: source.duration)
        playLoop()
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
    /// A sound never outlasts its animation.
    var longestSound: Double { source.isStill ? Limits.maxDuration : trim.length }
    var audioPick: ClipRange {
        get { (audio == .file ? filePick : videoPick ?? trim).capped(to: longestSound, duration: audioDuration) }
        set {
            var kept = newValue
            // Only moved: keep the length asked for, so the sound grows back when the animation does.
            if abs(newValue.length - audioPick.length) < 0.001 {
                kept.length = max(kept.length, audio == .file ? filePick.length : videoPick?.length ?? 0)
            }
            if audio == .file { filePick = kept } else { videoPick = kept }
            soundBytes = nil
        }
    }
    var waveform: Waveform? { audioURL.flatMap { waveforms[$0] } }
    var soundPlayhead: Double? { sound.isPlaying ? soundStart + sound.time : nil }
    @ObservationIgnored private var soundStart = 0.0
    @ObservationIgnored private var scrubJob: Task<Void, Never>?
    @ObservationIgnored private var toHear: ClipRange?

    func stopSound() {
        scrubJob?.cancel()
        scrubJob = nil
        sound.stop()
    }

    /// Changes the piece while a finger moves it, and plays it from under the finger: its start, or its last second when the end moves.
    func scrubSound(_ range: ClipRange, at time: Double) {
        audioPick = range
        let start = time > range.start ? max(range.start, range.end - 1) : range.start
        toHear = ClipRange(start: start, length: range.end - start)
        guard scrubJob == nil, let url = audioURL else { return }
        sound.stop()
        scrubJob = Task { [weak self] in
            var heard: ClipRange?
            while !Task.isCancelled {
                guard let self else { return }
                if let piece = toHear, piece != heard {
                    heard = piece
                    let samples = try? await Self.samples(from: url, piece)
                    guard !Task.isCancelled else { return }
                    soundStart = piece.start
                    try? sound.play(samples ?? [])  // the error shows when the finger lifts
                    // Long enough to recognise a syllable before jumping to the next place.
                    try? await Task.sleep(for: .seconds(0.09))
                } else {
                    try? await Task.sleep(for: .seconds(0.015))
                }
            }
        }
    }

    @concurrent private static func samples(from url: URL, _ piece: ClipRange) async throws -> [Float] {
        StickerAudio.process(try await StickerAudio.samples(from: url, start: piece.start, duration: piece.length))
    }

    func matchSoundToTrim() {
        videoPick = nil
        soundBytes = nil
    }

    func chooseAudioFile(_ url: URL) async throws {
        let duration = try await StickerAudio.duration(of: url)
        audioFile = url
        audioFileDuration = duration
        filePick = ClipRange(start: 0, length: min(duration, source.isStill ? 5 : Limits.maxDuration))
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
        guard pick == audioPick, url == audioURL, scrubTime == nil, scrubJob == nil, !isPaused else { return }
        soundBytes = data.count
        let file = URL.temporaryDirectory.appendingPathComponent("ascolto.opus")
        try data.write(to: file)
        soundStart = pick.start
        try sound.play(file)
        playLoop()
    }

    // MARK: Result

    var edit: StickerEdit {
        StickerEdit(layout: layout, trim: trim, audio: audio, filePick: audio == .file ? filePick : nil, videoPick: videoPick,
                    source: source.url.lastPathComponent, audioFile: audio == .file ? audioFile?.lastPathComponent : nil)
    }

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
