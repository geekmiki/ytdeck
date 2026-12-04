// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "YTDeck",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "YTDeck",
            path: "Sources/YTDeck",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
