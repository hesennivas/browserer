import Foundation
import Testing
@testable import BrowsererCore

@MainActor
private final class StubConfigStore: ConfigProviding {
    struct WriteFailure: Error {}

    var config = AppConfig()
    var loadError: ConfigLoadError?
    let fileURL = URL(fileURLWithPath: "/tmp/browserer-tests/config.toml")
    var failWrites = false
    var failWith: ConfigLoadError?
    private(set) var writes = 0

    func addObserver(_ observer: @escaping @MainActor (AppConfig) -> Void) { observer(config) }
    func start() {}

    func update(_ change: (inout AppConfig) -> Void) throws {
        if let failWith { throw failWith }
        if failWrites { throw ConfigLoadError(message: "disk full") }
        change(&config)
        writes += 1
    }

    func appendRule(_ rule: RoutingRule) throws {
        try update { $0.rules.append(rule) }
    }
}

@MainActor
private final class StubBrowsers: BrowserProviding {
    var allTargets: [BrowserTarget]
    var targets: [BrowserTarget] { allTargets }

    init(_ targets: [BrowserTarget]) { self.allTargets = targets }
    func addChangeObserver(_ observer: @escaping @MainActor () -> Void) {}
    func start() {}
    func apply(_ settings: TargetSettings, extraBundleIDs: Set<String>) {}
}

private struct HostRuleEngine: RuleEvaluating {
    func route(_ link: InterceptedLink, config: AppConfig, targets: [BrowserTarget]) -> RouteDecision? {
        for rule in config.rules where rule.host == link.url.host() && (rule.sourceApp == nil || rule.sourceApp == link.sourceBundleID) {
            guard let target = targets.first(where: { $0.id == rule.target }) else { continue }
            return RouteDecision(target: target, url: link.url, rule: rule)
        }
        if link.url.host() == "zoom.us", let zoom = targets.first(where: { $0.kind == .nativeApp }) {
            return RouteDecision(target: zoom, url: URL(string: "zoommtg://join")!, rule: nil)
        }
        return nil
    }
}

private struct DropQuery: URLCleaning {
    func clean(_ url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.query = nil
        return components.url!
    }
}

@MainActor
@Suite("SettingsModel")
struct SettingsModelTests {
    let safari = BrowserTarget(bundleID: "com.apple.Safari", appName: "Safari", appURL: URL(fileURLWithPath: "/Applications/Safari.app"))
    let chrome = BrowserTarget(bundleID: "com.google.Chrome", appName: "Google Chrome", appURL: URL(fileURLWithPath: "/Applications/Google Chrome.app"))
    let zoom = BrowserTarget(bundleID: "us.zoom.xos", appName: "zoom.us", appURL: URL(fileURLWithPath: "/Applications/zoom.us.app"), kind: .nativeApp)

    private func makeModel() -> (SettingsModel, StubConfigStore, StubBrowsers) {
        let store = StubConfigStore()
        let browsers = StubBrowsers([safari, chrome, zoom])
        let model = SettingsModel(store: store, browsers: browsers, ruleEngine: HostRuleEngine(), cleaner: DropQuery())
        return (model, store, browsers)
    }

    @Test func editsGoThroughTheStore() {
        let (model, store, _) = makeModel()
        model.set(\.general.pickerPosition, .center)
        #expect(store.config.general.pickerPosition == .center)
        #expect(model.config.general.pickerPosition == .center)
        model.set(\.general.pickerPosition, .center)
        #expect(store.writes == 1)
    }

    @Test func writeErrorsAreSurfacedAndCleared() {
        let (model, store, _) = makeModel()
        store.failWrites = true
        #expect(!model.edit { $0.general.unshortenLinks = false })
        #expect(model.writeError == "Could not save config.toml: disk full")
        #expect(model.config.general.unshortenLinks)
        store.failWrites = false
        #expect(model.edit { $0.general.unshortenLinks = false })
        #expect(model.writeError == nil)
    }

    @Test func writesRefusedWhileTheFileIsInvalidExplainWhy() {
        let (model, store, _) = makeModel()
        let error = ConfigLoadError(message: "expected a value", line: 4)
        store.loadError = error
        store.failWith = error
        #expect(!model.edit { $0.general.unshortenLinks = false })
        #expect(model.writeError == "Fix the error in config.toml (line 4: expected a value) before changing settings here.")
        #expect(model.loadError == error)
    }

    @Test func picksUpExternalChanges() {
        let (model, store, browsers) = makeModel()
        store.config.rules = [RoutingRule(name: "r", host: "a.com", target: "com.apple.Safari")]
        store.loadError = ConfigLoadError(message: "bad", line: 2)
        model.configDidChange()
        #expect(model.config.rules.count == 1)
        #expect(model.loadError?.line == 2)

        browsers.allTargets = [chrome]
        model.targetsDidChange()
        #expect(model.targets == [chrome])
    }

    @Test func reorderingWritesTheFullOrder() {
        let (model, store, _) = makeModel()
        model.moveTargets(fromOffsets: [2], toOffset: 0)
        #expect(store.config.targets.order == [zoom.id, safari.id, chrome.id])
        #expect(model.targets.map(\.id) == [zoom.id, safari.id, chrome.id])
        model.moveTarget(zoom.id, by: 1)
        #expect(model.targets.map(\.id) == [safari.id, zoom.id, chrome.id])
        model.moveTarget(safari.id, by: -1)
        #expect(store.writes == 2)
    }

