import StickerKit
import SwiftUI
import UniformTypeIdentifiers

struct EditorView: View {
    /// nil: a single sticker, saved into a pack of its own.
    let packID: Pack.ID?
    let onSaved: (Int, Pack.ID) -> Void
    @AppStorage("publisher") private var publisher = ""
    @State private var model: EditorModel
    @State private var tab: Tab
    @State private var progress: Double?
    @State private var rendered: RenderedSticker?
    @State private var errorMessage: String?
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    enum Tab: String, CaseIterable { case trim = "Taglio", audio = "Audio", details = "Dettagli" }

    init(source: SourceMedia, packID: Pack.ID?, onSaved: @escaping (Int, Pack.ID) -> Void) {
        self.packID = packID
        self.onSaved = onSaved
        _model = State(initialValue: EditorModel(source: source))
        _tab = State(initialValue: source.isStill ? .audio : .trim)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                StickerCanvas(model: model)
                    .frame(maxWidth: 440)
                    .padding(.horizontal, 16)
                    .layoutPriority(1)
                LayoutControls(model: model)

                Picker("Sezione", selection: $tab) {
                    ForEach(model.source.isStill ? [.audio, .details] : Tab.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)

                ScrollView {
                    Group {
                        switch tab {
                        case .trim: TrimPanel(model: model)
                        case .audio: AudioPanel(model: model, errorMessage: $errorMessage)
                        case .details: DetailsPanel(model: model)
                        }
                    }
                    .padding(16)
                }
                .scrollDismissesKeyboard(.interactively)
                .frame(minHeight: 170)
            }
            .padding(.top, 8)
            .background(Color(.systemBackground).ignoresSafeArea())
            .navigationTitle("Nuovo sticker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annulla", role: .cancel) { model.close(); dismiss() }
                        .disabled(progress != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Anteprima") { makePreview() }
                        .buttonStyle(.glassProminent)
                        .disabled(progress != nil)
                }
            }
            .navigationDestination(isPresented: Binding(get: { rendered != nil }, set: { if !$0 { rendered = nil; model.resume() } })) {
                if let rendered {
                    StickerPreview(files: rendered.files)
                        .navigationTitle("Anteprima")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Salva") { save(rendered) }.buttonStyle(.glassProminent)
                            }
                        }
                }
            }
            .overlay { if let progress { SavingOverlay(progress: progress, isStill: model.source.isStill) } }
            .alert("Qualcosa non va", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK") {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .interactiveDismissDisabled()
    }

    private func makePreview() {
        model.pause()
        progress = 0
        Task {
            do {
                rendered = try await model.render { p in
                    DispatchQueue.main.async { if progress != nil { progress = p } }
                }
            } catch {
                model.resume()
                errorMessage = error.localizedDescription
            }
            progress = nil
        }
    }

    private func save(_ sticker: RenderedSticker) {
        let id = packID ?? library.addPack(name: "Sticker del " + Date.now.formatted(date: .abbreviated, time: .shortened),
                                           publisher: publisher.trimmingCharacters(in: .whitespaces).isEmpty ? "Mosso" : publisher).id
        do {
            try library.addSticker(sticker.output, sound: sticker.sound, emojis: model.emojis.map(String.init),
                                   accessibilityText: model.accessibilityText.trimmingCharacters(in: .whitespacesAndNewlines),
                                   to: id)
            model.close()
            onSaved(sticker.output.webp.count, id)
            dismiss()
        } catch {
            if packID == nil { library.deletePack(id) }
            errorMessage = error.localizedDescription
        }
    }
}

private struct SavingOverlay: View {
    let progress: Double
    let isStill: Bool

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.25)).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView(value: progress)
                    .frame(width: 180)
                Text("Preparo l'anteprima…").font(.headline)
                Text("Lo comprimo finché resta sotto i \(isStill ? 100 : 500) KB richiesti da WhatsApp.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: 280)
            .glassEffect(in: .rect(cornerRadius: 24))
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(Int(progress * 100)) per cento")
        .accessibilityAddTraits(.isModal)
    }
}

// MARK: Canvas

/// The source as it will appear inside the sticker, at any size.
struct StickerArt: View {
    let model: EditorModel
    let layout: StickerLayout
    let side: CGFloat

    var body: some View {
        let r = layout.rect(for: model.source.size, side: side)
        content
            .frame(width: r.width, height: r.height)
            .offset(x: r.minX, y: r.minY)
            .frame(width: side, height: side, alignment: .topLeading)
    }

