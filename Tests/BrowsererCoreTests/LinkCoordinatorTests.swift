import Foundation
import Testing
@testable import BrowsererCore

// MARK: - Fakes

@MainActor
private final class FakeBrowsers: BrowserProviding {
    var targets: [BrowserTarget]
    var allTargets: [BrowserTarget] { targets }
    private var observers: [@MainActor () -> Void] = []
    private(set) var started = false

    init(_ targets: [BrowserTarget]) { self.targets = targets }

    func start() { started = true }
    func apply(_ settings: TargetSettings, extraBundleIDs: Set<String>) {}
    func addChangeObserver(_ observer: @escaping @MainActor () -> Void) { observers.append(observer) }

    func replaceTargets(_ newTargets: [BrowserTarget]) {
        targets = newTargets
        for observer in observers { observer() }
    }
}

@MainActor
private final class FakeLauncher: BrowserLaunching {
    struct Launch: Equatable {
        let url: URL
        let target: BrowserTarget
        let options: LaunchOptions
    }

    private(set) var launches: [Launch] = []

    func open(_ url: URL, in target: BrowserTarget, options: LaunchOptions) {
        launches.append(Launch(url: url, target: target, options: options))
    }
}

@MainActor
private final class FakePicker: PickerPresenting {
    struct Presentation: Equatable {
        let link: InterceptedLink
        let targets: [BrowserTarget]
        let pendingCount: Int
    }

    struct URLUpdate: Equatable {
        let url: URL
        let linkID: UUID
    }

    var onDecision: (@MainActor (PickerDecision) -> Void)?
    var isVisible = false
    private(set) var presentations: [Presentation] = []
    private(set) var pendingUpdates: [Int] = []
    private(set) var urlUpdates: [URLUpdate] = []
    private(set) var prewarmed = false

    var shownLink: InterceptedLink? { isVisible ? presentations.last?.link : nil }

    func prewarm() { prewarmed = true }

    func present(_ link: InterceptedLink, targets: [BrowserTarget], pendingCount: Int) {
        presentations.append(Presentation(link: link, targets: targets, pendingCount: pendingCount))
        isVisible = true
    }

    func updatePendingCount(_ count: Int) { pendingUpdates.append(count) }

    func updateURL(_ url: URL, forLinkID linkID: UUID) {
        urlUpdates.append(URLUpdate(url: url, linkID: linkID))
    }

    func apply(_ settings: PickerSettings) {}

    func dismiss() { isVisible = false }

    /// Choices hide the panel. Focus loss lets the coordinator decide whether to hide it.
    func decide(_ decision: PickerDecision) {
        if case .interrupted = decision {
            onDecision?(decision)
            return
        }
        dismiss()
        onDecision?(decision)
    }
}

/// Mirrors the placeholder in `Composition`: reports `.dismissed` from inside `present`.
@MainActor
private final class ImmediatelyDismissingPicker: PickerPresenting {
    var onDecision: (@MainActor (PickerDecision) -> Void)?
    var isVisible: Bool { false }
    private(set) var presented: [InterceptedLink] = []
    func prewarm() {}
    func present(_ link: InterceptedLink, targets: [BrowserTarget], pendingCount: Int) {
        presented.append(link)
        onDecision?(.dismissed)
    }
    func updatePendingCount(_ count: Int) {}
    func updateURL(_ url: URL, forLinkID linkID: UUID) {}
    func apply(_ settings: PickerSettings) {}
    func dismiss() {}
}

/// Captures scheduled work so tests decide when a timeout fires.
@MainActor
private final class ManualScheduler {
    private(set) var delays: [Duration] = []
    private var pending: [@MainActor () -> Void] = []

    var schedule: LinkCoordinator.Scheduler {
        { [unowned self] delay, work in
            self.delays.append(delay)
            self.pending.append(work)
        }
    }

    var pendingCount: Int { pending.count }

