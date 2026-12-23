import AppKit
import BrowsererCore
import BrowsererKit

/// What `PickerController` shows in its panel: one implementation per `LinkPickerStyle`.
@MainActor
protocol PickerContent: NSViewController {
    var onDecision: ((PickerDecision) -> Void)? { get set }
    /// The content of the shown panel needs another size: the controller asks `reflow` for it.
    var onResize: (() -> Void)? { get set }
    /// While true the targets are configured and laid out but not drawn (see `PickerController.prewarm`).
    var defersDrawing: Bool { get set }
    var preferredPanelSize: NSSize { get }

    /// Sets the targets and hotkeys ahead of time, without a link. Cheap when nothing changed.
    func prepare(targets: [BrowserTarget], hotkeyOverrides: [TargetID: Character], iconProvider: (any BrowserIconProviding)?)
    /// Does the measuring that `configure` would otherwise pay for with the prepared targets.
    func premeasure()
    /// Shows `link`. With `preservingState` (the same link shown again with a fresh target list),
    /// what the user already did is kept.
    func configure(
        link: InterceptedLink,
        targets: [BrowserTarget],
        pendingCount: Int,
        psl: PublicSuffixList?,
        hotkeyOverrides: [TargetID: Character],
        iconProvider: (any BrowserIconProviding)?,
        preservingState: Bool
    )
    func refreshURLBar(psl: PublicSuffixList?)
    func updateURL(_ url: URL, psl: PublicSuffixList?)
    func updatePendingCount(_ count: Int)

    /// The panel's frame for a new link.
    func place(position: PickerPosition, mouseLocation: NSPoint, screens: [NSScreen]) -> NSRect
    /// The panel's frame after its content changed while it is shown at `current`.
    func reflow(from current: NSRect, on screen: NSScreen?) -> NSRect

    /// The panel was just ordered in for a new link.
    func presentationDidBegin()
    /// The panel is about to be ordered out.
    func presentationDidEnd()
    func handleKeyEvent(_ event: NSEvent) -> Bool
    func modifiersDidChange()
}

extension PickerContent {
    func presentationDidBegin() {}
    func presentationDidEnd() {}
    func modifiersDidChange() {}
}
