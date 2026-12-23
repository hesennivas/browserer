import AppKit
import BrowsererCore
import BrowsererKit
import QuartzCore

/// The donut style of the picker: a ring of targets around the pointer. Moving toward one opens
/// the link there (`DonutTracker` decides when), so choosing takes no second click.
///
/// The hole stays empty, with what is under the pointer still visible, and the link is shown in a
/// pill below the ring. Clicking the hole or pressing Escape skips the link.
@MainActor
final class DonutViewController: NSViewController, PickerContent {
    private static let pillGap: CGFloat = 8
    private static let screenMargin: CGFloat = 6
    /// A donut that appears this soon after a pick by pointer waits for the pointer to rest.
    private static let followUpInterval: TimeInterval = 0.75

    var onDecision: ((PickerDecision) -> Void)?
    var onResize: (() -> Void)?

    /// The ring and the pill each have their own translucent background, shaped by its layer. (A
    /// `maskImage` for both would be redrawn for every link, which takes several milliseconds, and
    /// kept as a 4 MB bitmap while idle.)
    private let ringBackground = NSVisualEffectView()
    private let pillBackground = NSVisualEffectView()
    private let ringMask = CAShapeLayer()
    private let ringView = DonutRingView()
    private let pillView = LinkPillView()

    // What is shown
    private var currentLink: InterceptedLink?
    private var alwaysOpenHost: String?
    private var targets: [BrowserTarget] = []
    private var hotkeyOverrides: [TargetID: Character] = [:]
    private var targetsByHotkey: [Character: BrowserTarget] = [:]
    private var icons: [ObjectIdentifier?] = []

    // Where it is, in screen coordinates
    private var center = NSPoint.zero
    private var area = NSRect.zero

    // What the user is doing with it
    private var tracker = DonutTracker(layout: DonutLayout(zoneCount: 0))
    private var modifiers = FreshModifiers(heldAtStart: [])
    private var activeModifiers: Set<ModifierKey> = []
    /// Why the last choice did nothing, until the user points at another target.
    private var refusal: String?
    private var isPresented = false
    private var presentedAt: TimeInterval = 0
    private var lastPointerPick: TimeInterval = -.infinity
    private var deadlineTimer: Timer?
    private var pointerMonitor: Any?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        for (background, content) in [(ringBackground, ringView), (pillBackground, pillView)] {
            background.material = .popover
            background.blendingMode = .behindWindow
            background.state = .active
            background.wantsLayer = true
            background.addSubview(content)
            view.addSubview(background)
        }
        ringMask.fillRule = .evenOdd
        ringBackground.layer?.mask = ringMask
        pillBackground.layer?.cornerRadius = LinkPillView.height / 2
        pillBackground.layer?.masksToBounds = true
        pillBackground.layer?.borderWidth = 0.5
        ringView.onPointerMoved = { [weak self] in self?.pointerDidMove() }
        ringView.onClick = { [weak self] dx, dy in self?.didClick(dx: dx, dy: dy) }
        ringView.onActivate = { [weak self] index, always in self?.decide(index, always: always) }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            pillBackground.layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    // MARK: - Configuration

    func prepare(targets: [BrowserTarget], hotkeyOverrides: [TargetID: Character], iconProvider: (any BrowserIconProviding)?) {
        loadViewIfNeeded()
        let images = targets.map { (icon: iconProvider?.icon(for: $0.id), avatar: iconProvider?.avatar(for: $0.id)) }
        // Images compare by identity: providers hand out cached instances.
        let icons = images.flatMap { [$0.icon.map { ObjectIdentifier($0) }, $0.avatar.map { ObjectIdentifier($0) }] }
        guard targets != self.targets || hotkeyOverrides != self.hotkeyOverrides || icons != self.icons else { return }
        let targetsChanged = targets != self.targets
        self.targets = targets
        self.hotkeyOverrides = hotkeyOverrides
        self.icons = icons

        let hotkeys = HotkeyAssigner.assign(for: targets, overrides: hotkeyOverrides)
        targetsByHotkey = [:]
        for target in targets {
            if let key = hotkeys[target.id] { targetsByHotkey[key] = target }
        }
        ringView.configure(zones: zip(targets, images).map { target, images in
            DonutRingView.Zone(target: target, icon: images.icon, avatar: images.avatar, hotkey: hotkeys[target.id])
        })
        if targetsChanged {
            // The zones moved: a pick in progress would be for another target.
            startTracking(settling: tracker.isSettling)
        }
    }

