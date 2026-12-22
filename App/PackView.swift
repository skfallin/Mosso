import PhotosUI
import StickerKit
import SwiftUI
import UniformTypeIdentifiers

struct PackView: View {
    let packID: Pack.ID
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var editing: EditorSource?
    @State private var errorMessage: String?
    @State private var opening = false
    @State private var renaming = false
    @State private var draftName = ""
    @State private var draftPublisher = ""
    @State private var banner: String?
    @State private var askingAboutSound = false
    @AppStorage("soundNoticeSeen") private var soundNoticeSeen = false

    var body: some View {
        if let pack = library.pack(packID) {
            content(pack)
        } else {
            ContentUnavailableView("Pacchetto eliminato", systemImage: "trash")
        }
    }

    private func content(_ pack: Pack) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 12) {
                ForEach(Array(pack.stickers.enumerated()), id: \.element.id) { index, sticker in
                    StickerCell(sticker: sticker, index: index, packID: pack.id) { edit(sticker) }
                }
                if !pack.isFull { addSlot }
            }
            .padding(16)

            VStack(alignment: .leading, spacing: 8) {
                if (1..<Limits.minStickers).contains(pack.stickers.count) {
                    Label("WhatsApp vuole almeno 3 sticker per pacchetto: finché ne hai meno, li ripeto per arrivare a 3.", systemImage: "square.on.square")
                }
                if pack.stickers.contains(where: \.hasSound) {
                    Label("I suoni funzionano da WhatsApp 2.26.48.23 in poi. Le versioni precedenti aggiungono gli sticker muti.", systemImage: "speaker.wave.2")
                }
                if !pack.stickers.isEmpty {
                    Label("Tieni premuto uno sticker per modificarlo o condividerlo come file. Dopo una modifica, aggiungi di nuovo il pacchetto a WhatsApp.", systemImage: "info.circle")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
        }
        .safeAreaBar(edge: .bottom) { sendBar(pack) }
        .navigationTitle(pack.name)
        .toolbar {
            Menu("Opzioni", systemImage: "ellipsis") {
                if !pack.isFull { addMenuItems }
                Button("Modifica nome e autore", systemImage: "pencil") {
                    draftName = pack.name
                    draftPublisher = pack.publisher
                    renaming = true
                }
            }
        }
        .modifier(MediaPicker(photos: $showPhotos, files: $showFiles, error: $errorMessage) { editing = EditorSource(media: $0) })
        .disabled(opening)
        .overlay { if opening { OpeningNotice(text: "Apro lo sticker…") } }
        .overlay(alignment: .top) {
            if let banner {
                Label(banner, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect()
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .padding(.top, 8)
            }
        }
        .animation(.smooth, value: banner)
        .fullScreenCover(item: $editing) { source in
            EditorView(source: source, packID: pack.id) { bytes, _ in
                let text = "Sticker \(source.sticker == nil ? "salvato" : "aggiornato"), \(bytes.kilobytes)"
                banner = text
                AccessibilityNotification.Announcement(text).post()
                Task {
                    try? await Task.sleep(for: .seconds(2.5))
                    if banner == text { banner = nil }
                }
            }
        }
        .alert("Controlla la versione di WhatsApp", isPresented: $askingAboutSound) {
            Button("Annulla", role: .cancel) {}
            Button("Continua") { soundNoticeSeen = true; send(pack) }
        } message: {
            Text("Per i suoni serve WhatsApp 2.26.48.23 o una versione più recente. Con una precedente gli sticker arrivano muti: aggiorna WhatsApp, poi aggiungi di nuovo il pacchetto.")
        }
        .alert("Modifica pacchetto", isPresented: $renaming) {
            TextField("Nome", text: $draftName)
                    .autocorrectionDisabled()
            TextField("Autore", text: $draftPublisher)
                    .autocorrectionDisabled()
            Button("Annulla", role: .cancel) {}
            Button("Salva") {
                var updated = pack
                updated.name = draftName.trimmingCharacters(in: .whitespaces)
                updated.publisher = draftPublisher.trimmingCharacters(in: .whitespaces)
                library.update(updated)
            }
            .disabled(draftName.trimmingCharacters(in: .whitespaces).isEmpty || draftPublisher.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .alert("Qualcosa non va", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder private var addMenuItems: some View {
        Button("Dalla libreria foto", systemImage: "photo.on.rectangle") { showPhotos = true }
        Button("Da file", systemImage: "folder") { showFiles = true }
    }

    private var addSlot: some View {
        Menu {
            addMenuItems
        } label: {
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(Color.accent.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .aspectRatio(1, contentMode: .fit)
                .overlay { Image(systemName: "plus").font(.title2.weight(.medium)).foregroundStyle(Color.accent).accessibilityHidden(true) }
                .contentShape(.rect)
        }
        .accessibilityLabel("Aggiungi sticker")
    }

    private func edit(_ sticker: Sticker) {
        opening = true
        Task {
            do { editing = try await library.open(sticker, in: packID) } catch { errorMessage = error.localizedDescription }
            opening = false
        }
    }

    private func send(_ pack: Pack) {
        do { try library.sendToWhatsApp(pack) } catch { errorMessage = error.localizedDescription }
    }

    private func sendBar(_ pack: Pack) -> some View {
        VStack(spacing: 10) {
            Text("\(pack.stickers.count) di \(Limits.maxStickers) sticker")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
            Button {
                if !soundNoticeSeen, pack.stickers.contains(where: \.hasSound) { askingAboutSound = true } else { send(pack) }
            } label: {
                Label("Aggiungi a WhatsApp", systemImage: "square.and.arrow.up.on.square")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(pack.stickers.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }
}

struct StickerCell: View {
    @Environment(Library.self) private var library
    let sticker: Sticker
    let index: Int
    let packID: Pack.ID
    let onEdit: () -> Void
    @State private var previewing = false

    var body: some View {
        AnimatedImage(url: library.webpURL(sticker, in: packID), poster: library.posterURL(sticker, in: packID))
            .aspectRatio(1, contentMode: .fit)
            .padding(8)
            .background(.fill.quaternary, in: .rect(cornerRadius: 20))
            .overlay(alignment: .bottomTrailing) {
                if sticker.hasSound {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.caption2)
                        .padding(7)
                        .background(.regularMaterial, in: .circle)
                        .padding(6)
                }
            }
            .contentShape(.rect)
            .onTapGesture { previewing = true }
            .sheet(isPresented: $previewing) {
                NavigationStack {
                    StickerPreview(files: library.files(sticker, in: packID))
                        .navigationTitle("Anteprima")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Fine") { previewing = false } }
                }
            }
            .contentShape(.contextMenuPreview, .rect(cornerRadius: 20))
            .contextMenu {
                Button("Modifica", systemImage: "slider.horizontal.3", action: onEdit)
                ShareLink(items: files) { Label("Condividi file", systemImage: "square.and.arrow.up") }
                Button("Elimina", systemImage: "trash", role: .destructive) {
                    withAnimation { library.deleteSticker(sticker, from: packID) }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(sticker.accessibilityText.isEmpty ? "Sticker \(index + 1)" : sticker.accessibilityText)
            .accessibilityValue(sticker.hasSound ? "Con suono" : "")
            .accessibilityAddTraits([.isImage, .isButton])
            .accessibilityAction { previewing = true }
            .accessibilityAction(named: "Modifica", onEdit)
            .accessibilityAction(named: "Elimina") { library.deleteSticker(sticker, from: packID) }
    }

    private var files: [URL] {
        [library.webpURL(sticker, in: packID)] + (sticker.hasSound ? [library.soundURL(sticker, in: packID)] : [])
    }
}