    @ViewBuilder private var content: some View {
        if let player = model.player {
            PlayerView(player: player)
        } else if model.source.isStill {
            Image(decorative: model.source.frames[0], scale: 1).resizable()
        } else {
            TimelineView(.animation) { context in
                if let frame = model.source.frame(at: model.imageTime(at: context.date)) {
                    Image(decorative: frame, scale: 1).resizable()
                }
            }
        }
    }
}

struct StickerCanvas: View {
    @Bindable var model: EditorModel
    @GestureState private var drag = CGSize.zero
    @GestureState private var pinch = 1.0
    private var isGesturing: Bool { drag != .zero || pinch != 1 }

    var body: some View {
        GeometryReader { geo in
            let side = geo.size.width
            let live = liveLayout(side: side)
            ZStack(alignment: .topLeading) {
                // While moving, the cropped-out part shows faintly around the sticker.
                StickerArt(model: model, layout: live, side: side)
                    .opacity(isGesturing ? 0.3 : 0)
                ZStack(alignment: .topLeading) {
                    Checkerboard()
                    StickerArt(model: model, layout: live, side: side)
                }
                .frame(width: side, height: side)
                .clipped()
                Rectangle()
                    .strokeBorder(.white.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .padding(side * CGFloat(Limits.safeInset) / CGFloat(Limits.canvas))
                    .blendMode(.difference)
                    .allowsHitTesting(false)
            }
            .contentShape(.rect)
            .gesture(
                DragGesture()
                    .updating($drag) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        let k = Double(Limits.canvas) / side
                        model.layout.offsetX += value.translation.width * k
                        model.layout.offsetY += value.translation.height * k
                    }
                    .simultaneously(with: MagnifyGesture()
                        .updating($pinch) { value, state, _ in state = value.magnification }
                        .onEnded { value in model.layout.scale = clampScale(model.layout.scale * value.magnification) })
            )
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Area dello sticker, 512 per 512")
        .accessibilityValue("Zoom \(Int(model.layout.scale * 100)) per cento")
        .accessibilityHint("Scorri in alto o in basso per lo zoom. Usa le azioni per spostare.")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 0.1 : -0.1
            model.layout.scale = clampScale(model.layout.scale + step)
        }
        .accessibilityAction(named: "Sposta a sinistra") { model.layout.offsetX -= 32 }
        .accessibilityAction(named: "Sposta a destra") { model.layout.offsetX += 32 }
        .accessibilityAction(named: "Sposta in alto") { model.layout.offsetY -= 32 }
        .accessibilityAction(named: "Sposta in basso") { model.layout.offsetY += 32 }
    }

    private func liveLayout(side: CGFloat) -> StickerLayout {
        var l = model.layout
        let k = Double(Limits.canvas) / side
        l.offsetX += drag.width * k
        l.offsetY += drag.height * k
        l.scale = clampScale(l.scale * pinch)
        return l
    }
}

func clampScale(_ s: Double) -> Double { min(max(s, StickerLayout.scaleRange.lowerBound), StickerLayout.scaleRange.upperBound) }

private struct LayoutControls: View {
    @Bindable var model: EditorModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                button("Adatta", "arrow.down.right.and.arrow.up.left") { model.layout = StickerLayout() }
                button("Riempi", "arrow.up.left.and.arrow.down.right") { model.layout = .fill(for: model.source.size) }
                button("Centra", "dot.scope") { model.layout.offsetX = 0; model.layout.offsetY = 0 }
                Text("\(Int(model.layout.scale * 100))%")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 48)
                    .accessibilityHidden(true)
            }
        }
    }

    private func button(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.smooth(duration: 0.25)) { action() } } label: {
            // Titles don't fit three across at accessibility sizes; VoiceOver still reads them.
            if typeSize.isAccessibilitySize {
                Label(title, systemImage: icon).labelStyle(.iconOnly).font(.subheadline)
            } else {
                Label(title, systemImage: icon).font(.subheadline).lineLimit(1)
            }
        }
        .buttonStyle(.glass)
    }
}

// MARK: Trim

