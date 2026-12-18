import AppKit
import BrowsererCore

/// Builds the concrete components the app runs with. This is the only place that names concrete
/// implementation types; everything else talks to the protocols in `Contracts.swift`.
@MainActor
enum Composition {
    static func makeCleaner() -> any URLCleaning {
        URLCleaner()
    }

    static func makeInterceptor(cleaner: any URLCleaning) -> any LinkIntercepting {
        URLInterceptor(cleaner: cleaner)
    }

    static func makeBrowserProvider() -> any BrowserProviding {
        BrowserRegistry()
    }

    static func makeLauncher() -> any BrowserLaunching {
        BrowserLauncher()
    }

    static func makePicker(browsers: any BrowserProviding) -> any PickerPresenting {
        PickerController(iconProvider: browsers as? any BrowserIconProviding)
    }

    // Wave 2 (2A) replaces these placeholders with ConfigStore, RuleEngine and ShortLinkResolver.

    static func makeConfigStore() -> any ConfigProviding { InMemoryConfigStore() }
    static func makeRuleEngine() -> any RuleEvaluating { NoRules() }
    static func makeShortLinkResolver() -> any ShortLinkResolving { NoShortLinks() }
}

// MARK: - Placeholders

@MainActor
private final class InMemoryConfigStore: ConfigProviding {
    private(set) var config = AppConfig()
    let loadError: ConfigLoadError? = nil
    let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/browserer/config.toml")
    private var observers: [@MainActor (AppConfig) -> Void] = []

    func addObserver(_ observer: @escaping @MainActor (AppConfig) -> Void) {
        observers.append(observer)
        observer(config)
    }

    func start() {}

    func update(_ change: (inout AppConfig) -> Void) throws {
        change(&config)
        for observer in observers { observer(config) }
    }

    func appendRule(_ rule: RoutingRule) throws {
        try update { $0.rules.append(rule) }
    }
}

private struct NoRules: RuleEvaluating {
    func route(_ link: InterceptedLink, config: AppConfig, targets: [BrowserTarget]) -> RouteDecision? { nil }
}

private struct NoShortLinks: ShortLinkResolving {
    func canResolve(_ url: URL) -> Bool { false }
    func resolve(_ url: URL) async -> URL? { nil }
}
