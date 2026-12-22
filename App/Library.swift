import Foundation
import Observation
import StickerKit
import UIKit

struct Sticker: Codable, Identifiable, Hashable {
    var id = UUID()
    var emojis: [String] = []
    var accessibilityText = ""
    var hasSound = false
    var bytes = 0
    var soundBytes = 0
}

struct Pack: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var publisher: String
    var stickers: [Sticker] = []

    var isFull: Bool { stickers.count >= Limits.maxStickers }
}

/// The choices made in the editor, kept with a copy of the files they apply to.
struct StickerEdit: Codable {
    var layout: StickerLayout
    var trim: ClipRange
    var audio: AudioChoice
    var filePick: ClipRange?
    var videoPick: ClipRange?
    /// File names inside the sticker's own folder.
    var source: String
    var audioFile: String?
}

/// What the editor opens: something just imported, or a sticker to change.
struct EditorSource: Identifiable {
    let id = UUID()
    let media: SourceMedia
    var sticker: Sticker?
    var edit: StickerEdit?
    var audioFile: URL?
    var audioDuration = 0.0
}

/// Packs live as JSON plus one folder of files per pack in Application Support.
@Observable
final class Library {
    private(set) var packs: [Pack] = []
    private let root: URL
    private var index: URL { root.appendingPathComponent("packs.json") }

