import AVFoundation
import Observation
import StickerKit

enum AudioChoice: String, CaseIterable, Identifiable {
    case none = "Nessuno", video = "Dal video", file = "Da file"
    var id: Self { self }
}

@Observable
final class EditorModel {
    let source: SourceMedia
    var layout: StickerLayout
    // The size shown for «Dal video» depends on the trim too.
    var start = 0.0 { didSet { soundBytes = nil } }
    var length: Double { didSet { soundBytes = nil } }
    var audio: AudioChoice = .none { didSet { soundBytes = nil } }
    var audioFile: URL?
    var audioFileDuration = 0.0
    var audioStart = 0.0 { didSet { soundBytes = nil } }
    var audioLength = 3.0 { didSet { soundBytes = nil } }
    var emojis = ""
    var accessibilityText = ""
    var thumbnails: [CGImage] = []
    var soundBytes: Int?
    var isListening = false

    let player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var listener: AVAudioPlayer?

    static let minLength = 0.3
    var maxLength: Double { min(Limits.maxDuration, source.duration) }

    init(source: SourceMedia) {
        self.source = source
        layout = .fill(for: source.size)
        length = min(source.duration, 6)
        player = source.isVideo ? AVQueuePlayer() : nil
        player?.isMuted = true
        restartLoop()
        Task { await loadThumbnails() }
    }

    func restartLoop() {
        guard let player, let asset = source.asset else { return }
        pendingTime = nil
        settle?.cancel()
        looper?.disableLooping()
        player.removeAllItems()
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: asset),
                                timeRange: CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                                       duration: CMTime(seconds: length, preferredTimescale: 600)))
        player.play()
    }

    /// Follows the finger in real time: fast keyframe seeks while it moves, then the exact frame (and playback, if asked) once it rests.
    func preview(from time: Double, play: Bool = true) {
        guard let player, let asset = source.asset else { return }
        if looper != nil {
            looper?.disableLooping()
            looper = nil
            player.removeAllItems()
            player.insert(AVPlayerItem(asset: asset), after: nil)
        }
        player.pause()
        pendingTime = time
        if !seeking { chase() }
        settle?.cancel()
        let work = DispatchWorkItem { [weak player] in
            player?.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { done in
                if done && play { DispatchQueue.main.async { player?.play() } }
            }
        }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    // A new seek cancels the one in flight, so during a drag only the latest time is sought, once the previous seek lands.
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var pendingTime: Double?
    @ObservationIgnored private var settle: DispatchWorkItem?

    private func chase() {
        guard let player, let time = pendingTime else { seeking = false; return }
        pendingTime = nil
        seeking = true
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity) { [weak self] _ in
            DispatchQueue.main.async { self?.chase() }
        }
    }

    func stop() {
        player?.pause()
        listener?.stop()
        isListening = false
    }

    private func loadThumbnails() async {
        let count = 8
        let times = (0..<count).map { source.duration * (Double($0) + 0.5) / Double(count) }
        var images: [CGImage] = []
        try? await source.forEachImage(at: times, maxPixel: 160) { images.append($0) }
        await MainActor.run { thumbnails = images }
    }

    func chooseAudioFile(_ url: URL) async throws {
        let duration = try await StickerAudio.duration(of: url)
        await MainActor.run {
            audioFile = url
            audioFileDuration = duration
            audioStart = 0
            audioLength = min(duration, Limits.maxDuration, max(length, 1))
        }
    }

    func makeSound() async throws -> Data? {
        switch audio {
        case .none:
            return nil
        case .video:
            return try await StickerAudio.makeSound(from: source.url, start: start, duration: length)
        case .file:
            guard let audioFile else { throw StickerError("Scegli un file audio o imposta l'audio su «Nessuno».") }
            return try await StickerAudio.makeSound(from: audioFile, start: audioStart, duration: audioLength)
        }
    }

    /// Plays the exact Opus file that will be sent.
    @MainActor
    func toggleListening() async throws {
        if isListening { listener?.stop(); isListening = false; return }
        guard let data = try await makeSound() else { return }
        soundBytes = data.count
        let url = URL.temporaryDirectory.appendingPathComponent("anteprima.opus")
        try data.write(to: url)
        try AVAudioSession.sharedInstance().setCategory(.playback)
        listener = try AVAudioPlayer(contentsOf: url)
        listener?.play()
        isListening = true
        let duration = listener?.duration ?? 0
        try? await Task.sleep(for: .seconds(duration))
        if listener?.isPlaying == false { isListening = false }
    }
}
