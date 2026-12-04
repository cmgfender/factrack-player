// swift-tools-version:5.9
// Factrack for Swift apps (iOS, tvOS, macOS): fetch a trivia track, fit it to the copy being played,
// and show the right note at the right moment. Foundation only, no dependencies.
import PackageDescription

let package = Package(
    name: "Factrack",
    platforms: [.iOS(.v17), .tvOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "Factrack", targets: ["Factrack"]),
        // Where the videos are: Plex, Jellyfin, Emby or a Factrack server's media folders, behind one interface,
        // plus "find the trivia for this item". Shared by the player apps.
        .library(name: "FactrackMedia", targets: ["FactrackMedia"]),
        // The old name of FactrackMedia, kept so existing apps build unchanged.
        .library(name: "FactrackPlex", targets: ["FactrackPlex"]),
        // The player as a Mac app: `swift run FactrackMac` (needs only the Command Line Tools).
        .executable(name: "FactrackMac", targets: ["FactrackMac"]),
    ],
    targets: [
        .target(name: "Factrack"),
        .target(name: "FactrackMedia", dependencies: ["Factrack"], resources: [.process("Resources")]),
        .target(name: "FactrackPlex", dependencies: ["FactrackMedia"]),
        .executableTarget(name: "FactrackMac", dependencies: ["Factrack", "FactrackMedia"]),
        // Headless check of playback + fitting against a real Plex server: `swift run FactrackProbe <ratingKey>`.
        .executableTarget(name: "FactrackProbe", dependencies: ["Factrack", "FactrackMedia"]),
        .testTarget(
            name: "FactrackTests",
            dependencies: ["Factrack", "FactrackMedia", "FactrackPlex"],
            resources: [.copy("vectors")]
        ),
    ]
)
