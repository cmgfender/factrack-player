// swift-tools-version:5.9
// Factrack for Swift apps (iOS, tvOS, macOS): fetch a trivia track, fit it to the copy being played,
// and show the right note at the right moment. Foundation only, no dependencies.
import PackageDescription

let package = Package(
    name: "Factrack",
    platforms: [.iOS(.v17), .tvOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "Factrack", targets: ["Factrack"]),
        // A small Plex client plus "find the trivia for this Plex item", shared by the player apps.
        .library(name: "FactrackPlex", targets: ["FactrackPlex"]),
        // The player as a Mac app: `swift run FactrackMac` (needs only the Command Line Tools).
        .executable(name: "FactrackMac", targets: ["FactrackMac"]),
    ],
    targets: [
        .target(name: "Factrack"),
        .target(name: "FactrackPlex", dependencies: ["Factrack"], resources: [.process("Resources")]),
        .executableTarget(name: "FactrackMac", dependencies: ["Factrack", "FactrackPlex"]),
        // Headless check of playback + fitting against a real Plex server: `swift run FactrackProbe <ratingKey>`.
        .executableTarget(name: "FactrackProbe", dependencies: ["Factrack", "FactrackPlex"]),
        .testTarget(
            name: "FactrackTests",
            dependencies: ["Factrack", "FactrackPlex"],
            resources: [.copy("vectors")]
        ),
    ]
)
