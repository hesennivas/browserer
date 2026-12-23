import AppKit

/// A small tinted label in the link's header: a warning about the URL, or the pending count.
@MainActor
final class BadgePillView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let tint: NSColor
    /// Emphasized pills (the pending count) are filled with the tint, with white text.
    private let emphasized: Bool

    init(text: String, tint: NSColor, emphasized: Bool = false) {
        self.tint = tint
        self.emphasized = emphasized
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = emphasized ? 7.5 : 4
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = text
        label.font = emphasized
            ? .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            : .systemFont(ofSize: 9.5, weight: .semibold)
        label.alignment = .center
        label.setAccessibilityElement(false)
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: emphasized ? 6 : 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: emphasized ? -6 : -4),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
            widthAnchor.constraint(greaterThanOrEqualTo: heightAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setText(_ text: String) {
        guard label.stringValue != text else { return }
        label.stringValue = text
    }

    /// A short bump in size (and a fade-in when it appears) that draws the eye to a changed
    /// count without moving anything else.
    func pulse(appearing: Bool) {
        guard let layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let bounds = layer.bounds
        // View-backing layers are anchored at their origin: scale around the center explicitly.
        let grow = CATransform3DConcat(
            CATransform3DConcat(
                CATransform3DMakeTranslation(-bounds.midX, -bounds.midY, 0),
                CATransform3DMakeScale(1.18, 1.18, 1)
            ),
            CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
        )
        let scale = CAKeyframeAnimation(keyPath: "transform")
        scale.values = [CATransform3DIdentity, grow, CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
        scale.keyTimes = [0, 0.4, 1]
        scale.duration = 0.28
        scale.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeIn)]
        layer.add(scale, forKey: "pulse")

        if appearing {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.18
            layer.add(fade, forKey: "appear")
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if emphasized {
                layer?.backgroundColor = tint.withAlphaComponent(0.9).cgColor
                label.textColor = .white
            } else {
                layer?.backgroundColor = tint.withAlphaComponent(0.18).cgColor
                label.textColor = tint
            }
        }
    }
}