    func fireAll() {
        let work = pending
        pending = []
        work.forEach { $0() }
    }
}

// MARK: - Fixtures

private let t0 = Date(timeIntervalSinceReferenceDate: 2_000_000)

private func target(_ bundleID: String) -> BrowserTarget {
    BrowserTarget(bundleID: bundleID, appName: bundleID, appURL: URL(fileURLWithPath: "/Applications/\(bundleID).app"))
}

private let safari = target("com.apple.Safari")
private let chrome = target("com.google.Chrome")
private let firefox = target("org.mozilla.firefox")

/// Links spaced 5 s apart by default so they never trip the duplicate filter.
private func link(_ path: String, at offset: TimeInterval) -> InterceptedLink {
    InterceptedLink(url: URL(string: "https://example.com/\(path)")!, receivedAt: t0.addingTimeInterval(offset))
}

@MainActor
private struct Harness {
    let browsers: FakeBrowsers
    let launcher = FakeLauncher()
    let picker = FakePicker()
    let history = RecentLinksStore()
    let scheduler = ManualScheduler()
    let coordinator: LinkCoordinator

    init(
        targets: [BrowserTarget] = [safari, chrome],
        targetWaitTimeout: Duration = LinkCoordinator.defaultTargetWaitTimeout,
        route: @escaping LinkCoordinator.Route = { _ in nil }
    ) {
        browsers = FakeBrowsers(targets)
        coordinator = LinkCoordinator(
            browsers: browsers, launcher: launcher, picker: picker, history: history, route: route,
            targetWaitTimeout: targetWaitTimeout, schedule: scheduler.schedule
        )
    }
}

// MARK: - Tests

@Suite("LinkCoordinator")
@MainActor
struct LinkCoordinatorTests {
    @Test func presentsFirstLinkWithCurrentTargets() {
        let h = Harness()
        let a = link("a", at: 0)
        h.coordinator.handle(a)

        #expect(h.picker.presentations == [.init(link: a, targets: [safari, chrome], pendingCount: 0)])
        #expect(h.coordinator.current == a)
        #expect(h.launcher.launches.isEmpty)
    }

    @Test func queuesWhileVisibleAndUpdatesPendingCount() {
        let h = Harness()
        h.coordinator.handle(link("a", at: 0))
        h.coordinator.handle(link("b", at: 5))
        h.coordinator.handle(link("c", at: 10))

        #expect(h.picker.presentations.count == 1)
        #expect(h.picker.pendingUpdates == [1, 2])
        #expect(h.coordinator.pendingCount == 2)
    }

    @Test func drainsQueueInOrderWithPendingCounts() {
        let h = Harness()
        let (a, b, c) = (link("a", at: 0), link("b", at: 5), link("c", at: 10))
        for l in [a, b, c] { h.coordinator.handle(l) }

        h.picker.decide(.open(chrome, .default))
        #expect(h.picker.shownLink == b)
        #expect(h.picker.presentations.last?.pendingCount == 1)

        h.picker.decide(.dismissed)
        #expect(h.picker.shownLink == c)
        #expect(h.picker.presentations.last?.pendingCount == 0)

        h.picker.decide(.copied)
        #expect(!h.picker.isVisible)
        #expect(h.coordinator.current == nil)
        #expect(h.picker.presentations.map(\.link) == [a, b, c])
        #expect(h.launcher.launches == [.init(url: a.url, target: chrome, options: .default)])
    }

