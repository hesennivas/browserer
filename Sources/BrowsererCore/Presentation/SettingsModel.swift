import Foundation
import Observation

/// What the routing simulator in Settings reports for a URL.
public enum RoutingSimulation: Hashable, Sendable {
    /// The text is not an http(s) URL.
    case invalidURL
    /// No rule or hand-off applies: the picker is shown.
    case picker(url: URL)
    /// A user rule matched.
    case rule(RoutingRule, target: BrowserTarget, url: URL)
    /// A built-in native-app hand-off applies.
    case handoff(target: BrowserTarget, url: URL)
}

public enum ConfigErrorText {
    /// Menu item title for a config file that failed to load, e.g.
    /// `config.toml has an error: line 3: expected a value`. Long messages are truncated.
    public static func menuTitle(for error: ConfigLoadError, maxLength: Int = 72) -> String {
        let title = "config.toml has an error: \(error.description)"
        guard title.count > maxLength, maxLength > 3 else { return title }
        return String(title.prefix(maxLength - 3)) + "..."
    }
}

/// State and actions behind the Settings window. Reads the configuration and the target list,
/// writes every change through `ConfigProviding.update`, and surfaces write errors.
///
/// It does not register with the config store itself (observers cannot be removed): its owner
/// forwards changes with `configDidChange()` and `targetsDidChange()` while it is alive.
@MainActor
@Observable
public final class SettingsModel {
    public private(set) var config: AppConfig
    public private(set) var loadError: ConfigLoadError?
    /// The last failed write, cleared by the next successful one.
    public private(set) var writeError: String?
    /// Every known target, hidden ones included, in the configured order.
    public private(set) var targets: [BrowserTarget] = []
    /// Browsers whose profiles macOS refused to read, by name: they need access in Files & Folders.
    public private(set) var blockedProfileApps: [String] = []

    @ObservationIgnored public let fileURL: URL
    @ObservationIgnored private let store: any ConfigProviding
    @ObservationIgnored private let browsers: any BrowserProviding
    @ObservationIgnored private let ruleEngine: any RuleEvaluating
    @ObservationIgnored private let cleaner: (any URLCleaning)?

    public init(
        store: any ConfigProviding,
        browsers: any BrowserProviding,
        ruleEngine: any RuleEvaluating,
        cleaner: (any URLCleaning)? = nil
    ) {
        self.store = store
        self.browsers = browsers
        self.ruleEngine = ruleEngine
        self.cleaner = cleaner
        self.fileURL = store.fileURL
        self.config = store.config
        self.loadError = store.loadError
        self.targets = TargetListEditing.ordered(browsers.allTargets, by: store.config.targets.order)
    }

    // MARK: - Updates from outside

    public func configDidChange() {
        if config != store.config { config = store.config }
        if loadError != store.loadError { loadError = store.loadError }
        refreshTargets()
    }

    public func targetsDidChange() {
        refreshTargets()
    }

    public func profileAccessDidChange(blockedApps: [String]) {
        if blockedApps != blockedProfileApps { blockedProfileApps = blockedApps }
    }

    private func refreshTargets() {
        let ordered = TargetListEditing.ordered(browsers.allTargets, by: config.targets.order)
        if ordered != targets { targets = ordered }
    }

    // MARK: - Editing

    /// Applies `change` through the store. Returns false and sets `writeError` when it fails.
    @discardableResult
    public func edit(_ change: (inout AppConfig) -> Void) -> Bool {
        do {
            try store.update(change)
            writeError = nil
            configDidChange()
            return true
        } catch let error as ConfigLoadError where error == store.loadError {
            // The store refuses writes while the file on disk is invalid, so they cannot clobber it.
            writeError = "Fix the error in config.toml (\(error.description)) before changing settings here."
            configDidChange()
            return false
        } catch {
            writeError = "Could not save config.toml: \(Self.describe(error))"
            return false
        }
    }

