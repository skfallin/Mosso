import StickerKit
import SwiftUI
import UniformTypeIdentifiers

struct EditorView: View {
    /// nil: a single sticker, saved into a pack of its own.
    let packID: Pack.ID?
    let onSaved: (Int, Pack.ID) -> Void
    @AppStorage("publisher") private var publisher = ""
    @State private var model: EditorModel
    @State private var tab = Tab.trim
    @State private var progress: Double?
    @State private var errorMessage: String?
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    enum Tab: String, CaseIterable { case trim = "Taglio", audio = "Audio", details = "Dettagli" }

    init(source: SourceMedia, packID: Pack.ID?, onSaved: @escaping (Int, Pack.ID) -> Void) {
        self.packID = packID
        self.onSaved = onSaved
        _model = State(initialValue: EditorModel(source: source))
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
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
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
                    Button("Annulla", role: .cancel) { model.stop(); dismiss() }
                        .disabled(progress != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salva") { save() }
                        .buttonStyle(.glassProminent)
                        .disabled(progress != nil)
                }
            }
            .overlay { if let progress { SavingOverlay(progress: progress) } }
            .alert("Qualcosa non va", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK") {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .interactiveDismissDisabled()
    }

    private func save() {
        model.stop()
        progress = 0
        Task {
            do {
                let output = try await WebPAnimator.makeSticker(source: model.source, layout: model.layout,
                                                                start: model.start, duration: model.length) { p in
                    DispatchQueue.main.async { progress = p }
                }
                let sound = try await model.makeSound()
                let id = packID ?? library.addPack(name: "Sticker del " + Date.now.formatted(date: .abbreviated, time: .shortened),
                                                   publisher: publisher.trimmingCharacters(in: .whitespaces).isEmpty ? "Mosso" : publisher).id
                do {
                    try library.addSticker(output, sound: sound, emojis: model.emojis.map(String.init),
                                           accessibilityText: model.accessibilityText.trimmingCharacters(in: .whitespacesAndNewlines),
                                           to: id)
                } catch {
                    if packID == nil { library.deletePack(id) }
                    throw error
                }
                onSaved(output.webp.count, id)
                dismiss()
            } catch {
                progress = nil
                model.restartLoop()
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct SavingOverlay: View {
    let progress: Double

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.25)).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView(value: progress)
                    .frame(width: 180)
                Text("Creo lo sticker…").font(.headline)
                Text("Lo comprimo finché resta sotto i 500 KB richiesti da WhatsApp.")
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
        } else {
            TimelineView(.animation) { context in
                let t = model.start + context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: model.length)
                if let frame = model.source.frame(at: t) {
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
    @Bindable var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TrimBar(model: model)
            HStack {
                Text("Da \(model.start.seconds)")
                Spacer()
                Text("Durata \(model.length.seconds) su \(model.maxLength.seconds)")
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
            Text("Sposta le maniglie per scegliere il tratto. Per spostarlo lungo tutto il video, tieni premuto sulla barra e scorri. WhatsApp accetta animazioni fino a 10 secondi.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

private struct TrimBar: View {
    @Bindable var model: EditorModel
    @State private var origin: (start: Double, length: Double)?
    @State private var grabbed = false
    private let height: CGFloat = 56

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let d = model.source.duration
            let x0 = model.start / d * w
            let x1 = (model.start + model.length) / d * w
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { _, image in
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: w / CGFloat(max(model.thumbnails.count, 1)), height: height)
                            .clipped()
                    }
                }
                .frame(width: w, height: height, alignment: .leading)
                .background(.fill.tertiary)
                .clipShape(.rect(cornerRadius: 10))

                Rectangle().fill(.black.opacity(0.55)).frame(width: max(0, x0), height: height)
                Rectangle().fill(.black.opacity(0.55)).frame(width: max(0, w - x1), height: height).offset(x: x1)

                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accent, lineWidth: grabbed ? 5 : 3)
                    .frame(width: max(x1 - x0, 6), height: height)
                    .contentShape(.rect)
                    .offset(x: x0)
                    .gesture(drag(w: w, d: d) { o, dt in
                        model.start = min(max(o.start + dt, 0), d - o.length)
                        model.preview(from: model.start)
                    })
                    .accessibilityHidden(true)

                handle(x: x0, label: "Inizio del taglio", value: model.start) { delta in
                    let end = model.start + model.length
                    let s = min(max(model.start + delta, max(0, end - model.maxLength)), end - EditorModel.minLength)
                    model.start = s
                    model.length = end - s
                } gesture: {
                    drag(w: w, d: d) { o, dt in
                        let end = o.start + o.length
                        let s = min(max(o.start + dt, max(0, end - model.maxLength)), end - EditorModel.minLength)
                        model.start = s
                        model.length = end - s
                        model.preview(from: s, play: false)
                    }
                }

                handle(x: x1, label: "Fine del taglio", value: model.start + model.length) { delta in
                    model.length = min(max(model.length + delta, EditorModel.minLength), min(model.maxLength, d - model.start))
                } gesture: {
                    drag(w: w, d: d) { o, dt in
                        model.length = min(max(o.length + dt, EditorModel.minLength), min(model.maxLength, d - o.start))
                        model.preview(from: o.start + model.length, play: false)
                    }
                }
            }
            .contentShape(.rect)
            .gesture(moveWindow(w: w, d: d))
        }
        .frame(height: height)
        .padding(.horizontal, 4)
        .sensoryFeedback(.selection, trigger: grabbed) { _, new in new }
    }

