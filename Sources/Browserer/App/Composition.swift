import AppKit
import BrowsererCore

/// Builds the concrete components the app runs with. This is the only place that names concrete
/// implementation types; everything else talks to the protocols in `Contracts.swift`.
///
/// The placeholders below keep the app buildable and runnable until the real components land.
@MainActor
enum Composition {
    static func makeCleaner() -> any URLCleaning { PassthroughCleaner() }
    static func makeInterceptor() -> any LinkIntercepting { NoopInterceptor() }
    static func makeBrowserProvider() -> any BrowserProviding { EmptyBrowserProvider() }
    static func makeLauncher() -> any BrowserLaunching { NoopLauncher() }
    static func makePicker(browsers: any BrowserProviding) -> any PickerPresenting { NoopPicker() }
}

// MARK: - Placeholders

private struct PassthroughCleaner: URLCleaning {
    func clean(_ url: URL) -> URL { url }
}

@MainActor
private final class NoopInterceptor: LinkIntercepting {
    func install(handler: @escaping @MainActor (InterceptedLink) -> Void) {}
}

@MainActor
private final class EmptyBrowserProvider: BrowserProviding {
    let targets: [BrowserTarget] = []
    var onChange: (@MainActor () -> Void)?
    func start() {}
}

@MainActor
private final class NoopLauncher: BrowserLaunching {
    func open(_ url: URL, in target: BrowserTarget, options: LaunchOptions) {}
}

@MainActor
private final class NoopPicker: PickerPresenting {
    var onDecision: (@MainActor (PickerDecision) -> Void)?
    var isVisible: Bool { false }
    func prewarm() {}
    func present(_ link: InterceptedLink, targets: [BrowserTarget], pendingCount: Int) {
        onDecision?(.dismissed)
    }
    func updatePendingCount(_ count: Int) {}
    func dismiss() {}
}
