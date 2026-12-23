import AppKit
import BrowsererKit

/// The translucent background of a part of the picker, with its content on top: Liquid Glass where
/// the system has it (macOS 26), and the popover material before that. Both follow the system's
/// light or dark theme and its Reduce Transparency setting by themselves.
///
/// The shape is cut by layers. (A `maskImage` would be redrawn for every link, which takes several
/// milliseconds, and kept as a 4 MB bitmap while idle.) That also cuts off the shadow glass draws
/// around itself, which the window would otherwise outline with a shadow of its own.
@MainActor
final class PickerSurfaceView: NSView {
    static let isGlass: Bool = if #available(macOS 26, *) { true } else { false }

    private let background: NSView
    private let hole = CAShapeLayer()

    init(content: NSView) {
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.tintColor = PickerGlass.tint
            glass.contentView = content
            background = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.addSubview(content)
            background = effect
        }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        // Glass has a bright rim instead.
        layer?.borderWidth = Self.isGlass ? 0 : 0.5
        content.frame = background.bounds
        content.autoresizingMask = [.width, .height]
        background.autoresizingMask = [.width, .height]
        addSubview(background)
        hole.fillRule = .evenOdd
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var cornerRadius: CGFloat = 0 {
        didSet {
            guard cornerRadius != oldValue else { return }
            layer?.cornerRadius = cornerRadius
            if #available(macOS 26, *) {
                (background as? NSGlassEffectView)?.cornerRadius = cornerRadius
            }
        }
    }

    /// Cuts the surface to `path`, in its own coordinates, by the even-odd rule.
    func cut(to path: CGPath) {
        // A layer that is not a view's would animate to its new path.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hole.frame = bounds
        hole.path = path
        layer?.mask = hole
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        // The material's own appearance, whose colors are made to be seen on it.
        background.effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}