    /// Hold anywhere on the bar, then slide: the window follows the finger across the whole video.
    private func moveWindow(w: CGFloat, d: Double) -> some Gesture {
        LongPressGesture(minimumDuration: 0.25)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                guard case .second(true, let drag) = value, origin == nil else { return }
                grabbed = true
                guard let drag else { return }
                let center = drag.location.x / w * d
                model.start = min(max(center - model.length / 2, 0), d - model.length)
                model.preview(from: model.start)
            }
            .onEnded { _ in
                guard grabbed else { return }
                grabbed = false
                model.restartLoop()
            }
    }

    private func drag(w: CGFloat, d: Double, apply: @escaping ((start: Double, length: Double), Double) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                guard !grabbed else { return } // the hold-and-slide owns this touch
                if origin == nil { origin = (model.start, model.length) }
                apply(origin!, value.translation.width / w * d)
            }
            .onEnded { _ in
                guard origin != nil else { return }
                origin = nil
                model.restartLoop()
            }
    }

    private func handle(x: CGFloat, label: String, value: Double, adjust: @escaping (Double) -> Void,
                        gesture: () -> some Gesture) -> some View {
        Capsule()
            .fill(Color.accent)
            .frame(width: 8, height: height + 12)
            .frame(width: 44, height: height + 12)
            .contentShape(.rect)
            .offset(x: x - 22)
            .gesture(gesture())
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(value.seconds)
            .accessibilityAdjustableAction { direction in
                adjust(direction == .increment ? 0.1 : -0.1)
                model.restartLoop()
            }
    }
}

// MARK: Audio

private struct AudioPanel: View {
    @Bindable var model: EditorModel
    @Binding var errorMessage: String?
    @State private var importing = false

    private var choices: [AudioChoice] { model.source.hasAudio ? AudioChoice.allCases : [.none, .file] }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Audio", selection: $model.audio) {
                ForEach(choices) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            switch model.audio {
            case .none:
                Text(model.source.hasAudio ? "Lo sticker resterà muto." : "Questo file non ha audio. Puoi aggiungerne uno da un file audio o da un altro video.")
                    .font(.subheadline).foregroundStyle(.secondary)
            case .video:
                Text("Uso l'audio dello stesso tratto del video, \(model.length.seconds).")
                    .font(.subheadline).foregroundStyle(.secondary)
            case .file:
                fileControls
            }

            if model.audio != .none {
                HStack {
                    Button {
                        Task {
                            do { try await model.toggleListening() } catch { errorMessage = error.localizedDescription }
                        }
                    } label: {
                        Label(model.isListening ? "Ferma" : "Ascolta", systemImage: model.isListening ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(.glass)
                    .disabled(model.audio == .file && model.audioFile == nil)
                    Spacer()
                    if let bytes = model.soundBytes {
                        Text("\(bytes.kilobytes) su 256 KB").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Text("In WhatsApp il suono parte quando qualcuno tocca lo sticker.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: UTType.audioImports) { result in
            Task {
                do { try await model.chooseAudioFile(try copyToTemp(try result.get(), scoped: true)) }
                catch { errorMessage = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var fileControls: some View {
        if let file = model.audioFile {
            HStack {
                Label(file.lastPathComponent, systemImage: "waveform").lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Cambia") { importing = true }
                    .buttonStyle(.bordered)
            }
            .font(.subheadline)
            if model.audioFileDuration > model.audioLength + 0.05 {
                LabeledSlider(title: "Inizio", value: $model.audioStart,
                              range: 0...(model.audioFileDuration - model.audioLength))
            }
            if model.audioFileDuration > 0.6 {
                LabeledSlider(title: "Durata", value: $model.audioLength,
                              range: 0.5...min(Limits.maxDuration, model.audioFileDuration))
                    .onChange(of: model.audioLength) { _, length in
                        model.audioStart = min(model.audioStart, max(0, model.audioFileDuration - length))
                    }
            }
        } else {
            Button("Scegli un file audio o un video", systemImage: "folder") { importing = true }
                .buttonStyle(.glass)
            Text("MP3, M4A, WAV, OGG, Opus, FLAC, oppure l'audio di un altro video.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(value.seconds).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .accessibilityHidden(true)
            Slider(value: $value, in: range, step: 0.1)
                .accessibilityLabel(title)
                .accessibilityValue(value.seconds)
        }
    }
}

// MARK: Details

private struct DetailsPanel: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Come appare in chat").font(.subheadline.weight(.semibold))
                HStack(spacing: 12) {
                    ChatPreview(model: model, dark: false)
                    ChatPreview(model: model, dark: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Anteprima dello sticker in una chat chiara e in una scura")
            }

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
                        if text.count > Limits.maxAccessibilityText { model.accessibilityText = String(text.prefix(Limits.maxAccessibilityText)) }
                    }
                Text("\(model.accessibilityText.count) su \(Limits.maxAccessibilityText)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ChatPreview: View {
    let model: EditorModel
    let dark: Bool

    var body: some View {
        StickerArt(model: model, layout: model.layout, side: 110)
            .frame(width: 110, height: 110)
            .clipped()
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(12)
            .background(dark ? Color(red: 0.06, green: 0.09, blue: 0.10) : Color(red: 0.93, green: 0.90, blue: 0.85),
                        in: .rect(cornerRadius: 16))
    }
}

extension Character {
    var isEmoji: Bool {
        guard let first = unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || (first.properties.isEmoji && unicodeScalars.count > 1)
    }
}
