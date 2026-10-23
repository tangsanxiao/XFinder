// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "XFinder",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "XFinder", targets: ["XFinder"])
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.8.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.10.0")
    ],
    targets: [
        .executableTarget(
            name: "XFinder",
            dependencies: [
                .product(name: "Markdown", package: "swift-markdown"),
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/XFinder",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(
            name: "XFinderTests",
            dependencies: ["XFinder"],
            path: "Tests/XFinderTests"
        )
    ]
)
