import Foundation

// Seams between the link pipeline (LinkCoordinator) and the AppKit components that feed and serve it.
// The coordinator depends only on these protocols, so it can be unit tested with fakes and the
// concrete AppKit implementations can evolve independently.

/// What the picker reports back when the user acts on the link it shows.
public enum PickerDecision: Hashable, Sendable {
    /// Open the shown link in `target`.
    case open(BrowserTarget, LaunchOptions)
    /// The clean URL was copied to the pasteboard; the link is done.
    case copied
    /// Esc or click outside: the link is dropped.
    case dismissed
}

/// Receives URLs from macOS (`kAEGetURL`, opened HTML files) and reports them with their source app.
@MainActor
public protocol LinkIntercepting: AnyObject {
    /// Installs the Apple Event handlers. Call from `applicationWillFinishLaunching` so the URL
    /// that cold-launched the app is not missed.
    func install(handler: @escaping @MainActor (InterceptedLink) -> Void)
}

/// In-memory list of launch targets, kept fresh in the background. Reading `targets` never touches disk.
@MainActor
public protocol BrowserProviding: AnyObject {
    var targets: [BrowserTarget] { get }
    /// Called on the main actor after `targets` changed.
    var onChange: (@MainActor () -> Void)? { get set }
    /// Performs the initial scan and starts watching for installs, removals and profile changes.
    func start()
}

/// Opens a URL in a target.
@MainActor
public protocol BrowserLaunching: AnyObject {
    func open(_ url: URL, in target: BrowserTarget, options: LaunchOptions)
}

/// The picker UI.
@MainActor
public protocol PickerPresenting: AnyObject {
    /// Called once per presented link with what the user chose.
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
    func dismiss()
}

/// Normalizes a URL and strips tracking parameters. Pure and fast: runs on the hot path.
public protocol URLCleaning: Sendable {
    func clean(_ url: URL) -> URL
}
