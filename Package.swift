// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Plain",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        // Plain's editor as one view a native Mac app can drop in. See "Embed Plain in your app" in docs/manual.md.
        .library(name: "PlainKit", targets: ["PlainKit"]),
        .executable(name: "plain-bridge", targets: ["PlainBridge"])
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0")
    ],
    targets: [
        .target(
            name: "PlainKit",
            dependencies: [.product(name: "Markdown", package: "swift-markdown")],
            path: "Sources/PlainKit"
        ),
        .executableTarget(
            name: "Plain",
            dependencies: ["PlainKit", .product(name: "Markdown", package: "swift-markdown")],
            path: "Sources/Plain"
        ),
        .executableTarget(name: "PlainBridge", path: "Sources/PlainBridge"),
        .testTarget(name: "PlainBridgeTests", dependencies: ["PlainBridge"]),
        // A small app that embeds PlainKit, to show it works. Not shipped.
        .executableTarget(
            name: "PlainKitDemo",
            dependencies: ["PlainKit"],
            path: "Sources/PlainKitDemo"
        )
    ]
)