    /// Lays everything out once, so that the first link finds the mask and the layout ready.
    func premeasure() {
        _ = layOut()
        view.layoutSubtreeIfNeeded()
    }

    func configure(
        link: InterceptedLink,
        targets: [BrowserTarget],
        pendingCount: Int,
        psl: PublicSuffixList?,
        hotkeyOverrides: [TargetID: Character],
        iconProvider: (any BrowserIconProviding)?,
        preservingState: Bool
    ) {
        prepare(targets: targets, hotkeyOverrides: hotkeyOverrides, iconProvider: iconProvider)
        currentLink = link
        if !preservingState {
            refusal = nil
            _ = pillView.setHint(nil)
        }
        showURL(link.url, psl: psl)
        pillView.setPendingCount(max(0, pendingCount))
    }

    func refreshURLBar(psl: PublicSuffixList?) {
        guard let currentLink else { return }
        showURL(currentLink.url, psl: psl)
        onResize?()
    }

    func updateURL(_ url: URL, psl: PublicSuffixList?) {
        guard currentLink?.url != url else { return }
        currentLink?.url = url
        showURL(url, psl: psl)
        onResize?()
    }

    func updatePendingCount(_ count: Int) {
        pillView.setPendingCount(count)
        if isPresented { onResize?() }
    }

    private func showURL(_ url: URL, psl: PublicSuffixList?) {
        pillView.show(URLDisplayInfo(url: url, psl: psl))
        alwaysOpenHost = PickerText.alwaysOpenHost(for: url)
        ringView.alwaysOpenActionName = alwaysOpenHost.map(PickerText.alwaysOpenHint(host:))
    }

    var defersDrawing: Bool {
        get { ringView.isHidden }
        set {
            loadViewIfNeeded()
            if ringView.isHidden != newValue { ringView.isHidden = newValue }
        }
    }

    // MARK: - Placement

    var preferredPanelSize: NSSize {
        let pill = pillView.preferredSize
        return NSSize(width: max(ringView.diameter, pill.width), height: ringView.diameter + Self.pillGap + pill.height)
    }

    /// Always around the pointer, whatever `position` says: the donut works by moving away from its
    /// center.
    func place(position: PickerPosition, mouseLocation: NSPoint, screens: [NSScreen]) -> NSRect {
        let screen = screens.first { NSMouseInRect(mouseLocation, $0.frame, false) } ?? NSScreen.main ?? screens.first
        area = screen.map(Self.usableArea) ?? NSRect(
            x: mouseLocation.x - 10_000, y: mouseLocation.y - 10_000, width: 20_000, height: 20_000
        )
        center = nearestCenter(to: mouseLocation)
        return layOut()
    }

    func reflow(from current: NSRect, on screen: NSScreen?) -> NSRect {
        layOut()
    }

    /// Everything but the menu bar. The ring may cover the Dock for the moment it is shown.
    private static func usableArea(of screen: NSScreen) -> NSRect {
        var area = screen.frame
        area.size.height = screen.visibleFrame.maxY - area.minY
        return area.insetBy(dx: screenMargin, dy: screenMargin)
    }

    /// The point closest to `point` where the whole ring is on the screen.
    private func nearestCenter(to point: NSPoint) -> NSPoint {
        let reach = area.insetBy(dx: min(ringView.diameter, area.width) / 2, dy: min(ringView.diameter, area.height) / 2)
        return NSPoint(
            x: round(min(max(point.x, reach.minX), reach.maxX)),
            y: round(min(max(point.y, reach.minY), reach.maxY))
        )
    }

