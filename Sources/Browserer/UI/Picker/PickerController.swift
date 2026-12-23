import AppKit
import BrowsererCore
import BrowsererKit
import os

/// Coordinates the pre-warmed `PickerPanel`, background Public Suffix List loading,
/// focus, click-outside dismissal, and single-shot decision delivery. What the panel shows, and
/// where, is up to its `PickerContent`: the list or the donut, as the settings say.
///
/// To keep `present` to a single cheap frame, the targets are configured ahead of time: when the
/// target list changes (if the icon provider also provides the targets) and when settings change,
/// the hidden panel is updated and laid out, so presenting only fills in the URL bar.
@MainActor
final class PickerController: NSObject, PickerPresenting, NSWindowDelegate {
    var onDecision: (@MainActor (PickerDecision) -> Void)?
    var isVisible: Bool { !isWarmingUp && (panel?.isVisible ?? false) }

    private(set) var settings = PickerSettings()

    /// Elapsed duration of the most recent `present` call (hot-path latency measurement).
    private(set) var lastPresentDuration: Duration?

    private weak var iconProvider: (any BrowserIconProviding)?
    private weak var targetProvider: (any BrowserProviding)?
    private var panel: PickerPanel?
    private var viewController: (any PickerContent)?
    /// The style `viewController` was built for.
    private var builtStyle = LinkPickerStyle.list
    private var publicSuffixList: PublicSuffixList?
    private var hasStartedPSLLoad = false
    private var hasReportedDecision = true
    /// The link being shown (or last shown), for `updateURL` and re-presents.
    private var shownLinkID: UUID?
    private var globalClickMonitor: Any?
    /// True between the off-screen warm-up order-in and the following run loop turn.
    private var isWarmingUp = false

    private let logger = Logger(subsystem: "com.hesennivas.browserer", category: "PickerController")
    private let signposter = OSSignposter(subsystem: "com.hesennivas.browserer", category: "Picker")
    private let clock = ContinuousClock()

    init(targets: (any BrowserProviding)?, iconProvider: (any BrowserIconProviding)?) {
        self.targetProvider = targets
        self.iconProvider = iconProvider
        super.init()
        startLoadingPublicSuffixListIfNeeded()

        // Observing the target list lets the rows be rebuilt while the panel is hidden instead of
        // during `present`. Registered before the coordinator's observer, so it runs first.
        targets?.addChangeObserver { [weak self] in
            self?.prepareHiddenPanel()
        }
    }

    func prewarm() {
        startLoadingPublicSuffixListIfNeeded()
        guard panel == nil else { return }

        builtStyle = settings.style
        let vc: any PickerContent = switch settings.style {
        case .list: PickerViewController()
        case .donut: DonutViewController()
        }
        vc.onDecision = { [weak self] decision in
            self?.reportDecision(decision)
        }
        vc.onResize = { [weak self] in
            self?.reflowVisiblePanel()
        }

        let initialRect = NSRect(x: -10_000, y: -10_000, width: PickerViewController.panelWidth, height: 180)
        let newPanel = PickerPanel(contentRect: initialRect)
        newPanel.contentViewController = vc
        newPanel.delegate = self
        newPanel.onKeyEvent = { [weak vc] event in
            vc?.handleKeyEvent(event) ?? false
        }
        newPanel.onModifiersChanged = { [weak vc] in
            vc?.modifiersDidChange()
        }

        // Nothing is drawn until the first link, keeping the backing stores out of the idle
        // footprint.
        vc.defersDrawing = true

        self.viewController = vc
        self.panel = newPanel
        warmUpWindowServer(newPanel)
    }