    @Test func foregroundActivationKeepsEveryPromptIncludingTheLast() {
        let h = Harness()
        let burst = (1...5).map { link("burst\($0)", at: Double($0) * 0.2) }
        for item in burst { h.coordinator.handle(item) }

        for (index, item) in burst.enumerated() {
            #expect(h.picker.shownLink == item)
            #expect(h.coordinator.pendingCount == 4 - index)
            h.picker.decide(.open(safari, .default))
            if index < 4 {
                h.picker.decide(.interrupted(frontmostBundleID: safari.bundleID))
                h.picker.decide(.interrupted(frontmostBundleID: safari.bundleID))
                #expect(h.picker.presentations.last?.pendingCount == 3 - index)
                #expect(h.picker.presentations.last?.link == burst[index + 1])
            }
        }
        #expect(h.launcher.launches.map(\.url) == burst.map(\.url))
        #expect(h.history.entries.map(\.url) == burst.reversed().map(\.url))
        #expect(h.picker.presentations.map(\.link) == burst)
        #expect(h.coordinator.current == nil)
        #expect(!h.picker.isVisible)
    }

    @Test func switchingAwayPausesUntilResumeAndEscapeStillSkipsOne() {
        let h = Harness()
        let (a, b, c) = (link("a", at: 0), link("b", at: 1), link("c", at: 2))
        for item in [a, b, c] { h.coordinator.handle(item) }
        h.picker.decide(.open(safari, .default))
        h.picker.decide(.interrupted(frontmostBundleID: firefox.bundleID))
        h.browsers.replaceTargets([chrome])
        #expect(!h.picker.isVisible)
        #expect(h.coordinator.isPaused)
        #expect(h.coordinator.current == b)
        #expect(h.coordinator.pendingCount == 1)

        h.coordinator.resume()
        #expect(h.picker.presentations.last == .init(link: b, targets: [chrome], pendingCount: 1))
        h.picker.decide(.dismissed)
        #expect(h.picker.shownLink == c)
        h.picker.decide(.interrupted(frontmostBundleID: safari.bundleID))
        #expect(h.coordinator.current == nil)
        #expect(!h.coordinator.isPaused)
    }

    @Test func outsideClickPausesBurstAndNextArrivalResumesInOrder() {
        let h = Harness()
        let (a, b, c) = (link("a", at: 0), link("b", at: 1), link("c", at: 2))
        h.coordinator.handle(a)
        h.coordinator.handle(b)
        h.picker.decide(.interrupted(frontmostBundleID: nil))
        #expect(h.coordinator.isPaused)
        h.coordinator.handle(c)
        #expect(h.picker.shownLink == a)
        #expect(h.picker.presentations.last?.pendingCount == 2)
        h.picker.decide(.dismissed)
        #expect(h.picker.shownLink == b)
        h.picker.decide(.dismissed)
        #expect(h.picker.shownLink == c)
        h.picker.decide(.interrupted(frontmostBundleID: nil))
        #expect(h.coordinator.current == nil)
    }

    @Test func backgroundOpenDoesNotClaimFocus() {
        let h = Harness()
        h.coordinator.handle(link("a", at: 0))
        h.coordinator.handle(link("b", at: 1))
        h.picker.decide(.open(safari, LaunchOptions(inBackground: true)))
        h.picker.decide(.interrupted(frontmostBundleID: safari.bundleID))
        #expect(h.coordinator.current == nil)
        #expect(!h.picker.isVisible)
    }

    @Test func overlappingPrivateAndAlwaysOpensSurviveDelayedActivationAfterColdLaunch() {
        let h = Harness(targets: [])
        let (a, b, c) = (link("a", at: 0), link("b", at: 1), link("c", at: 2))
        for item in [a, b, c] { h.coordinator.handle(item) }
        h.browsers.replaceTargets([chrome, firefox])
        h.picker.decide(.open(chrome, LaunchOptions(privateWindow: true)))
        h.picker.decide(.openAlways(firefox, .default))
        h.scheduler.fireAll()
        for target in [chrome, firefox] {
            h.picker.decide(.interrupted(frontmostBundleID: target.bundleID))
            #expect(h.picker.shownLink == c)
        }
        #expect(h.history.entries.map(\.url) == [b.url])
        h.picker.decide(.interrupted(frontmostBundleID: nil))
        #expect(h.coordinator.current == nil)
    }

