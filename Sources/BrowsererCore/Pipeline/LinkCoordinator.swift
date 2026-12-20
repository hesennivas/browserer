import Foundation
import os

/// The link pipeline: decides what happens to every link macOS hands to Browserer.
///
/// For each incoming link, in order:
/// 1. Duplicates of a URL received less than a second earlier are dropped (`BurstQueue.admit`).
/// 2. If `route` names a target, the link is opened there directly, without the picker.
/// 3. If the picker is already showing a link, the new one waits in the queue and the picker's
///    pending count is updated.
/// 4. Otherwise the picker is presented with the current targets, and if `unshorten_links` is on
///    and the URL is a known shortener, it is resolved asynchronously without delaying the picker.
///
/// When the user decides, the shown link is opened (or dropped) and the next waiting link, if any,
/// is presented. Everything runs synchronously on the main actor with no I/O: this is the hot path.
///
/// Losing focus is not a decision. If the browser a waiting burst just opened takes focus, the
/// picker keeps the shown link and takes focus back. Any other switch away (another app, a click
/// outside) drops a lone link, but pauses a burst: the picker hides with every link kept, and it
/// comes back from the menu bar's "Resume Pending Links" or with the next link that arrives.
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
    private let config: (any ConfigProviding)?
    private let resolver: (any ShortLinkResolving)?
    private let cleaner: any URLCleaning
    private let targetWaitTimeout: Duration
    private let schedule: Scheduler

    private let logger = Logger(subsystem: "com.hesennivas.browserer", category: "LinkCoordinator")
    private let signposter = OSSignposter(subsystem: "com.hesennivas.browserer", category: "Pipeline")

    public let history: RecentLinksStore

    /// The link the picker is showing (or was last asked to show), awaiting a decision.
    /// Held back during the initial target wait and retained while a burst is paused.
    public private(set) var current: InterceptedLink?

    /// True while `current` is held back until the first target list arrives.
    public private(set) var isAwaitingTargets = false

    /// Switching away mid-burst hides the picker without deciding any of its links.
    public private(set) var isPaused = false

    /// Several foreground opens can be in flight if the user makes quick selections.
    /// An already-frontmost browser can also take key focus without activating again.
    private var expectedActivations: Set<String> = []
    /// A single launch can take focus more than once while the same prompt is up.
    private var restoringFocusFrom: String?

    /// Links waiting behind `current`.
    public var pendingCount: Int { queue.count }

    /// Set once the provider has reported a change; from then on an empty list is final.
    private var providerHasReported = false
    /// Identifies the current wait so a timeout from an earlier wait is ignored.
    private var waitGeneration = 0
    /// In-flight short-link resolution task for the currently presented link.
    private var resolveTask: Task<Void, Never>?
    /// Link ID for which short-link resolution has already been started (avoids re-running on target refresh).
    private var startedResolveForLinkID: UUID?
    /// Active signpost interval from receipt/handle until `picker.present` returns.
    private var activePresentSignpost: OSSignpostIntervalState?

    public init(
        browsers: any BrowserProviding,
        launcher: any BrowserLaunching,
        picker: any PickerPresenting,
        queue: BurstQueue = BurstQueue(),
        history: RecentLinksStore,
        config: (any ConfigProviding)? = nil,
        resolver: (any ShortLinkResolving)? = nil,
        cleaner: any URLCleaning = URLCleaner(),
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
        self.cleaner = cleaner
        self.targetWaitTimeout = targetWaitTimeout
        self.schedule = schedule

        picker.onDecision = { [weak self] decision in
            self?.pickerDidDecide(decision)
        }
        browsers.addChangeObserver { [weak self] in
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
            beginPresentSignpost()
            show(link)
            return
        }

        queue.enqueue(link)
        if isPaused {
            resume()
        } else if isAwaitingTargets {
            // Not presented yet: the pending count goes out with the first `present`.
        } else if picker.isVisible {
            picker.updatePendingCount(queue.count)
        } else {
            // The picker lost the link it was showing without reporting a decision (it should not,
            // but the pipeline must never wedge). Show it again rather than queue links forever.
            beginPresentSignpost()
            show(shown)
        }
    }

    /// Resume from the menu or on the next link that needs a picker.
    public func resume() {
        guard isPaused, let current else { return }
        isPaused = false
        beginPresentSignpost()
        present(current)
    }

    /// Opens `link` in `target` and records it in the history. Also used to reopen recent links.
    /// Links opened in a private window are not recorded.
    public func open(_ link: InterceptedLink, in target: BrowserTarget, options: LaunchOptions = .default) {
        if !options.inBackground, !isPaused, current != nil || !queue.isEmpty {
            expectedActivations.insert(target.bundleID)
        }
        launcher.open(link.url, in: target, options: options)
        if !options.privateWindow {
            history.record(link, in: target)
        }
    }

    // MARK: - Private

    private func show(_ link: InterceptedLink) {
        cancelResolutionIfDifferent(from: link.id)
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
        endPresentSignpost(for: link)

        // Start short-link resolution only if the link is still shown (picker did not decide synchronously).
        if current?.id == link.id {
            startShortLinkResolutionIfNeeded(for: link)
        }
    }

    private func startShortLinkResolutionIfNeeded(for link: InterceptedLink) {
        guard startedResolveForLinkID != link.id else { return }
        guard let resolver else { return }
        let unshortenEnabled = config?.config.general.unshortenLinks ?? true
        guard unshortenEnabled, resolver.canResolve(link.url) else { return }

        startedResolveForLinkID = link.id
        let linkID = link.id
        let originalURL = link.url

        resolveTask?.cancel()
        resolveTask = Task { @MainActor [weak self] in
            let resolved = await resolver.resolve(originalURL)
            guard !Task.isCancelled, let self, let resolved else { return }
            guard !self.isAwaitingTargets, var shown = self.current, shown.id == linkID else { return }

            let shouldClean = self.config?.config.general.stripTrackingParams ?? true
            let finalURL = shouldClean ? self.cleaner.clean(resolved) : resolved
            shown.url = finalURL
            self.current = shown
            if !self.isPaused {
                self.picker.updateURL(finalURL, forLinkID: linkID)
            }
        }
    }

    private func cancelResolutionIfDifferent(from linkID: UUID?) {
        guard startedResolveForLinkID != linkID else { return }
        resolveTask?.cancel()
        resolveTask = nil
        startedResolveForLinkID = nil
    }

    private func beginPresentSignpost() {
        if let active = activePresentSignpost {
            signposter.endInterval("LinkToPicker", active)
        }
        let id = signposter.makeSignpostID()
        activePresentSignpost = signposter.beginInterval("LinkToPicker", id: id)
    }

    private func endPresentSignpost(for link: InterceptedLink) {
        guard let active = activePresentSignpost else { return }
        activePresentSignpost = nil
        signposter.endInterval("LinkToPicker", active)

        #if DEBUG
        let endToEndMs = Date().timeIntervalSince(link.receivedAt) * 1000.0
        logger.debug("Link receipt to picker visible: \(endToEndMs, format: .fixed(precision: 2), privacy: .public) ms")
        #endif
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
        guard !isAwaitingTargets, !isPaused, let link = current else { return }

        if case let .interrupted(bundleID) = decision {
            handleInterruption(frontmostBundleID: bundleID)
            return
        }

        restoringFocusFrom = nil
        current = nil
        cancelResolutionIfDifferent(from: nil)

        switch decision {
        case let .open(target, options):
            open(link, in: target, options: options)
        case let .openAlways(target, options):
            persistAlwaysRule(for: link, target: target)
            open(link, in: target, options: options)
        case .copied, .dismissed, .interrupted:
            break
        }

        if let next = queue.dequeue() {
            beginPresentSignpost()
            show(next)
        } else {
            expectedActivations.removeAll()
        }
    }

    private func handleInterruption(frontmostBundleID: String?) {
        if let bundleID = frontmostBundleID,
           restoringFocusFrom == bundleID || expectedActivations.remove(bundleID) != nil {
            restoringFocusFrom = bundleID
            // Leave the picker up without changing the queue or restarting resolution.
            return
        }

        picker.dismiss()
        restoringFocusFrom = nil
        expectedActivations.removeAll()
        if queue.isEmpty {
            current = nil
            cancelResolutionIfDifferent(from: nil)
        } else {
            isPaused = true
        }
    }

    private func persistAlwaysRule(for link: InterceptedLink, target: BrowserTarget) {
        guard let config else { return }
        guard let host = RuleEngine.normalizeHost(link.url.host(percentEncoded: false)) else {
            logger.notice("Skipping openAlways rule: URL has no host")
            return
        }
        let rule = RoutingRule(
            name: "\(host) -> \(target.displayName)",
            host: host,
            target: target.id
        )
        do {
            try config.appendRule(rule)
        } catch {
            logger.error("Failed to persist openAlways rule for \(host, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func targetsDidChange() {
        providerHasReported = true
        isAwaitingTargets = false
        guard !isPaused, let current else { return }
        // Either the held-back first link or a re-present of the shown one with fresh targets.
        present(current)
    }
}
