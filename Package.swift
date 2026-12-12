// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AppleMenubarLyrics",
    platforms: [
        .macOS(.v12)
    ],
    targets: [
        .executableTarget(
            name: "AppleMenubarLyrics",
            path: "Sources/AppleMenubarLyrics"
        ),
        .executableTarget(
            name: "AppleMenubarLyricsPlaybackHelper",
            path: "Sources/PlaybackHelper"
        ),
        .testTarget(
            name: "AppleMenubarLyricsTests",
            dependencies: ["AppleMenubarLyrics"],
            path: "Tests/AppleMenubarLyricsTests"
        )
    ]
)
