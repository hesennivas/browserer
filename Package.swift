// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Browserer",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Browserer", targets: ["Browserer"]),
        .executable(name: "BrowsererSettings", targets: ["BrowsererSettings"]),
        // Loaded by the app with dlopen after launch, so Sparkle stays off the link path.
        .library(name: "BrowsererUpdates", type: .dynamic, targets: ["BrowsererUpdates"]),
    ],
    dependencies: [
        // In-app updates, used only by BrowsererUpdates. Pinned exactly: SwiftPM verifies the
        // binary's checksum, and the build script trims and re-signs the framework in the app.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),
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
            dependencies: ["BrowsererCore", "BrowsererKit", "BrowsererUpdateInterface"],
            path: "Sources/Browserer"
        ),
        // The Objective-C protocols between the app and BrowsererUpdates. Headers only.
        .target(
            name: "BrowsererUpdateInterface",
            path: "Sources/BrowsererUpdateInterface"
        ),
        // Sparkle behind BRUpdater: Contents/Frameworks/libBrowsererUpdates.dylib. The app never
        // links it, so Sparkle loads only once launch has settled.
        .target(
            name: "BrowsererUpdates",
            dependencies: ["BrowsererUpdateInterface", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/BrowsererUpdates"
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
