import AVFoundation
import CoreTransferable
import ImageIO
import PhotosUI
import StickerKit
import SwiftUI
import UniformTypeIdentifiers

/// Grey checks: the universal sign for "transparent here".
struct Checkerboard: View {
    var cell: CGFloat = 10
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(scheme == .dark ? Color(white: 0.16) : Color(white: 0.96)))
            let dark = scheme == .dark ? Color(white: 0.22) : Color(white: 0.89)
            for row in 0..<Int(size.height / cell) + 1 {
                for col in 0..<Int(size.width / cell) + 1 where (row + col).isMultiple(of: 2) {
                    ctx.fill(Path(CGRect(x: CGFloat(col) * cell, y: CGFloat(row) * cell, width: cell, height: cell)), with: .color(dark))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct PlayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.playerLayer.videoGravity = .resize
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: PlayerUIView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

/// Plays an animated WebP with ImageIO; shows the still poster when Reduce Motion is on.
struct AnimatedImage: UIViewRepresentable {
    let url: URL
    let poster: URL
    /// Change it to start again from the first frame.
    var restarts = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    final class Coordinator { var key = ""; var token = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        let c = context.coordinator
        let key = "\(url.path)|\(reduceMotion)|\(restarts)"
        guard c.key != key else { return }
        c.key = key
        c.token += 1  // stops the animation already running
        view.image = UIImage(contentsOfFile: poster.path)
        guard !reduceMotion else { return }
        let token = c.token
        CGAnimateImageAtURLWithBlock(url as CFURL, nil) { [weak view] _, image, stop in
            guard let view, c.token == token else { stop.pointee = true; return }
            view.image = UIImage(cgImage: image)
        }
    }

    static func dismantleUIView(_ view: UIImageView, coordinator: Coordinator) { coordinator.token += 1 }
}

/// Photos and Files import, shared by the home screen and the pack screen.
struct MediaPicker: ViewModifier {
    @Binding var photos: Bool
    @Binding var files: Bool
    @Binding var error: String?
    let onOpen: (SourceMedia) -> Void
    @State private var item: PhotosPickerItem?
    @State private var opening = false

    func body(content: Content) -> some View {
        content
            .disabled(opening)
            .photosPicker(isPresented: $photos, selection: $item, matching: .any(of: [.videos, .images]))
            .fileImporter(isPresented: $files, allowedContentTypes: UTType.mediaImports) { result in
                Task { await open { try copyToTemp(try result.get(), scoped: true) } }
            }
            .onChange(of: item) { _, picked in
                guard let picked else { return }
                item = nil
                Task {
                    await open {
                        guard let file = try await picked.loadTransferable(type: PickedFile.self) else {
                            throw StickerError("Questo elemento non si può importare.")
                        }
                        return file.url
                    }
                }
            }
            .overlay {
                if opening { OpeningNotice(text: "Apro il file…") }
            }
    }

    @MainActor private func open(_ url: () async throws -> URL) async {
        opening = true
        defer { opening = false }
        do { onOpen(try await SourceMedia.load(try await url())) }
        catch { self.error = error.localizedDescription }
    }
}

struct OpeningNotice: View {
    let text: String
    var body: some View { ProgressView(text).padding(24).glassEffect(in: .rect(cornerRadius: 20)) }
}

/// A file from Photos copied somewhere we own, keeping its extension.
struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try PickedFile(url: copyToTemp($0.file)) }
        FileRepresentation(importedContentType: .gif) { try PickedFile(url: copyToTemp($0.file)) }
        FileRepresentation(importedContentType: .image) { try PickedFile(url: copyToTemp($0.file)) }
    }
}

func copyToTemp(_ url: URL, scoped: Bool = false) throws -> URL {
    let access = scoped && url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dest = dir.appendingPathComponent(url.lastPathComponent)
    try FileManager.default.copyItem(at: url, to: dest)
    return dest
}

extension UTType {
    static let mediaImports: [UTType] = [.movie, .gif, .webP, .png, .image]
    static let audioImports: [UTType] = [.audio, .movie] + ["ogg", "oga", "opus"].compactMap { UTType(filenameExtension: $0) }
}

extension Double {
    /// "3,2 s"
    var seconds: String { formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "it_IT"))) + " s" }
}

extension Int {
    var kilobytes: String { "\(Int((Double(self) / 1024).rounded(.up))) KB" }
}
