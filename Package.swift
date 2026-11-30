// swift-tools-version:5.9
// Factrack for Swift apps (iOS, tvOS, macOS): fetch a trivia track, fit it to the copy being played,
// and show the right note at the right moment. Foundation only, no dependencies.
import PackageDescription

let package = Package(
    name: "Factrack",
    platforms: [.iOS(.v16), .tvOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "Factrack", targets: ["Factrack"]),
    ],
    targets: [
        .target(name: "Factrack"),
        .testTarget(
            name: "FactrackTests",
            dependencies: ["Factrack"],
            resources: [.copy("vectors")]
        ),
    ]
)
