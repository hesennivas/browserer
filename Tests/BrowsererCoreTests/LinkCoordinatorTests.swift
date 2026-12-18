import Foundation
import Testing
@testable import BrowsererCore

// MARK: - Fakes

@MainActor
private final class FakeBrowsers: BrowserProviding {
    var targets: [BrowserTarget]
    var onChange: (@MainActor () -> Void)?
    private(set) var started = false

    init(_ targets: [BrowserTarget]) { self.targets = targets }

    func start() { started = true }

    func replaceTargets(_ newTargets: [BrowserTarget]) {
        targets = newTargets
        onChange?()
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

    var onDecision: (@MainActor (PickerDecision) -> Void)?
    var isVisible = false
    private(set) var presentations: [Presentation] = []
    private(set) var pendingUpdates: [Int] = []
    private(set) var prewarmed = false

    var shownLink: InterceptedLink? { isVisible ? presentations.last?.link : nil }

    func prewarm() { prewarmed = true }

    func present(_ link: InterceptedLink, targets: [BrowserTarget], pendingCount: Int) {
        presentations.append(Presentation(link: link, targets: targets, pendingCount: pendingCount))
        isVisible = true
    }

    func updatePendingCount(_ count: Int) { pendingUpdates.append(count) }

    func dismiss() { isVisible = false }

    /// Simulates the user acting on the shown link: the panel hides, then reports.
    func decide(_ decision: PickerDecision) {
        isVisible = false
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
    func dismiss() {}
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
    let browsers = FakeBrowsers([safari, chrome])
    let launcher = FakeLauncher()
    let picker = FakePicker()
    let history = RecentLinksStore()
    let coordinator: LinkCoordinator

    init(route: @escaping LinkCoordinator.Route = { _ in nil }) {
        coordinator = LinkCoordinator(
            browsers: browsers, launcher: launcher, picker: picker, history: history, route: route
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
        let h = Harness(route: { _ in firefox })
        h.coordinator.handle(link("a", at: 0))
        h.coordinator.handle(link("a", at: 0.3))
        h.coordinator.handle(link("a", at: 2))

        #expect(h.launcher.launches.count == 2)
    }

    @Test func routeBypassesPicker() {
        let h = Harness(route: { $0.url.path() == "/routed" ? firefox : nil })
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
        let h = Harness(route: { $0.url.path() == "/routed" ? firefox : nil })
        let shown = link("shown", at: 0)
        h.coordinator.handle(shown)
        h.coordinator.handle(link("routed", at: 5))

        #expect(h.launcher.launches.map(\.target) == [firefox])
        #expect(h.coordinator.pendingCount == 0)
        #expect(h.picker.shownLink == shown)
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

    @Test func chainsExistingOnChangeObserver() {
        let browsers = FakeBrowsers([safari])
        var observed = 0
        browsers.onChange = { observed += 1 }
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
            browsers: FakeBrowsers([]), launcher: FakeLauncher(), picker: picker, history: RecentLinksStore()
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