private struct TrimPanel: View {
    let model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RangeTimeline(name: "animazione", range: model.trim, duration: model.source.duration, limits: EditorModel.limits,
                          playhead: { model.playhead }) { range, time in
                model.trim = range
                model.scrub(to: time)
            } onEnd: {
                model.playLoop()
            } strip: { scale in
                FilmStrip(model: model, scale: scale)
            }
            .padding(.horizontal, -16)
            RangeLabels(range: model.trim)
            Text("Trascina le maniglie per scegliere inizio e fine, il filmato per spostarti. Al massimo 10 secondi.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

private struct RangeLabels: View {
    let range: ClipRange

    var body: some View {
        HStack {
            Text("Da \(range.start.seconds)")
            Spacer()
            Text("Dura \(range.length.seconds)").fontWeight(.semibold).foregroundStyle(.primary)
            Spacer()
            Text("A \(range.end.seconds)")
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
}

// MARK: Audio

private struct AudioPanel: View {
    @Bindable var model: EditorModel
    @Binding var errorMessage: String?
    @State private var importing = false

    private var choices: [AudioChoice] { model.source.hasAudio ? AudioChoice.allCases : [.none, .file] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Audio", selection: $model.audio) {
                ForEach(choices) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if model.audio == .none {
                Text(model.source.hasAudio ? "Lo sticker resterà muto." : "Lo sticker resterà muto. Puoi aggiungere il suono da un file audio o da un video.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else if model.audioURL == nil {
                Button("Scegli un file audio o un video", systemImage: "folder") { importing = true }
                    .buttonStyle(.glass)
                Text("MP3, M4A, WAV, OGG, Opus, FLAC, oppure l'audio di un altro video.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                if model.audio == .file, let file = model.audioFile {
                    HStack {
                        Label(file.lastPathComponent, systemImage: "waveform").lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Cambia") { importing = true }.buttonStyle(.bordered)
                    }
                    .font(.subheadline)
                }
                RangeTimeline(name: "suono", range: model.audioPick, duration: model.audioDuration, limits: EditorModel.limits,
                              dimsOutside: false, playhead: { model.soundPlayhead }) { range, _ in
                    model.sound.stop()
                    model.audioPick = range
                } onEnd: {
                    listen()
                } strip: { scale in
                    WaveStrip(waveform: model.waveform, duration: model.audioDuration, range: model.audioPick, scale: scale)
                }
                .padding(.horizontal, -16)
                .task(id: model.audioURL) { await model.loadWaveform() }
                RangeLabels(range: model.audioPick)
                HStack {
                    Button {
                        if model.sound.isPlaying { model.sound.stop() } else { listen() }
                    } label: {
                        Label(model.sound.isPlaying ? "Ferma" : "Ascolta", systemImage: model.sound.isPlaying ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(.glass)
                    Spacer()
                    if model.audio == .video, model.videoPick != nil {
                        Button("Usa il tratto del video") { model.matchSoundToTrim(); listen() }
                            .buttonStyle(.glass)
                    } else if let bytes = model.soundBytes {
                        Text("\(bytes.kilobytes) su 256 KB").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Text(model.audio == .video && model.videoPick == nil
                     ? "Il suono segue il tratto del video. Trascina per sceglierne un altro: quando lasci, lo senti."
                     : "Trascina le maniglie o l'onda per scegliere il pezzo: quando lasci, lo senti.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: UTType.audioImports) { result in
            Task {
                do {
                    try await model.chooseAudioFile(try copyToTemp(try result.get(), scoped: true))
                    try await model.listen()
                } catch { errorMessage = error.localizedDescription }
            }
        }
    }

    private func listen() {
        Task { do { try await model.listen() } catch { errorMessage = error.localizedDescription } }
    }
}

// MARK: Details

private struct DetailsPanel: View {
    @Bindable var model: EditorModel
    private var limit: Int { model.source.isStill ? Limits.maxStaticAccessibilityText : Limits.maxAccessibilityText }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Emoji").font(.subheadline.weight(.semibold))
                TextField("Fino a 3, per trovarlo in WhatsApp", text: $model.emojis)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: model.emojis) { _, text in
                        let kept = String(text.filter(\.isEmoji).prefix(Limits.maxEmojis))
                        if kept != text { model.emojis = kept }
                    }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Descrizione").font(.subheadline.weight(.semibold))
                TextField("Cosa mostra lo sticker, per chi usa VoiceOver", text: $model.accessibilityText, axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: model.accessibilityText) { _, text in
                        if text.count > limit { model.accessibilityText = String(text.prefix(limit)) }
                    }
                Text("\(model.accessibilityText.count) su \(limit)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}

extension Character {
    var isEmoji: Bool {
        guard let first = unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || (first.properties.isEmoji && unicodeScalars.count > 1)
    }
}