    @Test func openLaunchesAndRecordsHistory() {
        let h = Harness()
        let a = link("a", at: 0)
        h.coordinator.handle(a)
        let options = LaunchOptions(inBackground: true)
        h.picker.decide(.open(safari, options))

        #expect(h.launcher.launches == [.init(url: a.url, target: safari, options: options)])
        #expect(h.history.entries.map(\.url) == [a.url])
        #expect(h.history.entries.first?.targetID == safari.id)
    }

    @Test func privateWindowIsNotRecorded() {
        let h = Harness()
        h.coordinator.handle(link("a", at: 0))
        h.picker.decide(.open(safari, LaunchOptions(privateWindow: true)))

        #expect(h.launcher.launches.count == 1)
        #expect(h.history.isEmpty)
    }

    @Test func copiedAndDismissedDropTheLink() {
        let h = Harness()
        h.coordinator.handle(link("a", at: 0))
        h.picker.decide(.copied)
        h.coordinator.handle(link("b", at: 5))
        h.picker.decide(.dismissed)

        #expect(h.launcher.launches.isEmpty)
        #expect(h.history.isEmpty)
        #expect(h.coordinator.current == nil)
    }

    @Test func newLinkAfterDrainIsPresentedImmediately() {
        let h = Harness()
        h.coordinator.handle(link("a", at: 0))
        h.picker.decide(.dismissed)
        let b = link("b", at: 5)
        h.coordinator.handle(b)

        #expect(h.picker.shownLink == b)
        #expect(h.picker.presentations.last?.pendingCount == 0)
    }

    @Test func suppressesDuplicateWhileShowing() {
        let h = Harness()
        let a = link("a", at: 0)
        h.coordinator.handle(a)
        h.coordinator.handle(link("a", at: 0.05))

        #expect(h.coordinator.pendingCount == 0)
        #expect(h.picker.pendingUpdates.isEmpty)
        h.picker.decide(.open(safari, .default))
        #expect(!h.picker.isVisible)
        #expect(h.launcher.launches.count == 1)
    }

    @Test func suppressesDuplicateOfRoutedLink() {
        let h = Harness(route: { RouteDecision(target: firefox, url: $0.url, rule: nil) })
        h.coordinator.handle(link("a", at: 0))
        h.coordinator.handle(link("a", at: 0.3))
        h.coordinator.handle(link("a", at: 2))

        #expect(h.launcher.launches.count == 2)
    }

    @Test func routeBypassesPicker() {
        let h = Harness(route: { $0.url.path() == "/routed" ? RouteDecision(target: firefox, url: $0.url, rule: nil) : nil })
        let routed = link("routed", at: 0)
        h.coordinator.handle(routed)

        #expect(h.picker.presentations.isEmpty)
        #expect(h.launcher.launches == [.init(url: routed.url, target: firefox, options: .default)])
        #expect(h.history.entries.first?.targetID == firefox.id)

        let other = link("other", at: 5)
        h.coordinator.handle(other)
        #expect(h.picker.shownLink == other)
    }

    @Test func routedLinkDoesNotQueueBehindVisiblePicker() {
        let h = Harness(route: { $0.url.path() == "/routed" ? RouteDecision(target: firefox, url: $0.url, rule: nil) : nil })
        let shown = link("shown", at: 0)
        h.coordinator.handle(shown)
        h.coordinator.handle(link("routed", at: 5))
        h.picker.decide(.interrupted(frontmostBundleID: firefox.bundleID))

        #expect(h.launcher.launches.map(\.target) == [firefox])
        #expect(h.coordinator.pendingCount == 0)
        #expect(h.picker.shownLink == shown)
        h.picker.decide(.dismissed)
        h.coordinator.handle(link("later", at: 10))
        h.picker.decide(.interrupted(frontmostBundleID: firefox.bundleID))
        #expect(h.coordinator.current == nil)
        #expect(!h.picker.isVisible)
    }

