import Foundation

/// The link pipeline: decides what happens to every link macOS hands to Browserer.
///
/// For each incoming link, in order:
/// 1. Duplicates of a URL received less than a second earlier are dropped (`BurstQueue.admit`).
/// 2. If `route` names a target, the link is opened there directly, without the picker.
/// 3. If the picker is already showing a link, the new one waits in the queue and the picker's
///    pending count is updated.
/// 4. Otherwise the picker is presented with the current targets.
///
/// When the user decides, the shown link is opened (or dropped) and the next waiting link, if any,
/// is presented. Everything runs synchronously on the main actor with no I/O: this is the hot path.
@MainActor
public final class LinkCoordinator {
    /// Picks a target without asking the user, or returns nil to show the picker.
    public typealias Route = @MainActor (InterceptedLink) -> BrowserTarget?

    private let browsers: any BrowserProviding
    private let launcher: any BrowserLaunching
    private let picker: any PickerPresenting
    private var queue: BurstQueue
    private let route: Route

    public let history: RecentLinksStore

    /// The link the picker is showing (or was last asked to show), awaiting a decision.
    public private(set) var current: InterceptedLink?

    /// Links waiting behind `current`.
    public var pendingCount: Int { queue.count }

    public init(
        browsers: any BrowserProviding,
        launcher: any BrowserLaunching,
        picker: any PickerPresenting,
        queue: BurstQueue = BurstQueue(),
        history: RecentLinksStore,
        route: @escaping Route = { _ in nil }
    ) {
        self.browsers = browsers
        self.launcher = launcher
        self.picker = picker
        self.queue = queue
        self.history = history
        self.route = route

        picker.onDecision = { [weak self] decision in
            self?.pickerDidDecide(decision)
        }
        // Chain rather than replace, so another component may also observe target changes.
        let previousOnChange = browsers.onChange
        browsers.onChange = { [weak self] in
            previousOnChange?()
            self?.targetsDidChange()
        }
    }

    /// Entry point for every link received from macOS.
    public func handle(_ link: InterceptedLink) {
        guard queue.admit(link) else { return }

        if let target = route(link) {
            open(link, in: target)
            return
        }

        guard let shown = current else {
            show(link)
            return
        }

        queue.enqueue(link)
        if picker.isVisible {
            picker.updatePendingCount(queue.count)
        } else {
            // The picker lost the link it was showing without reporting a decision (it should not,
            // but the pipeline must never wedge). Show it again rather than queue links forever.
            show(shown)
        }
    }

    /// Opens `link` in `target` and records it in the history. Also used to reopen recent links.
    /// Links opened in a private window are not recorded.
    public func open(_ link: InterceptedLink, in target: BrowserTarget, options: LaunchOptions = .default) {
        launcher.open(link.url, in: target, options: options)
        if !options.privateWindow {
            history.record(link, in: target)
        }
    }

    // MARK: - Private

    private func show(_ link: InterceptedLink) {
        // Set before presenting: a picker may report its decision synchronously from `present`.
        current = link
        picker.present(link, targets: browsers.targets, pendingCount: queue.count)
    }

    private func pickerDidDecide(_ decision: PickerDecision) {
        guard let link = current else { return }
        current = nil

        switch decision {
        case let .open(target, options):
            open(link, in: target, options: options)
        case .copied, .dismissed:
            break
        }

        if let next = queue.dequeue() {
            show(next)
        }
    }

    private func targetsDidChange() {
        guard let current else { return }
        picker.present(current, targets: browsers.targets, pendingCount: queue.count)
    }
}
