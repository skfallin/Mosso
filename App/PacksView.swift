import StickerKit
import SwiftUI

struct PacksView: View {
    @Environment(Library.self) private var library
    @State private var path: [Pack.ID] = []
    @State private var creating = false
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var editing: EditorSource?
    @State private var errorMessage: String?
    @State private var name = ""
    @AppStorage("publisher") private var publisher = ""

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if library.packs.isEmpty {
                    ContentUnavailableView {
                        Label { Text("Nessuno sticker") } icon: { Image(systemName: "square.stack.3d.up").accessibilityHidden(true) }
                    } description: {
                        Text("Crea uno sticker da un video, una GIF o una foto, oppure un pacchetto per raccoglierne fino a 30.")
                    } actions: {
                        Menu("Crea uno sticker") { stickerMenuItems }
                            .buttonStyle(.glassProminent)
                            .controlSize(.large)
                        Button("Crea un pacchetto") { creating = true }
                            .buttonStyle(.glass)
                            .controlSize(.large)
                    }
                } else {
                    List {
                        ForEach(library.packs) { pack in
                            NavigationLink(value: pack.id) { PackRow(pack: pack) }
                        }
                        .onDelete { offsets in
                            offsets.map { library.packs[$0].id }.forEach(library.deletePack)
                        }
                    }
                }
            }
            .navigationTitle("Pacchetti")
            .toolbar {
                Menu("Nuovo", systemImage: "plus") {
                    Section("Sticker singolo") { stickerMenuItems }
                    Button("Nuovo pacchetto", systemImage: "square.stack.3d.up") { creating = true }
                }
            }
            .navigationDestination(for: Pack.ID.self) { PackView(packID: $0) }
            .modifier(MediaPicker(photos: $showPhotos, files: $showFiles, error: $errorMessage) { editing = EditorSource(media: $0) })
            .fullScreenCover(item: $editing) { source in
                EditorView(source: source.media, packID: nil) { _, id in path.append(id) }
            }
            .alert("Qualcosa non va", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK") {}
            } message: {
                Text(errorMessage ?? "")
            }
            .alert("Nuovo pacchetto", isPresented: $creating) {
                TextField("Nome", text: $name)
                    .autocorrectionDisabled()
                TextField("Autore", text: $publisher)
                    .autocorrectionDisabled()
                Button("Annulla", role: .cancel) { name = "" }
                Button("Crea") {
                    let pack = library.addPack(name: name.trimmingCharacters(in: .whitespaces),
                                               publisher: publisher.trimmingCharacters(in: .whitespaces))
                    name = ""
                    path.append(pack.id)
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || publisher.trimmingCharacters(in: .whitespaces).isEmpty)
            } message: {
                Text("Nome e autore compaiono in WhatsApp.")
            }
        }
    }

    @ViewBuilder private var stickerMenuItems: some View {
        Button("Dalla libreria foto", systemImage: "photo.on.rectangle") { showPhotos = true }
        Button("Da file", systemImage: "folder") { showFiles = true }
    }
}

struct PackRow: View {
    @Environment(Library.self) private var library
    let pack: Pack

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let first = pack.stickers.first, let image = UIImage(contentsOfFile: library.posterURL(first, in: pack.id).path) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo.on.rectangle.angled").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 52, height: 52)
            .background(.fill.quaternary, in: .rect(cornerRadius: 12))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(pack.name).font(.headline)
                Text(pack.summary).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

extension Pack {
    var summary: String {
        stickers.isEmpty ? "Vuoto" : stickers.count == 1 ? "1 sticker" : "\(stickers.count) sticker"
    }
}
