import AppKit
import BrowsererCore
import os

/// Coordinates the pre-warmed `PickerPanel`, background Public Suffix List loading,
/// placement clamping, click-outside dismissal, and single-shot decision delivery.
@MainActor
final class PickerController: NSObject, PickerPresenting, NSWindowDelegate {
    var onDecision: (@MainActor (PickerDecision) -> Void)?
    var isVisible: Bool { panel?.isVisible ?? false }

    /// Placement mode (configurable in Wave 2).
    var position: PickerPosition = .cursor
    /// Explicit hotkey overrides keyed by `TargetID` (configurable in Wave 2).
    var hotkeyOverrides: [TargetID: Character] = [:]

    /// Elapsed duration of the most recent `present` call (hot-path latency measurement).
    private(set) var lastPresentDuration: Duration?

    private weak var iconProvider: (any BrowserIconProviding)?
    private var panel: PickerPanel?
    private var viewController: PickerViewController?
    private var publicSuffixList: PublicSuffixList?
    private var hasStartedPSLLoad = false
    private var hasReportedDecision = true
    private var pendingCount = 0
    private var globalClickMonitor: Any?

    private let logger = Logger(subsystem: "app.browserer.Browserer", category: "PickerController")
    private let signposter = OSSignposter(subsystem: "app.browserer.Browserer", category: "Picker")
    private let clock = ContinuousClock()

    init(iconProvider: (any BrowserIconProviding)? = nil) {
        self.iconProvider = iconProvider
        super.init()
        startLoadingPublicSuffixListIfNeeded()
    }

    func prewarm() {
        startLoadingPublicSuffixListIfNeeded()
        guard panel == nil else { return }

        let vc = PickerViewController()
        vc.onDecision = { [weak self] decision in
            self?.reportDecision(decision)
        }
        vc.onPreferredSizeChange = { [weak self] newSize in
            self?.resizeVisiblePanel(to: newSize)
        }

        let initialRect = NSRect(x: -10_000, y: -10_000, width: PickerViewController.panelWidth, height: 180)
        let newPanel = PickerPanel(contentRect: initialRect)
        newPanel.contentViewController = vc
        newPanel.delegate = self
        newPanel.onKeyEvent = { [weak vc] event in
            vc?.handleKeyEvent(event) ?? false
        }
        newPanel.layoutIfNeeded()

        self.viewController = vc
        self.panel = newPanel
    }

    func present(_ link: InterceptedLink, targets: [BrowserTarget], pendingCount: Int) {
        let startInstant = clock.now
        let signpostID = signposter.makeSignpostID()
        let signpostState = signposter.beginInterval("PickerSummon", id: signpostID)

        if panel == nil {
            prewarm()
        }
        guard let panel, let viewController else {
            signposter.endInterval("PickerSummon", signpostState)
            return
        }

        self.pendingCount = max(0, pendingCount)
        self.hasReportedDecision = false

        viewController.configure(
            link: link,
            targets: targets,
            pendingCount: self.pendingCount,
            psl: publicSuffixList,
            hotkeyOverrides: hotkeyOverrides,
            iconProvider: iconProvider
        )

        let targetSize = viewController.preferredPanelSize
        let targetFrame = PickerPanel.frame(
            for: targetSize,
            position: position,
            mouseLocation: NSEvent.mouseLocation,
            screens: NSScreen.screens
        )

        panel.setFrame(targetFrame, display: false)
        panel.orderFrontRegardless()
        panel.makeKey()
        installOutsideClickMonitor()

        signposter.endInterval("PickerSummon", signpostState)
        let elapsed = startInstant.duration(to: clock.now)
        lastPresentDuration = elapsed

        #if DEBUG
        let ms = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15
        logger.debug("Picker summon latency: \(ms, format: .fixed(precision: 2), privacy: .public) ms")
        #endif
    }

    func apply(_ settings: PickerSettings) {
        position = settings.position
        hotkeyOverrides = settings.hotkeys
    }

    /// Wave 2 (2B): update the URL bar in place when the shown link's short link resolves.
    func updateURL(_ url: URL, forLinkID linkID: UUID) {}

    func updatePendingCount(_ count: Int) {
        pendingCount = max(0, count)
        viewController?.updatePendingCount(pendingCount)
    }

    func dismiss() {
        hasReportedDecision = true
        removeOutsideClickMonitor()
        panel?.orderOut(nil)
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        reportDecision(.dismissed)
    }

    // MARK: - Internal Helpers

    private func reportDecision(_ decision: PickerDecision) {
        guard !hasReportedDecision else { return }
        hasReportedDecision = true
        removeOutsideClickMonitor()
        panel?.orderOut(nil)
        onDecision?(decision)
    }

    private func resizeVisiblePanel(to newSize: NSSize) {
        guard let panel, panel.isVisible else { return }
        // Keep the top edge anchored so the URL bar stays stationary while filtering.
        let current = panel.frame
        let newOriginY = current.maxY - newSize.height
        var updated = NSRect(x: current.origin.x, y: newOriginY, width: newSize.width, height: newSize.height)

        if let screen = panel.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            let margin: CGFloat = 8
            if updated.minY < visible.minY + margin {
                updated.origin.y = visible.minY + margin
            }
            if updated.maxY > visible.maxY - margin {
                updated.origin.y = visible.maxY - margin - updated.height
            }
        }

        panel.setFrame(updated, display: true)
    }

    private func installOutsideClickMonitor() {
        guard globalClickMonitor == nil else { return }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                if !panel.frame.contains(NSEvent.mouseLocation) {
                    self.reportDecision(.dismissed)
                }
            }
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