    func present(_ link: InterceptedLink, targets: [BrowserTarget], pendingCount: Int) {
        let startInstant = clock.now
        let signpostState = signposter.beginInterval("PickerSummon", id: signposter.makeSignpostID())

        // The coordinator shows the same link again when the target list changes: keep the
        // filter, the selection and the panel's position.
        let isRepresent = isVisible && !hasReportedDecision && shownLinkID == link.id
        if !isRepresent, builtStyle != settings.style {
            // The style changed while the last link was still shown.
            discardPanel()
        }
        if panel == nil {
            prewarm()
        }
        guard let panel, let viewController else {
            signposter.endInterval("PickerSummon", signpostState)
            return
        }
        if isWarmingUp {
            // A link arrived in the same turn as the warm-up: show it instead.
            isWarmingUp = false
            panel.alphaValue = 1
            panel.allowsKey = true
        }

        shownLinkID = link.id
        hasReportedDecision = false

        viewController.configure(
            link: link,
            targets: targets,
            pendingCount: max(0, pendingCount),
            psl: publicSuffixList,
            hotkeyOverrides: settings.hotkeys,
            iconProvider: iconProvider,
            preservingState: isRepresent
        )

        if isRepresent {
            reflowVisiblePanel()
        } else {
            let targetFrame = viewController.place(
                position: settings.position,
                mouseLocation: NSEvent.mouseLocation,
                screens: NSScreen.screens
            )
            panel.setFrame(targetFrame, display: false)
            viewController.defersDrawing = false
            panel.orderFrontRegardless()
            panel.makeKey()
            viewController.presentationDidBegin()
            installOutsideClickMonitor()
        }

        signposter.endInterval("PickerSummon", signpostState)
        let elapsed = startInstant.duration(to: clock.now)
        lastPresentDuration = elapsed

        // Debug-level messages are only collected while someone streams them, so this costs
        // nothing in normal use.
        let logger = self.logger
        let clock = self.clock
        CATransaction.setCompletionBlock {
            let committed = startInstant.duration(to: clock.now)
            logger.debug("summon present \(elapsed.milliseconds, format: .fixed(precision: 2), privacy: .public) ms, committed \(committed.milliseconds, format: .fixed(precision: 2), privacy: .public) ms")
        }
    }

    func apply(_ settings: PickerSettings) {
        guard settings != self.settings else { return }
        self.settings = settings
        if isVisible, !hasReportedDecision {
            // Show the new hotkeys on the open picker; its position stays until the next link.
            viewController?.prepare(targets: currentTargets, hotkeyOverrides: settings.hotkeys, iconProvider: iconProvider)
        } else {
            if panel != nil, builtStyle != settings.style {
                discardPanel()
                prewarm()
            }
            prepareHiddenPanel()
        }
    }

    func updateURL(_ url: URL, forLinkID linkID: UUID) {
        guard linkID == shownLinkID, isVisible, !hasReportedDecision else { return }
        viewController?.updateURL(url, psl: publicSuffixList)
    }

    func updatePendingCount(_ count: Int) {
        viewController?.updatePendingCount(max(0, count))
    }

