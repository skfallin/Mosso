import AVFoundation
import StickerKit
import SwiftUI

/// The finished files as they behave in a chat: the animation loops, the sound plays on tap.
struct StickerPreview: View {
    let files: StickerFiles
    @State private var sound = SoundPlayer()
    @State private var restarts = 0
    @State private var facts: Facts?
    @State private var errorMessage: String?
    @AppStorage("darkChat") private var dark = false

    private struct Facts {
        var animation = 0.0, bytes = 0, sound = 0.0, soundBytes = 0
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                chat
                Picker("Sfondo della chat", selection: $dark) {
                    Text("Chat chiara").tag(false)
                    Text("Chat scura").tag(true)
                }
                .pickerStyle(.segmented)
                if let facts { summary(facts) }
            }
            .padding(16)
        }
        .task {
            var facts = Facts(animation: SourceMedia.imageDuration(of: files.webp), bytes: size(files.webp))
            if let url = files.sound {
                facts.soundBytes = size(url)
                facts.sound = (try? AVAudioPlayer(contentsOf: url).duration) ?? 0
            }
            self.facts = facts
            play()
        }
        .onDisappear { sound.stop() }
        .alert("Qualcosa non va", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var chat: some View {
        VStack(alignment: .trailing, spacing: 14) {
            Button(action: play) {
                AnimatedImage(url: files.webp, poster: files.poster, restarts: restarts)
                    .frame(width: 220, height: 220)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // Not .disabled: it would dim the sticker.
            .allowsHitTesting(files.sound != nil)
            .accessibilityRemoveTraits(files.sound == nil ? .isButton : [])
            .accessibilityLabel(files.sound == nil ? "Sticker senza suono" : "Sticker con suono")
            .accessibilityHint(files.sound == nil ? "" : "Tocca per sentirlo, come in WhatsApp")
            if files.sound != nil {
                Button {
                    if sound.isPlaying { sound.stop() } else { play() }
                } label: {
                    Label(sound.isPlaying ? "Ferma" : "Riascolta", systemImage: sound.isPlaying ? "stop.fill" : "speaker.wave.2.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.glass)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(16)
        .background(dark ? Color(red: 0.06, green: 0.09, blue: 0.10) : Color(red: 0.93, green: 0.90, blue: 0.85), in: .rect(cornerRadius: 20))
        .environment(\.colorScheme, dark ? .dark : .light)
    }

    private func summary(_ facts: Facts) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if facts.animation > 0 {
                row("film", "Animazione di \(facts.animation.seconds)", "\(facts.bytes.kilobytes) su 500 KB")
            } else {
                row("photo", "Immagine ferma", "\(facts.bytes.kilobytes) su 100 KB")
            }
            if files.sound != nil {
                row("speaker.wave.2", "Suono di \(facts.sound.seconds)", "\(facts.soundBytes.kilobytes) su 256 KB")
                Text("In WhatsApp il suono parte toccando lo sticker. Serve la versione 2.26.48.23 o una più recente.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                row("speaker.slash", "Nessun suono", nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ icon: String, _ title: String, _ detail: String?) -> some View {
        HStack {
            Label { Text(title) } icon: { Image(systemName: icon).frame(width: 28) }
            Spacer()
            if let detail { Text(detail).font(.footnote.monospacedDigit()).foregroundStyle(.secondary) }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private func play() {
        guard let url = files.sound else { return }
        do {
            try sound.play(url)
            restarts += 1
        } catch { errorMessage = error.localizedDescription }
    }

    private func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
}
