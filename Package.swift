// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Kontext",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "KontextCore", targets: ["KontextCore"]),
        .executable(name: "Kontext", targets: ["Kontext"])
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
        .executableTarget(
            name: "Kontext",
            dependencies: [
                "KontextCore",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/Kontext",
            exclude: ["Resources"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                // The bundle is assembled by scripts/package-app.sh, which places
                // Sparkle.framework in Contents/Frameworks.
                .unsafeFlags([
                    "-Xlinker", "-rpath",
                    "-Xlinker", "@executable_path/../Frameworks"
                ])
            ]
        ),
        .executableTarget(
            name: "KontextFinderSync",
            dependencies: [
                "KontextCore"
            ],
            path: "Sources/KontextFinderSync",
            exclude: ["Resources"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                // The Finder Sync appex is an application extension.
                .unsafeFlags(["-application-extension"])
            ],
            linkerSettings: [
                .linkedFramework("FinderSync"),
                .linkedFramework("AppKit"),
                // SwiftPM executable target entry point for an NSExtensionPrincipalClass bundle.
                .unsafeFlags([
                    "-Xlinker", "-e",
                    "-Xlinker", "_NSExtensionMain"
                ])
            ]
        ),
        .testTarget(
            name: "KontextTests",
            dependencies: ["KontextCore", "Kontext"],
            path: "Tests/KontextTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
