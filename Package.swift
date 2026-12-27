// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacRec",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "MacRec",
            path: "Sources/MacRec",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