    @Test func representsCurrentLinkWhenTargetsChange() {
        let h = Harness()
        let a = link("a", at: 0)
        h.coordinator.handle(a)
        h.coordinator.handle(link("b", at: 5))

        h.browsers.replaceTargets([safari, chrome, firefox])

        #expect(h.picker.presentations.count == 2)
        #expect(h.picker.presentations.last == .init(link: a, targets: [safari, chrome, firefox], pendingCount: 1))
    }

    @Test func ignoresTargetChangesWhileHidden() {
        let h = Harness()
        h.browsers.replaceTargets([firefox])
        h.coordinator.handle(link("a", at: 0))
        h.picker.decide(.dismissed)
        h.browsers.replaceTargets([safari])

        #expect(h.picker.presentations.count == 1)
        #expect(h.picker.presentations.first?.targets == [firefox])
    }

    @Test func coexistsWithOtherChangeObservers() {
        let browsers = FakeBrowsers([safari])
        var observed = 0
        browsers.addChangeObserver { observed += 1 }
        let coordinator = LinkCoordinator(
            browsers: browsers, launcher: FakeLauncher(), picker: FakePicker(), history: RecentLinksStore()
        )
        browsers.replaceTargets([chrome])
        #expect(observed == 1)
        _ = coordinator
    }

    @Test func staleDecisionIsIgnored() {
        let h = Harness()
        h.picker.decide(.open(safari, .default))
        #expect(h.launcher.launches.isEmpty)
    }

    @Test func recoversWhenPickerHidesWithoutDeciding() {
        let h = Harness()
        let a = link("a", at: 0)
        h.coordinator.handle(a)
        h.picker.dismiss() // hidden, but no decision reported

        let b = link("b", at: 5)
        h.coordinator.handle(b)
        #expect(h.picker.shownLink == a)
        #expect(h.picker.presentations.last?.pendingCount == 1)

        h.picker.decide(.dismissed)
        #expect(h.picker.shownLink == b)
    }

    @Test func pickerThatDecidesSynchronouslyDrainsEverything() {
        let picker = ImmediatelyDismissingPicker()
        let coordinator = LinkCoordinator(
            browsers: FakeBrowsers([safari]), launcher: FakeLauncher(), picker: picker, history: RecentLinksStore()
        )
        coordinator.handle(link("a", at: 0))
        coordinator.handle(link("b", at: 5))

        #expect(picker.presented.map(\.url.path) == ["/a", "/b"])
        #expect(coordinator.current == nil)
        #expect(coordinator.pendingCount == 0)
    }

    @Test func reopenRecordsAndMovesToFront() {
        let h = Harness()
        h.coordinator.open(link("a", at: 0), in: safari)
        h.coordinator.open(link("b", at: 5), in: safari)
        h.coordinator.open(link("a", at: 10), in: safari)

        #expect(h.launcher.launches.count == 3)
        #expect(h.history.entries.map(\.url.path) == ["/a", "/b"])
    }

    @Test func queueOverflowDropsOldestWaitingLink() {
        let browsers = FakeBrowsers([safari])
        let picker = FakePicker()
        let coordinator = LinkCoordinator(
            browsers: browsers, launcher: FakeLauncher(), picker: picker,
            queue: BurstQueue(capacity: 2), history: RecentLinksStore()
        )
        for (i, name) in ["a", "b", "c", "d"].enumerated() {
            coordinator.handle(link(name, at: Double(i) * 5))
        }
        #expect(coordinator.pendingCount == 2)
        #expect(picker.pendingUpdates == [1, 2, 2])

        picker.decide(.dismissed)
        #expect(picker.shownLink?.url.path() == "/c")
        picker.decide(.dismissed)
        #expect(picker.shownLink?.url.path() == "/d")
    }
}

