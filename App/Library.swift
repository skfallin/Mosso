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

    func addSticker(_ output: StickerOutput, sound: Data?, emojis: [String], accessibilityText: String, to packID: Pack.ID) throws {
        guard var pack = pack(packID), !pack.isFull else { throw StickerError("Il pacchetto è pieno.") }
        let sticker = Sticker(emojis: emojis, accessibilityText: accessibilityText, hasSound: sound != nil,
                              bytes: output.webp.count, soundBytes: sound?.count ?? 0)
        try FileManager.default.createDirectory(at: folder(packID), withIntermediateDirectories: true)
        try output.webp.write(to: webpURL(sticker, in: packID))
        try PackPayload.png(output.poster)?.write(to: posterURL(sticker, in: packID))
        if let sound { try sound.write(to: soundURL(sticker, in: packID)) }
        pack.stickers.append(sticker)
        update(pack)
    }

    func deleteSticker(_ sticker: Sticker, from packID: Pack.ID) {
        guard var pack = pack(packID) else { return }
        for url in [webpURL(sticker, in: packID), soundURL(sticker, in: packID), posterURL(sticker, in: packID)] {
            try? FileManager.default.removeItem(at: url)
        }
        pack.stickers.removeAll { $0.id == sticker.id }
        update(pack)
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