    func dismiss() {
        hasReportedDecision = true
        hidePanel()
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        guard !hasReportedDecision, let linkID = shownLinkID else { return }
        // AppKit is still relinquishing key status here. Making the panel key inside
        // this callback can leave it visible but unable to receive keyboard events.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.shownLinkID == linkID, !self.hasReportedDecision,
                  let panel = self.panel, !panel.isKeyWindow else { return }
            let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            self.onDecision?(.interrupted(frontmostBundleID: frontmost))
            // Only a launch-related interruption leaves the presentation active.
            // Keep its monitor, filter, selection and position intact.
            guard !self.hasReportedDecision, self.shownLinkID == linkID else { return }
            panel.orderFrontRegardless()
            panel.makeKey()
        }
    }

    // MARK: - Internal Helpers

    private var currentTargets: [BrowserTarget] {
        targetProvider?.targets ?? []
    }

    /// Configures and lays out the rows for the current targets and settings while the panel is
    /// hidden, so the next `present` finds them ready.
    /// Keep row drawing deferred until the first link. Measuring the lightweight rows
    /// does not allocate their backing stores.
    private func prepareHiddenPanel() {
        guard let panel, let viewController, !isVisible, let targetProvider else { return }
        let targets = targetProvider.targets
        viewController.prepare(targets: targets, hotkeyOverrides: settings.hotkeys, iconProvider: iconProvider)
        let size = viewController.preferredPanelSize
        if panel.frame.size != size {
            panel.setFrame(NSRect(origin: panel.frame.origin, size: size), display: false)
        }
        panel.layoutIfNeeded()
        viewController.premeasure()
    }

    /// Orders the panel in once, off-screen and fully transparent, without making it key: the
    /// window server then has its surface and placement, which otherwise cost the first `present`
    /// several milliseconds. The rows are not drawn (`defersRowDrawing`), so this costs no memory.
    private func warmUpWindowServer(_ panel: PickerPanel) {
        isWarmingUp = true
        panel.allowsKey = false
        panel.alphaValue = 0
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        panel.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in
            self?.endWarmUp()
        }
    }

    private func endWarmUp() {
        guard isWarmingUp, let panel else { return }
        isWarmingUp = false
        panel.orderOut(nil)
        panel.alphaValue = 1
        panel.allowsKey = true
    }

    private func reportDecision(_ decision: PickerDecision) {
        guard !hasReportedDecision else { return }
        hasReportedDecision = true
        hidePanel()
        onDecision?(decision)
    }

    private func hidePanel() {
        removeOutsideClickMonitor()
        viewController?.presentationDidEnd()
        panel?.orderOut(nil)
    }

    /// Drops the panel of the previous style; `prewarm` builds the next one.
    private func discardPanel() {
        guard let panel else { return }
        panel.delegate = nil
        hidePanel()
        panel.contentViewController = nil
        isWarmingUp = false
        self.panel = nil
        viewController = nil
    }

    private func reflowVisiblePanel() {
        guard let panel, let viewController, panel.isVisible else { return }
        let frame = viewController.reflow(from: panel.frame, on: panel.screen ?? NSScreen.main)
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }

    private func installOutsideClickMonitor() {
        guard globalClickMonitor == nil else { return }
        let linkID = shownLinkID
        let installedAt = ProcessInfo.processInfo.systemUptime
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            // Global monitors run on the main thread and only see other apps' clicks.
            // Never apply a delayed event from a previous presentation to a new link.
            guard let self, !self.hasReportedDecision, self.shownLinkID == linkID,
                  event.timestamp >= installedAt else { return }
            self.onDecision?(.interrupted(frontmostBundleID: nil))
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
    }

    /// Loads and parses the bundled list off the main actor. Started from `init`, which runs in
    /// `applicationWillFinishLaunching`, so it overlaps the rest of launch. The bundle lookup happens
    /// in the background too, keeping the main actor free of file system work.
    private func startLoadingPublicSuffixListIfNeeded() {
        guard !hasStartedPSLLoad else { return }
        hasStartedPSLLoad = true

        let logger = self.logger
        Task.detached(priority: .userInitiated) {
            guard let resourceURL = Bundle.main.url(forResource: "public_suffix_list", withExtension: "dat") else {
                logger.debug("public_suffix_list.dat not found in bundle; using fallback eTLD+1 heuristic")
                return
            }
            do {
                let parsed = try PublicSuffixList(parsing: Data(contentsOf: resourceURL))
                await MainActor.run { [weak self] in
                    self?.publicSuffixListDidLoad(parsed)
                    logger.debug("Loaded PublicSuffixList with \(parsed.ruleCount, privacy: .public) rules")
                }
            } catch {
                logger.error("Failed to load PublicSuffixList: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func publicSuffixListDidLoad(_ list: PublicSuffixList) {
        publicSuffixList = list
        // A link presented before the list arrived was rendered with the fallback heuristic.
        if isVisible, !hasReportedDecision {
            viewController?.refreshURLBar(psl: list)
        }
    }
}

private extension Duration {
    var milliseconds: Double {
        Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
    }
}