@Suite("LinkCoordinator cold launch")
@MainActor
struct LinkCoordinatorColdLaunchTests {
    @Test func holdsFirstLinkUntilTargetsArrive() {
        let h = Harness(targets: [])
        let a = link("a", at: 0)
        h.coordinator.handle(a)

        #expect(h.picker.presentations.isEmpty)
        #expect(h.coordinator.isAwaitingTargets)
        #expect(h.coordinator.current == a)
        #expect(h.scheduler.delays == [.milliseconds(150)])

        h.browsers.replaceTargets([safari, chrome])
        #expect(h.picker.presentations == [.init(link: a, targets: [safari, chrome], pendingCount: 0)])
        #expect(!h.coordinator.isAwaitingTargets)

        // The timeout that was armed for this wait no longer does anything.
        h.scheduler.fireAll()
        #expect(h.picker.presentations.count == 1)
    }

    @Test func timeoutPresentsWithWhateverExists() {
        let h = Harness(targets: [])
        let a = link("a", at: 0)
        h.coordinator.handle(a)
        h.scheduler.fireAll()

        #expect(h.picker.presentations == [.init(link: a, targets: [], pendingCount: 0)])
        #expect(!h.coordinator.isAwaitingTargets)

        // Targets arriving later still refresh the visible picker.
        h.browsers.replaceTargets([safari])
        #expect(h.picker.presentations.last == .init(link: a, targets: [safari], pendingCount: 0))
    }

    @Test func linksArrivingWhileHeldQueueBehindIt() {
        let h = Harness(targets: [])
        let (a, b, c) = (link("a", at: 0), link("b", at: 5), link("c", at: 10))
        for l in [a, b, c] { h.coordinator.handle(l) }

        #expect(h.picker.presentations.isEmpty)
        #expect(h.picker.pendingUpdates.isEmpty)
        #expect(h.scheduler.pendingCount == 1)

        h.browsers.replaceTargets([safari])
        #expect(h.picker.presentations == [.init(link: a, targets: [safari], pendingCount: 2)])

        h.picker.decide(.dismissed)
        #expect(h.picker.shownLink == b)
        #expect(h.picker.presentations.last?.pendingCount == 1)
    }

    @Test func noWaitOnceProviderHasReported() {
        let h = Harness(targets: [])
        h.browsers.replaceTargets([])
        let a = link("a", at: 0)
        h.coordinator.handle(a)

        #expect(h.picker.presentations == [.init(link: a, targets: [], pendingCount: 0)])
        #expect(h.scheduler.pendingCount == 0)
    }

    @Test func noWaitWhenTargetsAreAlreadyKnown() {
        let h = Harness()
        h.coordinator.handle(link("a", at: 0))

        #expect(h.picker.presentations.count == 1)
        #expect(h.scheduler.pendingCount == 0)
    }

    @Test func zeroTimeoutDisablesWaiting() {
        let h = Harness(targets: [], targetWaitTimeout: .zero)
        h.coordinator.handle(link("a", at: 0))

        #expect(h.picker.presentations.count == 1)
        #expect(h.scheduler.pendingCount == 0)
    }

    @Test func decisionWhileHeldIsIgnored() {
        let h = Harness(targets: [])
        let a = link("a", at: 0)
        h.coordinator.handle(a)
        h.picker.decide(.open(safari, .default))

        #expect(h.launcher.launches.isEmpty)
        #expect(h.coordinator.current == a)
        h.scheduler.fireAll()
        #expect(h.picker.shownLink == a)
    }

    @Test func routedLinksDoNotWait() {
        let h = Harness(targets: [], route: { RouteDecision(target: firefox, url: $0.url, rule: nil) })
        h.coordinator.handle(link("a", at: 0))

        #expect(h.launcher.launches.map(\.target) == [firefox])
        #expect(h.scheduler.pendingCount == 0)
        #expect(h.coordinator.current == nil)
    }

