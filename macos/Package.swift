// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "EmojiPop",
    platforms: [.macOS(.v13)],
    targets: [
        // Platform-independent logic ported from the Windows app (engine, search, settings rules).
        .target(name: "EmojiPopCore", path: "Sources/EmojiPopCore"),
        .executableTarget(
            name: "EmojiPop",
            dependencies: ["EmojiPopCore"],
            path: "Sources/EmojiPop",
            linkerSettings: [.linkedFramework("Carbon"), .linkedFramework("ServiceManagement")]
        ),
        // Talks to a test build of EmojiPop (built with -DEMOJIPOP_TESTDRIVER) for end-to-end tests.
        .executableTarget(name: "epctl", path: "Sources/epctl"),
        .testTarget(name: "EmojiPopCoreTests", dependencies: ["EmojiPopCore"], path: "Tests/EmojiPopCoreTests"),
    ]
)