    public func set<Value: Equatable>(_ keyPath: WritableKeyPath<AppConfig, Value>, _ value: Value) {
        guard config[keyPath: keyPath] != value else { return }
        edit { $0[keyPath: keyPath] = value }
    }

    public func dismissWriteError() {
        writeError = nil
    }

    // MARK: - Targets

    /// Whether the picker offers only what the user selected: always with the donut, by choice
    /// with the list.
    public var picksFromSelection: Bool { config.pickerTargets.onlySelected }

    public func isShown(_ id: TargetID) -> Bool {
        shownTargets.contains { $0.id == id }
    }

    /// The last browser shown stays: an empty selection means "not chosen yet", and an empty
    /// picker could not open anything.
    public func canChangeShown(_ id: TargetID) -> Bool {
        !picksFromSelection || shownTargets.count > 1 || !isShown(id)
    }

    /// Adds a browser to the picker in use, or takes it out.
    public func setShown(_ shown: Bool, for id: TargetID) {
        guard picksFromSelection else {
            set(\.targets.hidden, TargetListEditing.settingHidden(!shown, for: id, in: config.targets.hidden))
            return
        }
        guard shown || canChangeShown(id) else { return }
        let updated = TargetListEditing.settingSelected(
            shown, for: id, current: shownTargets.map(\.id), selected: config.targets.selected, known: targets.map(\.id)
        )
        set(\.targets.selected, updated)
    }

    /// Switches the picker's style, keeping the browsers the donut starts with as the selection so
    /// that installing another one later does not change them.
    public func setPickerStyle(_ style: LinkPickerStyle) {
        guard style != config.general.pickerStyle else { return }
        edit {
            $0.general.pickerStyle = style
            self.keepStartingSelection(in: &$0)
        }
    }

    /// Whether the list shows only the selected browsers or every one that is not hidden.
    public func setListShowsOnlySelected(_ onlySelected: Bool) {
        guard onlySelected != config.targets.onlySelected else { return }
        edit {
            $0.targets.onlySelected = onlySelected
            self.keepStartingSelection(in: &$0)
        }
    }

    private func keepStartingSelection(in config: inout AppConfig) {
        guard config.pickerTargets.onlySelected, config.targets.selected.isEmpty else { return }
        config.targets.selected = TargetOrdering.pickerTargets(in: targets, settings: config.pickerTargets).map(\.id)
    }

    /// The browsers that can be in the picker, shown or not, in order.
    public var pickableTargets: [BrowserTarget] {
        targets.filter { $0.kind == .browser }
    }

    /// Moves targets like SwiftUI's `onMove` and writes the full resulting order.
    public func moveTargets(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        let ids = TargetListEditing.moving(targets.map(\.id), fromOffsets: offsets, toOffset: destination)
        set(\.targets.order, ids)
    }

    /// Moves one target up (negative) or down (positive) by `delta` places.
    public func moveTarget(_ id: TargetID, by delta: Int) {
        guard let index = targets.firstIndex(where: { $0.id == id }) else { return }
        let destination = max(0, min(targets.count - 1, index + delta))
        guard destination != index else { return }
        moveTargets(fromOffsets: IndexSet(integer: index), toOffset: destination > index ? destination + 1 : destination)
    }

    /// Targets the picker shows, in order.
    public var shownTargets: [BrowserTarget] { targets(for: config.general.pickerStyle) }

    /// Targets the picker would show in `style`, for previewing it.
    public func targets(for style: LinkPickerStyle) -> [BrowserTarget] {
        var config = config
        config.general.pickerStyle = style
        return TargetOrdering.pickerTargets(in: targets, settings: config.pickerTargets)
    }

    public var hotkeyIssues: [TargetID: TargetListEditing.HotkeyIssue] {
        TargetListEditing.hotkeyIssues(hotkeys: config.hotkeys, shown: shownTargets)
    }