    /// Positions the ring around `center` and the pill below it (above it at the bottom of the
    /// screen), and returns the panel frame that holds both.
    private func layOut() -> NSRect {
        let diameter = ringView.diameter
        let ring = NSRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        let pillSize = pillView.preferredSize
        var pill = NSRect(
            x: round(center.x - pillSize.width / 2), y: ring.minY - Self.pillGap - pillSize.height,
            width: pillSize.width, height: pillSize.height
        )
        if pill.minY < area.minY { pill.origin.y = ring.maxY + Self.pillGap }
        pill.origin.x = min(max(pill.origin.x, area.minX), max(area.minX, area.maxX - pill.width))

        let frame = ring.union(pill).integral
        ringBackground.frame = ring.offsetBy(dx: -frame.minX, dy: -frame.minY)
        pillBackground.frame = pill.offsetBy(dx: -frame.minX, dy: -frame.minY)
        ringView.frame = ringBackground.bounds
        pillView.frame = pillBackground.bounds
        // A layer that is not a view's would animate to its new path.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringMask.frame = ringBackground.bounds
        ringMask.path = DonutRingView.ringPath(ringView.layout, center: NSPoint(x: diameter / 2, y: diameter / 2)).cgPath
        CATransaction.commit()
        view.window?.invalidateShadow()
        return frame
    }

    /// Next to a screen edge the ring cannot surround the pointer: bring the pointer to its center,
    /// so that every target is still one move away in its usual direction.
    private func bringPointerToCenter() {
        let pointer = NSEvent.mouseLocation
        guard abs(pointer.x - center.x) > 1 || abs(pointer.y - center.y) > 1,
              let primary = NSScreen.screens.first else { return }
        // Core Graphics measures from the top left of the primary display.
        CGWarpMouseCursorPosition(CGPoint(x: center.x, y: primary.frame.maxY - center.y))
        // Without this the pointer ignores the mouse for a quarter of a second after the jump.
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    // MARK: - Presentation

    func presentationDidBegin() {
        presentedAt = now
        // Without this, transparent parts of the panel (the hole) pass clicks to what is below.
        view.window?.ignoresMouseEvents = false

        // Several links that arrived together: the pointer is still moving from the last pick.
        let isFollowUp = presentedAt - lastPointerPick < Self.followUpInterval
        let down = PickerKeys.modifiers(in: NSEvent.modifierFlags)
        // Keys held to choose how the last link opens keep working for the next one.
        let deliberate = isFollowUp ? activeModifiers : []
        modifiers = FreshModifiers(heldAtStart: down.union(currentLink?.heldModifiers ?? []).subtracting(deliberate))

        isPresented = true
        startTracking(settling: isFollowUp)
        if !isFollowUp { bringPointerToCenter() }
        modifiersDidChange()

        // The panel only sees the pointer while it is over it, and not while a button pressed in
        // another app is still down.
        pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            self?.pointerDidMove()
        }
    }

    func presentationDidEnd() {
        isPresented = false
        deadlineTimer?.invalidate()
        deadlineTimer = nil
        if let pointerMonitor {
            NSEvent.removeMonitor(pointerMonitor)
            self.pointerMonitor = nil
        }
    }

    private func startTracking(settling: Bool) {
        tracker = DonutTracker(layout: ringView.layout, settlingAt: settling ? now : nil)
        trackerDidChange()
    }

    private func pointerDidMove() {
        guard isPresented else { return }
        modifiersDidChange()
        let pointer = NSEvent.mouseLocation
        perform(tracker.pointerMoved(dx: pointer.x - center.x, dy: pointer.y - center.y, at: now))
    }

