import Foundation

// Seams between the link pipeline (LinkCoordinator) and the AppKit components that feed and serve it.
// The coordinator depends only on these protocols, so it can be unit tested with fakes and the
// concrete AppKit implementations can evolve independently.

/// What the picker reports back when the user acts on the link it shows.
public enum PickerDecision: Hashable, Sendable {
    /// Open the shown link in `target`.
    case open(BrowserTarget, LaunchOptions)
    /// Open the shown link in `target` and remember the choice as a rule for the link's host
    /// ("Always open here", Cmd+Enter).
    case openAlways(BrowserTarget, LaunchOptions)
    /// The clean URL was copied to the pasteboard; the link is done.
    case copied
    /// Escape explicitly skips just this link.
    case dismissed
    /// The panel lost focus. An outside click is unambiguously user-initiated, so it
    /// passes nil even if the user clicked the browser we just opened.
    case interrupted(frontmostBundleID: String?)
}

/// Receives URLs from macOS (`kAEGetURL`, opened HTML files) and reports them with their source app.
@MainActor
public protocol LinkIntercepting: AnyObject {
    /// Whether received URLs go through the `URLCleaning` step (`strip_tracking_params`).
    var cleansURLs: Bool { get set }
    /// Installs the Apple Event handlers. Call from `applicationWillFinishLaunching` so the URL
    /// that cold-launched the app is not missed.
    func install(handler: @escaping @MainActor (InterceptedLink) -> Void)
}

/// In-memory list of launch targets, kept fresh in the background. Reading `targets` never touches disk.
@MainActor
public protocol BrowserProviding: AnyObject {
    /// Targets for the picker, in the user's order: the selected ones, or all but the hidden ones.
    var targets: [BrowserTarget] { get }
    /// Every discovered target, hidden ones included, in the user's order (for Settings and rules).
    var allTargets: [BrowserTarget] { get }
    /// Registers `observer`, called on the main actor after `targets` or `allTargets` changed.
    /// Observers stay registered for the provider's lifetime: capture owners weakly.
    func addChangeObserver(_ observer: @escaping @MainActor () -> Void)
    /// Performs the initial scan and starts watching for installs, removals and profile changes.
    func start()
    /// Applies the `[targets]` table (order, selection, extra app folders, browser profiles) as
    /// the picker in use reads it (`AppConfig.pickerTargets`).
    /// `extraBundleIDs` are apps that rules target by bundle id: they are looked up and kept in
    /// `allTargets` (never in `targets` unless they are browsers). Cheap when unchanged.
    func apply(_ settings: TargetSettings, extraBundleIDs: Set<String>)
}

/// Opens a URL in a target.
@MainActor
public protocol BrowserLaunching: AnyObject {
    func open(_ url: URL, in target: BrowserTarget, options: LaunchOptions)
}

/// Picker settings that come from `config.toml`.
public struct PickerSettings: Hashable, Sendable {
    public var style: LinkPickerStyle
    public var position: PickerPosition
    /// User-assigned hotkeys; targets without one are auto-assigned.
    public var hotkeys: [TargetID: Character]

    public init(style: LinkPickerStyle = .list, position: PickerPosition = .cursor, hotkeys: [TargetID: Character] = [:]) {
        self.style = style
        self.position = position
        self.hotkeys = hotkeys
    }
}

/// The picker UI.
@MainActor
public protocol PickerPresenting: AnyObject {
    /// A choice ends the presentation. On interruption, restore focus only if the
    /// coordinator leaves the presentation active (does not call `dismiss`).
    var onDecision: (@MainActor (PickerDecision) -> Void)? { get set }
    var isVisible: Bool { get }
    /// Allocates and lays out the panel off-screen so the first `present` is a single frame.
    func prewarm()
    /// Shows `link` (or replaces the shown link) with `targets` to choose from.
    /// `pendingCount` is the number of further links waiting behind it.
    /// Replacing a shown link must not report a decision for the replaced one: the coordinator
    /// re-presents the same link this way when the target list changes.
    func present(_ link: InterceptedLink, targets: [BrowserTarget], pendingCount: Int)
    func updatePendingCount(_ count: Int)
    /// Replaces the URL shown for the link with `linkID` (for example once a short link resolved).
    /// Ignored when that link is no longer shown.
    func updateURL(_ url: URL, forLinkID linkID: UUID)
    func apply(_ settings: PickerSettings)
    func dismiss()
}

/// Normalizes a URL and strips tracking parameters. Pure and fast: runs on the hot path.
public protocol URLCleaning: Sendable {
    func clean(_ url: URL) -> URL
}

// MARK: - Wave 2: configuration, rules, short links

/// Why `config.toml` could not be loaded. The last good configuration stays in effect.
public struct ConfigLoadError: Error, Hashable, Sendable, CustomStringConvertible {
    public let message: String
    /// 1-based line in the file, when known.
    public let line: Int?

    public init(message: String, line: Int? = nil) {
        self.message = message
        self.line = line
    }

    public var description: String {
        guard let line else { return message }
        return "line \(line): \(message)"
    }
}

/// Owns `~/.config/browserer/config.toml`: loads it, reloads it when it changes on disk, and writes
/// changes made in the app back to it.
@MainActor
public protocol ConfigProviding: AnyObject {
    /// The configuration in effect. Never touches disk.
    var config: AppConfig { get }
    /// Set while the file on disk is invalid; `config` then keeps the last good value.
    var loadError: ConfigLoadError? { get }
    var fileURL: URL { get }
    /// Calls `observer` now and after every change of `config` or `loadError`, on the main actor.
    func addObserver(_ observer: @escaping @MainActor (AppConfig) -> Void)
    /// Loads the file (creating a commented default one if missing) and starts watching it.
    func start()
    /// Applies `change` and rewrites the whole file in canonical form.
    /// Throws `loadError` while the file on disk is invalid, so the user's edits are never overwritten.
    func update(_ change: (inout AppConfig) -> Void) throws
    /// Appends one `[[rules]]` entry to the end of the file without reformatting the rest,
    /// so the user's comments and layout survive. Throws `loadError` while the file is invalid.
    func appendRule(_ rule: RoutingRule) throws
}

/// The result of routing a link without asking the user.
public struct RouteDecision: Hashable, Sendable {
    public let target: BrowserTarget
    /// The URL to open, which a native-app hand-off may rewrite (e.g. a Zoom join link).
    public let url: URL
    /// The user rule that matched; nil for a built-in native-app hand-off.
    public let rule: RoutingRule?

    public init(target: BrowserTarget, url: URL, rule: RoutingRule?) {
        self.target = target
        self.url = url
        self.rule = rule
    }
}

/// Evaluates rules (and native-app hand-offs) for a link. Pure and fast: runs on the hot path.
public protocol RuleEvaluating: Sendable {
    /// Returns where `link` should open without the picker, or nil to show the picker.
    /// Returns nil when `config.general.forcePickerModifier` is in `link.heldModifiers`.
    /// A rule whose target is not in `targets` (not installed) does not match.
    /// `targets` is every known target, hidden ones and native hand-off apps included.
    func route(_ link: InterceptedLink, config: AppConfig, targets: [BrowserTarget]) -> RouteDecision?
}

/// Expands known short links and redirect wrappers without blocking the hot path.
public protocol ShortLinkResolving: Sendable {
    /// Cheap synchronous check: is this a known shortener or redirect wrapper?
    func canResolve(_ url: URL) -> Bool
    /// Returns the destination, or the last validated redirect if the 800 ms budget expires.
    /// Returns nil on failure, a refused redirect, or no validated redirect.
    func resolve(_ url: URL) async -> URL?
}