    @Test func hidingAndHotkeys() {
        let (model, store, _) = makeModel()
        model.setShown(false, for: chrome.id)
        #expect(!model.isShown(chrome.id))
        #expect(store.config.targets.hidden == [chrome.id])
        // Native apps are never in the picker, so they take no hotkeys either.
        #expect(model.shownTargets.map(\.id) == [safari.id])

        #expect(model.setHotkey("Z", for: safari.id))
        #expect(store.config.hotkeys[safari.id.rawValue] == "z")
        #expect(model.effectiveHotkeys[safari.id] == "z")
        #expect(!model.setHotkey("?", for: safari.id))
        #expect(store.config.hotkeys[safari.id.rawValue] == "z")
        #expect(model.setHotkey("", for: safari.id))
        #expect(store.config.hotkeys[safari.id.rawValue] == nil)
    }

    @Test func choosingTheDonutKeepsItsStartingBrowsers() {
        let (model, store, browsers) = makeModel()
        model.setPickerStyle(.donut)
        #expect(store.config.general.pickerStyle == .donut)
        #expect(store.config.targets.selected == [safari.id, chrome.id])
        #expect(!store.config.targets.onlySelected)

        // A browser installed later is offered, not added.
        let arc = BrowserTarget(bundleID: "company.thebrowser.Browser", appName: "Arc", appURL: URL(fileURLWithPath: "/Applications/Arc.app"))
        browsers.allTargets = [arc, safari, chrome, zoom]
        model.targetsDidChange()
        #expect(model.pickableTargets.map(\.id) == [arc.id, safari.id, chrome.id])
        #expect(model.shownTargets.map(\.id) == [safari.id, chrome.id])
        #expect(model.targets(for: .list).map(\.id) == [arc.id, safari.id, chrome.id])

        model.setShown(true, for: arc.id)
        #expect(model.shownTargets.map(\.id) == [arc.id, safari.id, chrome.id])
        // The list's hidden browsers are a separate choice.
        #expect(store.config.targets.hidden.isEmpty)
    }

    @Test func theLastSelectedBrowserStays() {
        let (model, store, _) = makeModel()
        model.setListShowsOnlySelected(true)
        #expect(store.config.targets.selected == [safari.id, chrome.id])
        model.setShown(false, for: safari.id)
        #expect(!model.canChangeShown(chrome.id))
        #expect(model.canChangeShown(safari.id))
        model.setShown(false, for: chrome.id)
        #expect(model.shownTargets.map(\.id) == [chrome.id])
    }

    @Test func removingOneProfileKeepsTheOthersOfItsBrowser() {
        let (model, store, browsers) = makeModel()
        let work = BrowserTarget(bundleID: chrome.bundleID, appName: chrome.appName, appURL: chrome.appURL, profile: BrowserProfile(id: "Profile 1", name: "Work"))
        let home = BrowserTarget(bundleID: chrome.bundleID, appName: chrome.appName, appURL: chrome.appURL, profile: BrowserProfile(id: "Default", name: "Home"))
        store.config.general.pickerStyle = .donut
        store.config.targets.selected = [safari.id, chrome.id, "org.example.gone"]
        browsers.allTargets = [safari, home, work]
        model.configDidChange()
        #expect(model.shownTargets == [safari, home, work])
        model.setShown(false, for: home.id)
        #expect(model.shownTargets == [safari, work])
        // Not installed at the moment, but still selected.
        #expect(store.config.targets.selected.contains("org.example.gone"))
    }

    @Test func appFoldersAreAbbreviatedAndUnique() {
        let (model, store, _) = makeModel()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        model.addAppFolder(home + "/Apps")
        model.addAppFolder(home + "/Apps")
        model.addAppFolder("/opt/apps")
        #expect(store.config.targets.appFolders == ["~/Apps", "/opt/apps"])
        model.removeAppFolder("~/Apps")
        #expect(store.config.targets.appFolders == ["/opt/apps"])
    }

    @Test func ruleListOperations() {
        let (model, store, _) = makeModel()
        model.addRule(RoutingRule(name: "A", host: "a.com", target: safari.id))
        model.addRule(RoutingRule(name: "B", host: "b.com", target: chrome.id))
        #expect(model.duplicateRule(at: 0) == 1)
        #expect(store.config.rules.map(\.name) == ["A", "A copy", "B"])
        #expect(model.moveRule(at: 2, by: -2) == 0)
        #expect(store.config.rules.map(\.name) == ["B", "A", "A copy"])
        model.replaceRule(at: 1, with: RoutingRule(name: "A2", host: "a.com", target: safari.id))
        model.deleteRules(at: [0, 2])
        #expect(store.config.rules.map(\.name) == ["A2"])
    }

    @Test func simulatorReportsRuleHandoffPickerAndInvalid() {
        let (model, _, _) = makeModel()
        model.addRule(RoutingRule(name: "Docs", host: "docs.example.com", target: chrome.id))

        guard case let .rule(rule, target, url) = model.simulate(" https://docs.example.com/a?utm_source=x ", sourceBundleID: nil) else {
            Issue.record("expected a rule match")
            return
        }
        #expect(rule.name == "Docs")
        #expect(target == chrome)
        #expect(url.absoluteString == "https://docs.example.com/a")

        #expect(model.simulate("https://zoom.us/j/1", sourceBundleID: "") == .handoff(target: zoom, url: URL(string: "zoommtg://join")!))
        #expect(model.simulate("https://other.example", sourceBundleID: nil) == .picker(url: URL(string: "https://other.example")!))
        #expect(model.simulate("not a url", sourceBundleID: nil) == .invalidURL)
        #expect(model.simulate("ftp://x.com", sourceBundleID: nil) == .invalidURL)
    }
}
