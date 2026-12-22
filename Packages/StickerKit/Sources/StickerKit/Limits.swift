// Values from github.com/WhatsApp/stickers iOS/WAStickersThirdParty/Limits.swift
public enum Limits {
    public static let canvas = 512
    /// WhatsApp guidelines keep artwork 16 px away from the edges.
    public static let safeInset = 16
    public static let staticBytes = 100 * 1024
    public static let animatedBytes = 500 * 1024
    public static let trayBytes = 50 * 1024
    public static let traySize = 96
    public static let soundBytes = 256 * 1024
    public static let maxDuration = 10.0
    /// WhatsApp counts the Opus encoder delay too (6.5 ms), so a full ten-second sound would be rejected.
    public static let maxSoundDuration = 9.9
    public static let minStickers = 3
    public static let maxStickers = 30
    public static let maxEmojis = 3
    public static let maxNameLength = 128
    public static let maxAccessibilityText = 255
    public static let maxStaticAccessibilityText = 125
}