    @Test func mainSchedulerRunsWorkAfterDelay() async {
        var ran = false
        LinkCoordinator.mainScheduler(.milliseconds(1)) { ran = true }
        #expect(!ran)
        for _ in 0..<200 where !ran {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(ran)
    }
}

// MARK: - Wave 2 Fakes & Tests

@MainActor
private final class FakeConfig: ConfigProviding {
    struct AppendFailure: Error {}

    var config: AppConfig
    var loadError: ConfigLoadError? = nil
    let fileURL = URL(fileURLWithPath: "/tmp/fake-config.toml")
    private(set) var appendedRules: [RoutingRule] = []
    var shouldThrowOnAppend = false

    init(_ config: AppConfig = AppConfig()) {
        self.config = config
    }

    func addObserver(_ observer: @escaping @MainActor (AppConfig) -> Void) {
        observer(config)
    }

    func start() {}

    func update(_ change: (inout AppConfig) -> Void) throws {
        change(&config)
    }

    func appendRule(_ rule: RoutingRule) throws {
        if shouldThrowOnAppend { throw AppendFailure() }
        appendedRules.append(rule)
        config.rules.append(rule)
    }
}

private final class FakeResolver: ShortLinkResolving {
    let canResolvePredicate: @Sendable (URL) -> Bool
    let resolveHandler: @Sendable (URL) async -> URL?

    init(
        canResolve: @escaping @Sendable (URL) -> Bool = { $0.host == "bit.ly" },
        resolve: @escaping @Sendable (URL) async -> URL?
    ) {
        self.canResolvePredicate = canResolve
        self.resolveHandler = resolve
    }

    convenience init(timeoutAfter lastValidatedTarget: URL?) {
        self.init { _ in lastValidatedTarget }
    }

    func canResolve(_ url: URL) -> Bool { canResolvePredicate(url) }
    func resolve(_ url: URL) async -> URL? { await resolveHandler(url) }
}

@Suite("LinkCoordinator Wave 2")
@MainActor
struct LinkCoordinatorWave2Tests {
    @Test func resolvesShortLinkAsynchronouslyCleansAndOpensResolvedURL() async {
        let browsers = FakeBrowsers([safari, chrome])
        let launcher = FakeLauncher()
        let picker = FakePicker()
        let config = FakeConfig()
        let resolver = FakeResolver { _ in
            try? await Task.sleep(for: .milliseconds(20))
            return URL(string: "https://example.com/article?utm_source=twitter&id=9")!
        }

        let coordinator = LinkCoordinator(
            browsers: browsers,
            launcher: launcher,
            picker: picker,
            history: RecentLinksStore(),
            config: config,
            resolver: resolver,
            cleaner: URLCleaner()
        )

        let shortLink = InterceptedLink(url: URL(string: "https://bit.ly/abc")!, receivedAt: t0)
        coordinator.handle(shortLink)

        // Picker is shown immediately with the original short link, never delayed.
        #expect(picker.presentations.count == 1)
        #expect(picker.shownLink?.url.absoluteString == "https://bit.ly/abc")
        #expect(picker.urlUpdates.isEmpty)

        // Wait for async resolution to update the picker.
        for _ in 0..<100 where picker.urlUpdates.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let expectedURL = URL(string: "https://example.com/article?id=9")!
        #expect(picker.urlUpdates == [.init(url: expectedURL, linkID: shortLink.id)])
        #expect(coordinator.current?.url == expectedURL)

        // Opening uses the resolved and cleaned URL.
        picker.decide(.open(chrome, .default))
        #expect(launcher.launches == [.init(url: expectedURL, target: chrome, options: .default)])
    }

    @Test func showsAndOpensTheLastValidatedShortenerOnTimeout() async {
        let picker = FakePicker()
        let launcher = FakeLauncher()
        let target = URL(string: "https://t.co/mid")!
        let coordinator = LinkCoordinator(
            browsers: FakeBrowsers([safari]),
            launcher: launcher,
            picker: picker,
            history: RecentLinksStore(),
            config: FakeConfig(),
            resolver: FakeResolver(timeoutAfter: target)
        )
        let link = InterceptedLink(url: URL(string: "https://bit.ly/start")!, receivedAt: t0)
        coordinator.handle(link)
        for _ in 0..<100 where picker.urlUpdates.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(picker.urlUpdates == [.init(url: target, linkID: link.id)])
        picker.decide(.open(safari, .default))
        #expect(launcher.launches == [.init(url: target, target: safari, options: .default)])
    }

