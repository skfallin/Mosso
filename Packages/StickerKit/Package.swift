// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "StickerKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "StickerKit", targets: ["StickerKit"])],
    dependencies: [.package(url: "https://github.com/SDWebImage/libwebp-Xcode", from: "1.6.0")],
    targets: [
        .target(
            name: "StickerKit",
            dependencies: [.product(name: "libwebp", package: "libwebp-Xcode")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "StickerKitTests", dependencies: ["StickerKit"], resources: [.copy("Fixtures")], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