    private func perform(_ action: DonutTracker.Action) {
        trackerDidChange()
        switch action {
        case .none:
            break
        case .follow:
            let pointer = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) {
                area = Self.usableArea(of: screen)
            }
            center = nearestCenter(to: pointer)
            view.window?.setFrame(layOut(), display: true)
        case .settle:
            bringPointerToCenter()
        case let .pick(index):
            lastPointerPick = now
            decide(index, always: activeModifiers.contains(.command))
        }
    }

    /// Shows the tracker's highlight and arranges for its next `tick`.
    private func trackerDidChange() {
        ringView.highlighted = tracker.highlighted
        if tracker.highlighted != nil { refusal = nil }
        updateHint()
        guard isPresented, let deadline = tracker.deadline else {
            deadlineTimer?.invalidate()
            deadlineTimer = nil
            return
        }
        let fireDate = Date(timeIntervalSinceNow: max(0, deadline - now))
        if let deadlineTimer, deadlineTimer.isValid {
            deadlineTimer.fireDate = fireDate
            return
        }
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPresented else { return }
                self.deadlineTimer = nil
                self.perform(self.tracker.tick(at: self.now))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        deadlineTimer = timer
    }

    func modifiersDidChange() {
        guard isPresented else { return }
        activeModifiers = modifiers.update(down: PickerKeys.modifiers(in: NSEvent.modifierFlags))
        ringView.dimsNonPrivate = options.privateWindow
        updateHint()
    }

    private func updateHint() {
        guard isPresented else { return }
        let hint: String?
        if let refusal {
            hint = refusal
        } else if options.privateWindow, let highlighted = tracker.highlighted, !targets[highlighted].canOpenPrivately {
            hint = PickerText.privateUnavailable(for: targets[highlighted])
        } else {
            hint = PickerText.modifierHint(
                options: options, always: activeModifiers.contains(.command), host: alwaysOpenHost
            )
        }
        if pillView.setHint(hint) { onResize?() }
    }

    private var options: LaunchOptions {
        LaunchOptions(inBackground: activeModifiers.contains(.shift), privateWindow: activeModifiers.contains(.option))
    }

    // MARK: - Choosing

    private func didClick(dx: Double, dy: Double) {
        guard isPresented else { return }
        modifiersDidChange()
        switch tracker.layout.region(dx: dx, dy: dy) {
        case let .zone(index), let .beyond(index):
            lastPointerPick = now
            decide(index, always: activeModifiers.contains(.command))
        case .hole, nil:
            // The second half of a double-click on the link lands here: it is not a decision.
            guard now - presentedAt > NSEvent.doubleClickInterval else { return }
            onDecision?(.dismissed)
        }
    }

    /// Reports the choice; "always" falls back to a plain open when the link has no host to
    /// remember.
    private func decide(_ index: Int, always: Bool) {
        guard isPresented, targets.indices.contains(index) else { return }
        let target = targets[index]
        guard !options.privateWindow || target.canOpenPrivately else {
            refuse(target)
            return
        }
        onDecision?(always && alwaysOpenHost != nil ? .openAlways(target, options) : .open(target, options))
    }

    /// Keeps the link, and moves the donut to where the pointer ended up: past the ring, the next
    /// small movement would otherwise pick the same target again.
    private func refuse(_ target: BrowserTarget) {
        NSSound.beep()
        startTracking(settling: true)
        refusal = PickerText.privateUnavailable(for: target)
        updateHint()
    }

    func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard isPresented else { return false }
        modifiersDidChange()
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == 36 || event.keyCode == 76 { // Return / Numpad Enter
            if let highlighted = tracker.highlighted {
                decide(highlighted, always: flags.contains(.command))
            }
            return true
        }
        if flags.contains(.command) {
            guard event.charactersIgnoringModifiers?.lowercased() == "c", let url = currentLink?.url else { return false }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            onDecision?(.copied)
            return true
        }
        if flags.contains(.control) { return false }

        switch event.keyCode {
        case 53: // Escape
            onDecision?(.dismissed)
            return true
        case 124, 125: // Right and down arrow: clockwise
            moveHighlight(by: 1)
            return true
        case 123, 126: // Left and up arrow: counterclockwise
            moveHighlight(by: -1)
            return true
        default:
            break
        }

        if let hotkey = PickerKeys.hotkey(from: event), let target = targetsByHotkey[hotkey],
           let index = targets.firstIndex(of: target) {
            decide(index, always: false)
            return true
        }
        // There is no filter to type into: swallow other letters instead of beeping.
        return PickerKeys.printableCharacters(from: event) != nil
    }

    private func moveHighlight(by step: Int) {
        tracker.moveHighlight(by: step)
        trackerDidChange()
        ringView.announceHighlight()
    }
}
