// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacRec",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.30.0"),
    ],
    targets: [
        .executableTarget(
            name: "MacRec",
            dependencies: [.product(name: "Hummingbird", package: "hummingbird")],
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
    ]
)
