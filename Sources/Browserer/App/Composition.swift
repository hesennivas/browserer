import AppKit
import BrowsererCore
import BrowsererKit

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
        PickerController(targets: browsers, iconProvider: browsers as? any BrowserIconProviding)
    }

    static func makeConfigStore() -> any ConfigProviding {
        ConfigStore()
    }

    static func makeRuleEngine() -> any RuleEvaluating {
        RuleEngine()
    }

    static func makeShortLinkResolver() -> any ShortLinkResolving {
        ShortLinkResolver()
    }
}
