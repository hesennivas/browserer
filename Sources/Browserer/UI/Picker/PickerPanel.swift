import AppKit
import BrowsererCore

/// Non-activating floating panel that appears over full-screen apps on the active Space
/// without activating Browserer or switching Spaces.
@MainActor
final class PickerPanel: NSPanel {
    var onKeyEvent: ((NSEvent) -> Bool)?
    var onModifiersChanged: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        animationBehavior = .none
        isReleasedWhenClosed = false
        colorSpace = .sRGB
    }

    /// False while the panel is ordered in only to warm up the window server, so it never takes
    /// keyboard focus from the app the user is typing in.
    var allowsKey = true

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyEvent?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        onModifiersChanged?()
        super.flagsChanged(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), onKeyEvent?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if let synthetic = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber,
            context: nil,
            characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false,
            keyCode: 53
        ) {
            _ = onKeyEvent?(synthetic)
        }
    }

    /// Computes a clamped screen frame for `size` on the screen containing `mouseLocation`.
    static func frame(
        for size: NSSize,
        position: PickerPosition,
        mouseLocation: NSPoint,
        screens: [NSScreen]
    ) -> NSRect {
        let targetScreen = screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? screens.first
        guard let visible = targetScreen?.visibleFrame else {
            return NSRect(origin: mouseLocation, size: size)
        }

        let margin: CGFloat = 8
        let rawOrigin: NSPoint
        switch position {
        case .cursor:
            rawOrigin = NSPoint(
                x: round(mouseLocation.x - size.width * 0.5),
                y: round(mouseLocation.y - size.height - 10)
            )
        case .center:
            rawOrigin = NSPoint(
                x: round(visible.midX - size.width * 0.5),
                y: round(visible.midY - size.height * 0.5)
            )
        }

        let minX = visible.minX + margin
        let maxX = max(minX, visible.maxX - size.width - margin)
        let minY = visible.minY + margin
        let maxY = max(minY, visible.maxY - size.height - margin)

        let clampedX = min(max(rawOrigin.x, minX), maxX)
        let clampedY = min(max(rawOrigin.y, minY), maxY)
        return NSRect(origin: NSPoint(x: clampedX, y: clampedY), size: size)
    }
}
