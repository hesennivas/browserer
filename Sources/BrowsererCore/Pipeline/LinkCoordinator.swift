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
///
/// On cold launch the browser list is scanned in the background, so the first link can arrive
/// before any target is known. Rather than flash an empty picker, the coordinator holds that link
/// until the provider first reports a change, or until `targetWaitTimeout` passes, and then
/// presents it with whatever targets exist. Once the provider has reported, links never wait.
@MainActor
public final class LinkCoordinator {
    /// Picks a target (and possibly a rewritten URL) without asking the user, or returns nil to
    /// show the picker.
    public typealias Route = @MainActor (InterceptedLink) -> RouteDecision?
    /// Runs `work` on the main actor after `delay`.
    public typealias Scheduler = @MainActor (_ delay: Duration, _ work: @escaping @MainActor () -> Void) -> Void

    public static let defaultTargetWaitTimeout: Duration = .milliseconds(150)

    /// Schedules on the main run loop through a main-actor task.
    public static let mainScheduler: Scheduler = { delay, work in
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            work()
        }
    }

    private let browsers: any BrowserProviding
    private let launcher: any BrowserLaunching
    private let picker: any PickerPresenting
    private var queue: BurstQueue
    private let route: Route
    /// Wave 2 (2A): `.openAlways` appends a rule here; `unshorten_links` is read from it.
    private let config: (any ConfigProviding)?
    /// Wave 2 (2A): resolves the shown link's short URL in the background and updates the picker.
    private let resolver: (any ShortLinkResolving)?
    private let targetWaitTimeout: Duration
    private let schedule: Scheduler

    public let history: RecentLinksStore

    /// The link the picker is showing (or was last asked to show), awaiting a decision.
    /// While `isAwaitingTargets` it is held back and not yet presented.
    public private(set) var current: InterceptedLink?

    /// True while `current` is held back until the first target list arrives.
    public private(set) var isAwaitingTargets = false

    /// Links waiting behind `current`.
    public var pendingCount: Int { queue.count }

    /// Set once the provider has reported a change; from then on an empty list is final.
    private var providerHasReported = false
    /// Identifies the current wait so a timeout from an earlier wait is ignored.
    private var waitGeneration = 0

    public init(
        browsers: any BrowserProviding,
        launcher: any BrowserLaunching,
        picker: any PickerPresenting,
        queue: BurstQueue = BurstQueue(),
        history: RecentLinksStore,
        config: (any ConfigProviding)? = nil,
        resolver: (any ShortLinkResolving)? = nil,
        route: @escaping Route = { _ in nil },
        targetWaitTimeout: Duration = defaultTargetWaitTimeout,
        schedule: @escaping Scheduler = mainScheduler
    ) {
        self.browsers = browsers
        self.launcher = launcher
        self.picker = picker
        self.queue = queue
        self.history = history
        self.route = route
        self.config = config
        self.resolver = resolver
        self.targetWaitTimeout = targetWaitTimeout
        self.schedule = schedule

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

        if let decision = route(link) {
            var routed = link
            routed.url = decision.url
            open(routed, in: decision.target)
            return
        }

        guard let shown = current else {
            show(link)
            return
        }

        queue.enqueue(link)
        if isAwaitingTargets {
            // Not presented yet: the pending count goes out with the first `present`.
        } else if picker.isVisible {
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
        if browsers.targets.isEmpty, !providerHasReported, targetWaitTimeout > .zero {
            awaitTargets()
        } else {
            present(link)
        }
    }

    private func present(_ link: InterceptedLink) {
        picker.present(link, targets: browsers.targets, pendingCount: queue.count)
    }

    private func awaitTargets() {
        isAwaitingTargets = true
        waitGeneration += 1
        let generation = waitGeneration
        schedule(targetWaitTimeout) { [weak self] in
            self?.targetWaitDidExpire(generation)
        }
    }

    private func targetWaitDidExpire(_ generation: Int) {
        guard isAwaitingTargets, generation == waitGeneration, let current else { return }
        isAwaitingTargets = false
        present(current)
    }

    private func pickerDidDecide(_ decision: PickerDecision) {
        // A link that is still held back has not been shown, so no decision can be about it.
        guard !isAwaitingTargets, let link = current else { return }
        current = nil

        switch decision {
        case let .open(target, options), let .openAlways(target, options):
            // Wave 2 (2A): persist a rule for `.openAlways` before opening.
            open(link, in: target, options: options)
        case .copied, .dismissed:
            break
        }

        if let next = queue.dequeue() {
            show(next)
        }
    }

    private func targetsDidChange() {
        providerHasReported = true
        isAwaitingTargets = false
        guard let current else { return }
        // Either the held-back first link or a re-present of the shown one with fresh targets.
        present(current)
    }
}
