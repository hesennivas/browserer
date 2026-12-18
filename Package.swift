// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Browserer",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Browserer", targets: ["Browserer"]),
    ],
    targets: [
        // Pure logic with no AppKit dependency: models, cleaning, routing, queues, parsers.
        // Everything here is unit tested by `swift test`.
        .target(
            name: "BrowsererCore",
            path: "Sources/BrowsererCore"
        ),
        // AppKit/SwiftUI shell: interception, discovery, launching, picker, menu bar, settings.
        .executableTarget(
            name: "Browserer",
            dependencies: ["BrowsererCore"],
            path: "Sources/Browserer"
        ),
        .testTarget(
            name: "BrowsererCoreTests",
            dependencies: ["BrowsererCore"],
            path: "Tests/BrowsererCoreTests"
        ),
    ]
)