    public var effectiveHotkeys: [TargetID: Character] {
        TargetListEditing.effectiveHotkeys(hotkeys: config.hotkeys, shown: shownTargets)
    }

    public func configuredHotkey(for id: TargetID) -> String {
        config.hotkeys[id.rawValue] ?? ""
    }

    /// Sets (or with an empty `text`, clears) the hotkey of `id`. Returns false, writing nothing,
    /// when `text` is not a single letter or digit 1-9.
    @discardableResult
    public func setHotkey(_ text: String, for id: TargetID) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            if config.hotkeys[id.rawValue] != nil {
                edit { $0.hotkeys[id.rawValue] = nil }
            }
            return true
        }
        guard let key = TargetListEditing.normalizedHotkey(trimmed) else { return false }
        set(\.hotkeys[id.rawValue], String(key))
        return true
    }

    public func addAppFolder(_ path: String) {
        let display = Self.abbreviatingHome(path)
        guard !config.targets.appFolders.contains(display) else { return }
        edit { $0.targets.appFolders.append(display) }
    }

    public func removeAppFolder(_ path: String) {
        edit { $0.targets.appFolders.removeAll { $0 == path } }
    }

    // MARK: - Rules

    public func target(for id: TargetID) -> BrowserTarget? {
        targets.first { $0.id == id }
    }

    public func addRule(_ rule: RoutingRule) {
        edit { $0.rules.append(rule) }
    }

    public func replaceRule(at index: Int, with rule: RoutingRule) {
        guard config.rules.indices.contains(index) else { return }
        edit { $0.rules[index] = rule }
    }

    public func deleteRules(at offsets: IndexSet) {
        let valid = offsets.filter { config.rules.indices.contains($0) }
        guard !valid.isEmpty else { return }
        edit { config in
            for index in valid.sorted(by: >) { config.rules.remove(at: index) }
        }
    }

    /// Inserts a copy of the rule at `index` right after it and returns the copy's index.
    @discardableResult
    public func duplicateRule(at index: Int) -> Int? {
        guard config.rules.indices.contains(index) else { return nil }
        var copy = config.rules[index]
        copy.name = RuleListEditing.copyName(for: copy.name, existing: config.rules)
        guard edit({ $0.rules.insert(copy, at: index + 1) }) else { return nil }
        return index + 1
    }

    /// Moves the rule at `index` by `delta` places (rules are tried in order). Returns its new index.
    @discardableResult
    public func moveRule(at index: Int, by delta: Int) -> Int? {
        guard config.rules.indices.contains(index) else { return nil }
        let destination = max(0, min(config.rules.count - 1, index + delta))
        guard destination != index else { return index }
        guard edit({ $0.rules.insert($0.rules.remove(at: index), at: destination) }) else { return nil }
        return destination
    }

    // MARK: - Simulator

    /// Where a link to `text` from `sourceBundleID` would open, using the live rule engine.
    public func simulate(_ text: String, sourceBundleID: String?) -> RoutingSimulation {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmed), let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https", parsed.host() != nil
        else { return .invalidURL }

        let url = config.general.stripTrackingParams ? (cleaner?.clean(parsed) ?? parsed) : parsed
        let source = sourceBundleID.flatMap { $0.isEmpty ? nil : $0 }
        let link = InterceptedLink(url: url, originalURL: parsed, sourceBundleID: source)
        guard let decision = ruleEngine.route(link, config: config, targets: browsers.allTargets) else {
            return .picker(url: url)
        }
        if let rule = decision.rule {
            return .rule(rule, target: decision.target, url: decision.url)
        }
        return .handoff(target: decision.target, url: decision.url)
    }

    // MARK: - Helpers

    static func abbreviatingHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private static func describe(_ error: any Error) -> String {
        if let error = error as? ConfigLoadError { return error.description }
        return (error as NSError).localizedDescription
    }
}
