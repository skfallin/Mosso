import AVFoundation
import SwiftUI

@main
struct MossoApp: App {
    @State private var library = Library()

    init() {
        // Muted previews must not stop the user's music.
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        // Copies left behind when the app was closed from an open editor; nothing in there is needed across launches.
        let temp = URL.temporaryDirectory
        for file in (try? FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: file)
        }
    }

    var body: some Scene {
        WindowGroup {
            PacksView()
                .environment(library)
                .tint(.accent)
        }
    }
}

extension Color {
    /// Single accent; white text on it passes 4.5:1. Lighter in dark mode so accent text passes 4.5:1 on black.
    static let accent = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.92, green: 0.36, blue: 0.22, alpha: 1)
        : UIColor(red: 0.80, green: 0.23, blue: 0.09, alpha: 1) })
}
