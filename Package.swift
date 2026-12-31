// swift-tools-version:6.1
import PackageDescription
import Foundation

// Spike (measure only): scripts/vendor-tiny.sh builds tinyasr / tinylid / tinytranslate into Vendor/tiny (git-ignored).
// When it has, the CTiny target links them and the language / translation benches use them; otherwise they say so.
let tinyDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Vendor/tiny")
let hasTiny = ["libtinyasr.a", "libtinytranslate.a"].allSatisfy {
    FileManager.default.fileExists(atPath: tinyDir.appendingPathComponent("lib/\($0)").path)
}
let tinyTargets: [Target] = hasTiny ? [
    .target(
        name: "CTiny",
        path: "Vendor/tiny/CTiny",
        linkerSettings: [.unsafeFlags(["-L", tinyDir.appendingPathComponent("lib").path]),
                         .linkedLibrary("tinyasr"), .linkedLibrary("tinytranslate")]
    ),
] : []

let package = Package(
    name: "MacRec",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.30.0"),
        // Spike (measure only): speaker diarization and embeddings.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: ["Diarizer"]),
    ],
    targets: [
        .executableTarget(
            name: "MacRec",
            dependencies: [
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ] + (hasTiny ? ["CTiny"] : []),
            path: "Sources/MacRec",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MacRecTests",
            dependencies: [
                "MacRec",
                .product(name: "HummingbirdTesting", package: "hummingbird"),
            ],
            path: "Tests/MacRecTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ] + tinyTargets
)
