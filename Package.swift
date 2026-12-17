// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Kontext",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "KontextCore", targets: ["KontextCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.4")
    ],
    targets: [
        .target(
            name: "KontextCore",
            path: "Sources/KontextCore",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                // Shared code is linked into the sandboxed Finder Sync appex.
                .unsafeFlags(["-application-extension"])
            ]
        ),
        .testTarget(
            name: "KontextTests",
            dependencies: ["KontextCore"],
            path: "Tests/KontextTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