    init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("Mosso")) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: index) { packs = (try? JSONDecoder().decode([Pack].self, from: data)) ?? [] }
    }

    func pack(_ id: Pack.ID) -> Pack? { packs.first { $0.id == id } }

    func folder(_ pack: Pack.ID) -> URL { root.appendingPathComponent(pack.uuidString) }
    func webpURL(_ s: Sticker, in pack: Pack.ID) -> URL { folder(pack).appendingPathComponent("\(s.id).webp") }
    func soundURL(_ s: Sticker, in pack: Pack.ID) -> URL { folder(pack).appendingPathComponent("\(s.id).opus") }
    func posterURL(_ s: Sticker, in pack: Pack.ID) -> URL { folder(pack).appendingPathComponent("\(s.id).png") }

    private func originals(_ s: Sticker.ID, in pack: Pack.ID) -> URL { folder(pack).appendingPathComponent(s.uuidString) }

    func files(_ s: Sticker, in pack: Pack.ID) -> StickerFiles {
        StickerFiles(webp: webpURL(s, in: pack), poster: posterURL(s, in: pack), sound: s.hasSound ? soundURL(s, in: pack) : nil)
    }

    @discardableResult
    func addPack(name: String, publisher: String) -> Pack {
        let pack = Pack(name: name, publisher: publisher)
        packs.insert(pack, at: 0)
        save()
        return pack
    }

    func update(_ pack: Pack) {
        guard let i = packs.firstIndex(where: { $0.id == pack.id }) else { return }
        packs[i] = pack
        save()
    }

    func deletePack(_ id: Pack.ID) {
        try? FileManager.default.removeItem(at: folder(id))
        packs.removeAll { $0.id == id }
        save()
    }

    func addSticker(_ output: StickerOutput, sound: Data?, emojis: [String], accessibilityText: String, edit: StickerEdit, source: URL, audioFile: URL?,
                    to packID: Pack.ID, replacing old: Sticker? = nil) throws {
        guard var pack = pack(packID) else { throw StickerError("Il pacchetto non esiste più.") }
        let place = old.flatMap { old in pack.stickers.firstIndex { $0.id == old.id } }
        guard place != nil || !pack.isFull else { throw StickerError("Il pacchetto è pieno.") }
        let sticker = Sticker(emojis: emojis, accessibilityText: accessibilityText, hasSound: sound != nil,
                              bytes: output.webp.count, soundBytes: sound?.count ?? 0)
        try FileManager.default.createDirectory(at: folder(packID), withIntermediateDirectories: true)
        try output.webp.write(to: webpURL(sticker, in: packID))
        try PackPayload.png(output.poster)?.write(to: posterURL(sticker, in: packID))
        if let sound { try sound.write(to: soundURL(sticker, in: packID)) }
        keepOriginals(edit, source: source, audioFile: audioFile, for: sticker.id, in: packID)
        if let place { pack.stickers[place] = sticker } else { pack.stickers.append(sticker) }
        update(pack)
        if let old, place != nil { deleteFiles(old, in: packID) }
    }

    /// Without them the sticker still works and can still be changed, starting from the finished one: a full disk must not stop the save.
    private func keepOriginals(_ edit: StickerEdit, source: URL, audioFile: URL?, for id: Sticker.ID, in packID: Pack.ID) {
        let files = FileManager.default, home = originals(id, in: packID)
        do {
            var copies = [("source", source)]
            if edit.audioFile != nil, let audioFile { copies.append(("audio", audioFile)) }
            for (name, url) in copies {
                let folder = home.appendingPathComponent(name)
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                try files.copyItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
            }
            try JSONEncoder().encode(edit).write(to: home.appendingPathComponent("edit.json"))
        } catch {
            try? files.removeItem(at: home)
        }
    }

    /// Opens a sticker again, from its original when there is one.
    @MainActor
    func open(_ sticker: Sticker, in packID: Pack.ID) async throws -> EditorSource {
        let home = originals(sticker.id, in: packID)
        if let data = try? Data(contentsOf: home.appendingPathComponent("edit.json")),
           let edit = try? JSONDecoder().decode(StickerEdit.self, from: data),
           let media = try? await SourceMedia.load(home.appendingPathComponent("source").appendingPathComponent(edit.source)) {
            guard let name = edit.audioFile else { return EditorSource(media: media, sticker: sticker, edit: edit) }
            let audio = home.appendingPathComponent("audio").appendingPathComponent(name)
            if let duration = try? await StickerAudio.duration(of: audio) {
                return EditorSource(media: media, sticker: sticker, edit: edit, audioFile: audio, audioDuration: duration)
            }
        }
        var source = EditorSource(media: try await SourceMedia.load(webpURL(sticker, in: packID)), sticker: sticker)
        if sticker.hasSound {
            let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let audio = folder.appendingPathComponent("Suono dello sticker.opus")
            try FileManager.default.copyItem(at: soundURL(sticker, in: packID), to: audio)
            source.audioDuration = try await StickerAudio.duration(of: audio)
            source.audioFile = audio
        }
        return source
    }

    func deleteSticker(_ sticker: Sticker, from packID: Pack.ID) {
        guard var pack = pack(packID) else { return }
        deleteFiles(sticker, in: packID)
        pack.stickers.removeAll { $0.id == sticker.id }
        update(pack)
    }

    private func deleteFiles(_ s: Sticker, in packID: Pack.ID) {
        for url in [webpURL(s, in: packID), soundURL(s, in: packID), posterURL(s, in: packID), originals(s.id, in: packID)] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func save() {
        do { try JSONEncoder().encode(packs).write(to: index, options: .atomic) }
        catch { assertionFailure("Salvataggio libreria non riuscito: \(error)") }
    }

    // MARK: WhatsApp

    static let whatsAppURL = URL(string: "whatsapp://stickerPack")!

    /// Puts the pack on the pasteboard the way WhatsApp expects and opens WhatsApp.
    @MainActor
    func sendToWhatsApp(_ pack: Pack) throws {
        guard UIApplication.shared.canOpenURL(Self.whatsAppURL) else {
            throw StickerError("WhatsApp non è installato su questo iPhone.")
        }
        let stickers = try pack.stickers.map { s in
            PayloadSticker(webp: try Data(contentsOf: webpURL(s, in: pack.id)), emojis: s.emojis,
                           accessibilityText: s.accessibilityText,
                           sound: s.hasSound ? OggOpus.repaired(try Data(contentsOf: soundURL(s, in: pack.id))) : nil)
        }
        guard let first = pack.stickers.first,
              let poster = UIImage(contentsOfFile: posterURL(first, in: pack.id).path)?.cgImage,
              let tray = PackPayload.trayPNG(from: poster)
        else { throw StickerError("Non riesco a creare l'icona del pacchetto.") }
        // WhatsApp imports only packs of 3 or more: repeat the stickers until there are enough.
        let padded = (0..<max(stickers.count, Limits.minStickers)).map { stickers[$0 % stickers.count] }
        let json = try PackPayload.json(identifier: pack.id.uuidString, name: pack.name, publisher: pack.publisher,
                                        tray: tray, stickers: padded)
        UIPasteboard.general.setItems([[PackPayload.pasteboardType: json]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
        UIApplication.shared.open(Self.whatsAppURL)
    }
}
