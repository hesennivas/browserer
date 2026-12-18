// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Browserer",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Browserer", targets: ["Browserer"]),
        .executable(name: "BrowsererSettings", targets: ["BrowsererSettings"]),
    ],
    targets: [
        // Pure logic with no AppKit dependency: models, cleaning, routing, queues, parsers,
        // the Settings model. Everything here is unit tested by `swift test`.
        .target(
            name: "BrowsererCore",
            path: "Sources/BrowsererCore"
        ),
        // AppKit code both apps need: browser discovery with icons and avatars, config file actions,
        // the Settings helper's location. Never imports SwiftUI.
        .target(
            name: "BrowsererKit",
            dependencies: ["BrowsererCore"],
            path: "Sources/BrowsererKit"
        ),
        // The menu bar agent: interception, picker, launching, menu bar, launch at login.
        // AppKit only; it must not link SwiftUI.
        .executableTarget(
            name: "Browserer",
            dependencies: ["BrowsererCore", "BrowsererKit"],
            path: "Sources/Browserer"
        ),
        // The Settings window, a separate SwiftUI app bundled as
        // Browserer.app/Contents/Helpers/Browserer Settings.app and launched on demand.
        .executableTarget(
            name: "BrowsererSettings",
            dependencies: ["BrowsererCore", "BrowsererKit"],
            path: "Sources/BrowsererSettings"
        ),
        .testTarget(
            name: "BrowsererCoreTests",
            dependencies: ["BrowsererCore"],
            path: "Tests/BrowsererCoreTests"
        ),
    ]
)