    @Test func skipsResolutionWhenUnshortenLinksIsDisabled() async {
        var cfg = AppConfig()
        cfg.general.unshortenLinks = false
        let config = FakeConfig(cfg)
        let picker = FakePicker()
        let resolver = FakeResolver { _ in
            URL(string: "https://example.com/expanded")!
        }

        let coordinator = LinkCoordinator(
            browsers: FakeBrowsers([safari]),
            launcher: FakeLauncher(),
            picker: picker,
            history: RecentLinksStore(),
            config: config,
            resolver: resolver
        )

        coordinator.handle(InterceptedLink(url: URL(string: "https://bit.ly/abc")!, receivedAt: t0))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(picker.urlUpdates.isEmpty)
        #expect(coordinator.current?.url.absoluteString == "https://bit.ly/abc")
    }

    @Test func ignoresLateResolutionAfterUserDismissed() async {
        let picker = FakePicker()
        let resolver = FakeResolver { _ in
            try? await Task.sleep(for: .milliseconds(60))
            return URL(string: "https://example.com/late")!
        }

        let coordinator = LinkCoordinator(
            browsers: FakeBrowsers([safari]),
            launcher: FakeLauncher(),
            picker: picker,
            history: RecentLinksStore(),
            config: FakeConfig(),
            resolver: resolver
        )

        coordinator.handle(InterceptedLink(url: URL(string: "https://bit.ly/slow")!, receivedAt: t0))
        picker.decide(.dismissed)

        try? await Task.sleep(for: .milliseconds(100))
        #expect(picker.urlUpdates.isEmpty)
    }

    @Test func openAlwaysAppendsRuleAndOpens() {
        let config = FakeConfig()
        let launcher = FakeLauncher()
        let picker = FakePicker()
        let workChrome = BrowserTarget(
            bundleID: "com.google.Chrome",
            appName: "Google Chrome",
            appURL: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
            profile: BrowserProfile(id: "Profile 1", name: "Work")
        )

        let coordinator = LinkCoordinator(
            browsers: FakeBrowsers([workChrome]),
            launcher: launcher,
            picker: picker,
            history: RecentLinksStore(),
            config: config
        )

        let link = InterceptedLink(url: URL(string: "https://Docs.GitHub.com/en/actions")!, receivedAt: t0)
        coordinator.handle(link)
        picker.decide(.openAlways(workChrome, LaunchOptions(inBackground: true)))

        #expect(config.appendedRules == [
            RoutingRule(
                name: "docs.github.com -> Google Chrome - Work",
                host: "docs.github.com",
                target: workChrome.id
            ),
        ])
        #expect(launcher.launches == [.init(url: link.url, target: workChrome, options: LaunchOptions(inBackground: true))])
    }

    @Test func openAlwaysStillOpensWhenAppendRuleFails() {
        let config = FakeConfig()
        config.shouldThrowOnAppend = true
        let launcher = FakeLauncher()
        let picker = FakePicker()

        let coordinator = LinkCoordinator(
            browsers: FakeBrowsers([safari]),
            launcher: launcher,
            picker: picker,
            history: RecentLinksStore(),
            config: config
        )

        let link = InterceptedLink(url: URL(string: "https://example.com/page")!, receivedAt: t0)
        coordinator.handle(link)
        picker.decide(.openAlways(safari, .default))

        #expect(config.appendedRules.isEmpty)
        #expect(launcher.launches == [.init(url: link.url, target: safari, options: .default)])
    }
}
